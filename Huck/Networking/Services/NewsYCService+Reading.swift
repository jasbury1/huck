//
//  NewsYCService+Reading.swift
//  Huck
//
//  Created by James Asbury on 8/15/26.
//

import Foundation
import OSLog

/// Pages read for what they show the signed-in reader: their own comment
/// scores, which commenters are new, and their favorite and upvoted lists.
extension NewsYCService {
    // MARK: - Comment scores

    /// The points on one of the reader's own comments, or `nil` if the page
    /// doesn't show them. The fallback for a comment too old for
    /// `threadScores(username:next:)` to reach.
    ///
    /// Hacker News publishes a comment's score to no one but its author, and
    /// only in the page markup — neither JSON API carries it (Algolia's
    /// `points` is always null for comments). The comment's own `/item` page is
    /// read rather than its story's, which for a busy thread is the whole
    /// conversation.
    func commentScore(id: Int) async -> Int? {
        guard let url = Self.itemURL(id: id),
              let html = try? await fetchHTML(from: url) else {
            return nil
        }
        // `<span class="score" id="score_<ID>">12 points</span>`, scoped to this
        // id so a reply's score on the same page can't be picked up instead.
        let score = Self.firstMatch(
            in: html,
            pattern: "id=['\"]score_\(id)['\"][^>]*>\\s*(\\d+)\\s+points?"
        ).flatMap(Int.init)
        if score == nil {
            Logger.scraping.debug("No score shown for comment \(id, privacy: .public)")
        }
        return score
    }

