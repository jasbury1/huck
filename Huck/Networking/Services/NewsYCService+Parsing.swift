//
//  NewsYCService+Parsing.swift
//  Huck
//
//  Created by James Asbury on 8/15/26.
//

import Foundation
import OSLog

/// Fetching Hacker News' pages and picking them apart: forms, attributes, and
/// the regular expressions behind both. Shared by every request the service makes.
extension NewsYCService {
    // MARK: - HTML fetching

    /// The page at `url`, as an `APIError` if it couldn't be read.
    func fetchHTML(from url: URL?) async throws -> String {
        guard let url else { throw APIError.unexpectedResponse }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await transport.data(for: request)
        // Transport failures are logged by the transport; these are the answers
        // that came back but can't be used. A 503 here is usually HN's rate limiter.
        if let failure = APIError(status: response.statusCode) {
            Logger.scraping.error("/\(url.lastPathComponent, privacy: .public) answered \(response.statusCode, privacy: .public) (\(url))")
            throw failure
        }
        guard let html = String(data: data, encoding: .utf8) else {
            Logger.scraping.error("/\(url.lastPathComponent, privacy: .public) wasn't UTF-8 (\(url))")
            throw APIError.unexpectedResponse
        }
        // Hacker News answers a request it's throttling with a 200 and a
        // one-line apology rather than an error status.
        if html.contains("not able to serve your requests this quickly") {
            Logger.scraping.error("/\(url.lastPathComponent, privacy: .public) was rate limited")
            throw APIError.serviceUnavailable
        }
        return html
    }

    /// An item's page on Hacker News.
    static func itemURL(id: Int) -> URL? {
        URL(string: "\(baseUri)/item?id=\(id)")
    }

    // MARK: - Form parsing

    /// Every hidden input of the first form with the given `action`, as
    /// name/value pairs in document order.
    static func hiddenFields(inFormWithAction action: String, of html: String) -> [(name: String, value: String)] {
        guard let form = Self.form(withAction: action, in: html) else { return [] }
        return Self.allTags(in: form, pattern: "<input[^>]*>").compactMap { tag in
            guard Self.attribute("type", in: tag)?.lowercased() == "hidden",
                  let name = Self.attribute("name", in: tag),
                  let value = Self.attribute("value", in: tag) else {
                return nil
            }
            return (name, Self.htmlUnescaped(value))
        }
    }

    /// The markup of the first `<form>` whose `action` matches, from just after
    /// its opening tag to its closing one. Opening tags are matched first and
    /// their `action` read afterwards, rather than pattern-matching the
    /// attribute inline, so `action="comment"` can't be confused for a form
    /// whose action merely starts with it.
    static func form(withAction action: String, in html: String) -> String? {
        guard let regex = Self.regex("<form[^>]*>") else {
            return nil
        }
        let range = NSRange(html.startIndex..., in: html)
        for match in regex.matches(in: html, range: range) {
            guard let tagRange = Range(match.range, in: html),
                  Self.attribute("action", in: String(html[tagRange]))?.lowercased() == action.lowercased() else {
                continue
            }
            let rest = html[tagRange.upperBound...]
            // An unterminated form runs to the end of the document; the inputs
            // we're after come first either way.
            guard let end = rest.range(of: "</form>", options: .caseInsensitive) else {
                return String(rest)
            }
            return String(rest[..<end.lowerBound])
        }
        return nil
    }

    /// The value of an attribute within a single HTML tag. Hacker News quotes
    /// every attribute it emits, so only quoted values are recognised.
    static func attribute(_ name: String, in tag: String) -> String? {
        firstMatch(in: tag, pattern: "\\b\(name)=[\"']([^\"']*)[\"']")
    }

    /// Decodes the entities Hacker News escapes attribute values with.
    static func htmlUnescaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#x27;", with: "'")
            .replacingOccurrences(of: "&#x2F;", with: "/")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            // `&amp;` last, so that an escaped "&amp;lt;" survives as "&lt;"
            // rather than being decoded twice into "<".
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Regex helpers

    /// A case-insensitive regex for a pattern written in this file, or `nil` —
    /// logged as a fault, since a pattern that doesn't compile is a bug here,
    /// not anything Hacker News did.
    static func regex(_ pattern: String) -> NSRegularExpression? {
        do {
            return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } catch {
            Logger.scraping.fault("Invalid pattern \(pattern, privacy: .public): \(error, privacy: .public)")
            return nil
        }
    }

    /// A write's status code for logging, or -1 if it somehow wasn't HTTP.
    static func statusCode(of response: URLResponse) -> Int {
        (response as? HTTPURLResponse)?.statusCode ?? -1
    }

    /// Every whole match of the pattern, for patterns with nothing to capture.
    static func allTags(in text: String, pattern: String) -> [String] {
        guard let regex = Self.regex(pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matched = Range(match.range, in: text) else { return nil }
            return String(text[matched])
        }
    }

    /// The first capture group of the first match, or `nil`.
    static func firstMatch(in text: String, pattern: String) -> String? {
        guard let regex = Self.regex(pattern) else {
            return nil
        }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let captured = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[captured])
    }

    /// The first capture group of every match.
    static func allMatches(in text: String, pattern: String) -> [String] {
        guard let regex = Self.regex(pattern) else {
            return []
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1,
                  let captured = Range(match.range(at: 1), in: text) else {
                return nil
            }
            return String(text[captured])
        }
    }

    /// Whether the pattern matches anywhere in the text.
    static func contains(in text: String, pattern: String) -> Bool {
        guard let regex = Self.regex(pattern) else {
            return false
        }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }
}