    /// One page of the reader's `/threads` — their comments, newest first,
    /// each with the replies beneath it — as the scores it shows, or `nil` if
    /// the page couldn't be fetched.
    ///
    /// This is how scores are read in bulk: Hacker News marks the score on
    /// every one of the reader's own comments on the page, so one request
    /// covers a page of them rather than one each. `oldestID` is the lowest
    /// comment id on the page (ids rise over time, so everything newer than it
    /// has been seen), and `next` is the cursor for the page after it.
    func threadScores(
        username: String,
        next: Int? = nil
    ) async -> (scores: [Int: Int], oldestID: Int?, next: Int?)? {
        var components = URLComponents(string: "\(Self.baseUri)/threads")
        components?.queryItems = [URLQueryItem(name: "id", value: username)]
            + (next.map { [URLQueryItem(name: "next", value: String($0))] } ?? [])
        guard let url = components?.url,
              let html = try? await fetchHTML(from: url) else {
            return nil
        }

        var scores: [Int: Int] = [:]
        if let regex = Self.regex("id=['\"]score_(\\d+)['\"][^>]*>\\s*(\\d+)\\s+points?") {
            for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let idRange = Range(match.range(at: 1), in: html),
                      let scoreRange = Range(match.range(at: 2), in: html),
                      let id = Int(html[idRange]),
                      let score = Int(html[scoreRange]) else { continue }
                scores[id] = score
            }
        }
        // Every comment row, the reader's and the replies alike, bounds what
        // the page covers.
        let oldestID = Self.allMatches(
            in: html,
            pattern: "<tr[^>]*class=['\"]athing[^'\"]*['\"][^>]*id=['\"](\\d+)['\"]"
        ).compactMap(Int.init).min()
        // The More link carries the cursor: `threads?id=<user>&next=<id>`. The
        // tag is found first, so attribute order doesn't matter.
        let nextCursor = Self.allTags(in: html, pattern: "<a[^>]*morelink[^>]*>")
            .first
            .flatMap { Self.firstMatch(in: $0, pattern: "next=(\\d+)") }
            .flatMap(Int.init)
        return (scores, oldestID, nextCursor)
    }

    // MARK: - New users

    /// The usernames Hacker News marks as new accounts on a thread's page, or
    /// `nil` if the page couldn't be fetched.
    ///
    /// Neither JSON API says how old a commenter's account is, and asking each
    /// author's profile would cost a request per name. HN already decides this
    /// itself — it wraps a new account's name in a green `<font>` inside the
    /// `hnuser` link — so one read of the thread answers for every comment on
    /// it, using HN's own rule rather than a guess at its cutoff. The colour
    /// isn't matched: the `<font>` wrapper is the marker, so a change of shade
    /// upstream doesn't break this.
    func newUsers(onItem id: Int) async -> Set<String>? {
        guard let url = Self.itemURL(id: id),
              let html = try? await fetchHTML(from: url) else {
            return nil
        }
        // `<a href="user?id=<name>" class="hnuser"><font color="#3c963c"><name></font></a>`
        let names = Self.allMatches(
            in: html,
            pattern: "class=['\"]hnuser['\"][^>]*>\\s*<font[^>]*>([^<]+)</font>"
        )
        return Set(names)
    }

    // MARK: - Story-list history

    /// Scrapes one page of the user's `/upvoted` history (private to its owner),
    /// returning the story ids on that page and whether a further page exists.
    func upvotedStoryIds(username: String, page: Int = 1) async throws -> (ids: [Int], hasMore: Bool) {
        try await storyListPage(path: "upvoted", username: username, page: page)
    }

    /// Scrapes one page of the user's public `/favorites`, returning the story ids
    /// on that page and whether a further page exists.
    func favoriteStoryIds(username: String, page: Int = 1) async throws -> (ids: [Int], hasMore: Bool) {
        try await storyListPage(path: "favorites", username: username, page: page)
    }

    /// Fetches and parses a standard HN story-list page (`/upvoted`, `/favorites`,
    /// …), which all share the same row markup. Throws when the fetch fails,
    /// which callers must distinguish from an empty final page: a caller that
    /// treats a failure as "the list ends here" would conclude the user has no
    /// further favorites and wrongly discard them.
    private func storyListPage(path: String, username: String, page: Int) async throws -> (ids: [Int], hasMore: Bool) {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? username
        guard let url = URL(string: "\(Self.baseUri)/\(path)?id=\(encoded)&p=\(page)") else {
            throw APIError.unexpectedResponse
        }
        return try await Self.storyList(in: fetchHTML(from: url))
    }

    /// The story ids on a standard HN story-list page, and whether a further
    /// page exists.
    static func storyList(in html: String) -> (ids: [Int], hasMore: Bool) {
        // Each story row is `<tr class='athing' id='<ID>'>`.
        let ids = allMatches(in: html, pattern: "class=['\"]athing[^>]*?id=['\"](\\d+)['\"]")
            .compactMap { Int($0) }
        // A `morelink` anchor at the bottom means there's another page.
        let hasMore = contains(in: html, pattern: "class=['\"]morelink['\"]")
        return (ids, hasMore)
    }

    // MARK: - Comment-list history

    /// Scrapes one page of the user's upvoted comments — `/upvoted?comments=t`,
    /// which Hacker News shows only to its owner. Throws if the page couldn't
    /// be fetched, which callers must tell apart from an empty final page.
    ///
    /// The page carries everything a comment row needs to render: the text, the
    /// author, the age, and the story it sits in. So one request per page does
    /// the whole job, where ids alone would mean a fetch per comment — and then
    /// a walk up its parents just to name the story it belongs to.
    func upvotedComments(username: String, page: Int = 1) async throws -> (comments: [UserComment], hasMore: Bool) {
        try await commentListPage(path: "upvoted", username: username, page: page)
    }

    /// Scrapes one page of a user's favorited comments —
    /// `/favorites?comments=t`. Public, unlike `/upvoted`, so it can be read for
    /// any user. Laid out as the upvoted list is, so it's read the same way.
    func favoriteComments(username: String, page: Int = 1) async throws -> (comments: [UserComment], hasMore: Bool) {
        try await commentListPage(path: "favorites", username: username, page: page)
    }

    private func commentListPage(
        path: String,
        username: String,
        page: Int
    ) async throws -> (comments: [UserComment], hasMore: Bool) {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? username
        guard let url = URL(string: "\(Self.baseUri)/\(path)?id=\(encoded)&comments=t&p=\(page)") else {
            throw APIError.unexpectedResponse
        }
        let html = try await fetchHTML(from: url)
        // A `morelink` anchor at the bottom means there's another page.
        let hasMore = Self.contains(in: html, pattern: "class=['\"]morelink['\"]")
        return (Self.comments(in: html), hasMore)
    }

    /// Every comment on a Hacker News comment-list page, in page order.
    ///
    /// Each comment is an `<tr class="athing …" id="…">` row, so the rows are
    /// located first and each one's markup taken as the span up to the next —
    /// which keeps a field pattern from ever reaching into a neighbouring
    /// comment and attributing one reader's words to another.
    ///
    /// The class is matched loosely because Hacker News doesn't spell it the
    /// same way on every page: `/upvoted?comments=t` uses a bare `athing`,
    /// while `/threads` adds `comtr`.
    static func comments(in html: String) -> [UserComment] {
        guard let rowRegex = regex("<tr[^>]*class=['\"]athing[^'\"]*['\"][^>]*id=['\"](\\d+)['\"]") else {
            return []
        }
        let matches = rowRegex.matches(in: html, range: NSRange(html.startIndex..., in: html))
        return matches.enumerated().compactMap { index, match in
            guard let matchRange = Range(match.range, in: html),
                  let idRange = Range(match.range(at: 1), in: html),
                  let id = Int(html[idRange]) else {
                return nil
            }
            let nextRowStart = index + 1 < matches.count
                ? Range(matches[index + 1].range, in: html)?.lowerBound
                : nil
            let row = String(html[matchRange.upperBound..<(nextRowStart ?? html.endIndex)])
            return Self.comment(id: id, row: row)
        }
    }

    /// One comment from its row's markup, or `nil` if it has no text — a
    /// flagged or deleted comment, which there's nothing to show for.
    private static func comment(id: Int, row: String) -> UserComment? {
        // `[\s\S]` rather than `.` because a comment's text spans lines.
        guard let text = firstMatch(
            in: row,
            pattern: "class=['\"]commtext[^'\"]*['\"]>([\\s\\S]*?)</div>"
        ) else {
            return nil
        }
        // The `onstory` span names the story. Its link text is truncated with an
        // ellipsis, so the headline comes from the anchor's `title` instead.
        let storyId = Self.firstMatch(
            in: row,
            pattern: "class=['\"]onstory['\"]>[\\s\\S]*?<a href=['\"]item\\?id=(\\d+)['\"]"
        ).flatMap(Int.init)
        let storyTitle = Self.firstMatch(
            in: row,
            pattern: "class=['\"]onstory['\"]>[\\s\\S]*?<a[^>]*title=['\"]([^'\"]*)['\"]"
        ).map(Self.htmlUnescaped)

        return UserComment(
            id: id,
            author: Self.commentAuthor(in: row),
            text: Self.htmlUnescaped(text).normalizeHtmlText(),
            storyTitle: storyTitle,
            storyId: storyId,
            timestamp: Self.commentDate(in: row) ?? .now
        )
    }

    /// Who wrote a comment, from the profile link in its header. Hacker News
    /// marks that link `hnuser` for a signed-in reader, but not always for
    /// anyone else, so the header's first profile link stands in.
    private static func commentAuthor(in row: String) -> String {
        firstMatch(in: row, pattern: "class=['\"]hnuser['\"][^>]*>([^<]*)</a>")
            ?? firstMatch(in: row, pattern: "class=['\"]comhead['\"]>\\s*<a href=['\"]user\\?id=[^'\"]*['\"][^>]*>([^<]*)</a>")
            ?? ""
    }

    /// When a comment was posted, from the `age` span's `title`.
    ///
    /// That attribute is either an ISO timestamp or an ISO timestamp followed by
    /// the same moment in Unix seconds, depending on the page's vintage. The
    /// number is preferred where present, being unambiguous about its zone; the
    /// ISO form is read as UTC, which is what Hacker News serves.
    private static func commentDate(in row: String) -> Date? {
        guard let title = firstMatch(in: row, pattern: "class=['\"]age['\"][^>]*title=['\"]([^'\"]*)['\"]") else {
            return nil
        }
        let parts = title.split(separator: " ")
        if parts.count > 1, let seconds = TimeInterval(parts[1]) {
            return Date(timeIntervalSince1970: seconds)
        }
        return Self.isoDateFormatter.date(from: String(parts[0]))
    }

    private static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()
}
