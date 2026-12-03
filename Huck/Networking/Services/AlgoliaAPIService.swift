//
//  AlgoliaAPIService.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import Foundation
import OSLog

// MARK: - Algolia Response Data

/// A single item (story or comment) as returned by the Algolia `items` endpoint.
nonisolated struct AlgoliaItemData: Codable, Sendable {
    let id: Int
    let createdAt: String
    let createdAtI: Int
    let author: String
    let title: String?
    let url: String?
    let text: String?
    let points: Int?
    let parentId: Int?
    /// The story whose thread the item belongs to, however deeply nested.
    let storyId: Int?
    let children: [AlgoliaItemData]?

    enum CodingKeys: String, CodingKey {
        case id
        case createdAt = "created_at"
        case createdAtI = "created_at_i"
        case author
        case title
        case url
        case text
        case points
        case parentId = "parent_id"
        case storyId = "story_id"
        case children
    }
}

/// A user profile as returned by the Algolia `users` endpoint.
nonisolated struct AlgoliaUserData: Codable, Sendable {
    let username: String
    let about: String?
    let karma: Int?
    let created: Int?
    let submitted: [Int]?
}

nonisolated struct AlgoliaSearchResponse: Codable, Sendable {
    let hits: [AlgoliaHit]
    let nbPages: Int
}

nonisolated struct AlgoliaHit: Codable, Sendable {
    let objectID: String
}

/// A story as returned by a search, with the fields needed to judge its link.
nonisolated struct AlgoliaLinkStoryData: Codable, Sendable {
    let objectID: String
    let url: String?
    let points: Int?
    let createdAtI: Int

    enum CodingKeys: String, CodingKey {
        case objectID
        case url
        case points
        case createdAtI = "created_at_i"
    }
}

nonisolated struct AlgoliaLinkSearchResponse: Codable, Sendable {
    let hits: [AlgoliaLinkStoryData]
}

nonisolated struct AlgoliaCommentSearchResponse: Codable, Sendable {
    let hits: [AlgoliaCommentHit]
    let nbPages: Int
}

nonisolated struct AlgoliaCommentHit: Codable, Sendable {
    let objectID: String
    let author: String?
    let commentText: String?
    let storyTitle: String?
    let storyId: Int?
    let createdAtI: Int

    enum CodingKeys: String, CodingKey {
        case objectID
        case author
        case commentText = "comment_text"
        case storyTitle = "story_title"
        case storyId = "story_id"
        case createdAtI = "created_at_i"
    }
}

// MARK: - Service

struct AlgoliaAPIService {
    let transport: any HTTPTransport

    static let baseUri = "https://hn.algolia.com/api/v1"

    /// Results per search request. Larger than a screenful on purpose: the API
    /// is capped at 10,000 requests an hour, and a bigger page means a long
    /// scroll spends fewer of them.
    static let defaultHitsPerPage = 30

    /// An item with its whole comment tree.
    func getItemById(id: Int) async throws -> AlgoliaItemData {
        try await transport.decoded(fromURL: "\(Self.baseUri)/items/\(id)")
    }

    /// A user's profile. Throws `APIError.notFound` for a name with no account.
    func getUserData(_ username: String) async throws -> AlgoliaUserData {
        let encoded = username.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? username
        return try await transport.decoded(fromURL: "\(Self.baseUri)/users/\(encoded)")
    }

    // MARK: - Search

    /// Searches the `story`-shaped indexes and returns the matching item ids.
    ///
    /// Only ids come back because every story surface in the app renders from
    /// `StoryModel`, which reads details through `StoryCache`. The hits do carry
    /// title/url/points, but adopting them would mean a second, subtly different
    /// story type — and the cache fetch that replaces it is a Firebase request,
    /// which doesn't draw on Algolia's hourly allowance.
    func searchStoryIds(
        query: String = "",
        tags: [String] = [],
        numericFilters: [String] = [],
        page: Int = 0,
        hitsPerPage: Int = defaultHitsPerPage,
        newestFirst: Bool = false
    ) async throws -> (ids: [Int], hasMore: Bool) {
        guard let url = Self.searchURL(
            query: query, tags: tags, numericFilters: numericFilters,
            page: page, hitsPerPage: hitsPerPage, newestFirst: newestFirst
        ) else {
            throw APIError.unexpectedResponse
        }
        let response: AlgoliaSearchResponse = try await transport.decoded(fromURL: url)
        return Self.storyIds(in: response, page: page)
    }

    /// The story ids on a search page, and whether a further page exists.
    static func storyIds(in response: AlgoliaSearchResponse, page: Int) -> (ids: [Int], hasMore: Bool) {
        (response.hits.compactMap { Int($0.objectID) }, page + 1 < response.nbPages)
    }

    /// Stories submitted since `since` that link to `domain`, with at least
    /// `minPoints`, in one request. The hits carry each story's URL, points and
    /// age, so judging them costs no per-story lookups.
    ///
    /// The query is restricted to the `url` attribute, so a story that merely
    /// mentions the domain in its title isn't matched. It's a text match, not
    /// an exact one: callers still check the host themselves.
    func getRecentLinkStories(
        domain: String,
        since: Date,
        minPoints: Int,
        hitsPerPage: Int
    ) async throws -> [AlgoliaLinkStoryData] {
        guard var components = URLComponents(string: "\(Self.baseUri)/search") else { throw APIError.unexpectedResponse }
        let numericFilters = [
            "created_at_i>\(Int(since.timeIntervalSince1970))",
            "points>=\(minPoints)",
        ]
        components.queryItems = [
            URLQueryItem(name: "query", value: domain),
            URLQueryItem(name: "restrictSearchableAttributes", value: "url"),
            URLQueryItem(name: "tags", value: "story"),
            URLQueryItem(name: "numericFilters", value: numericFilters.joined(separator: ",")),
            URLQueryItem(name: "hitsPerPage", value: String(hitsPerPage)),
        ]
        guard let url = components.url?.absoluteString else { throw APIError.unexpectedResponse }
        Logger.algoliaSearch.info(
            "Link search request: domain=\(domain, privacy: .public) minPoints=\(minPoints, privacy: .public) hitsPerPage=\(hitsPerPage, privacy: .public)"
        )
        let response: AlgoliaLinkSearchResponse = try await transport.decoded(fromURL: url)
        return response.hits
    }

    /// Searches the comment index, returning comments ready to display.
    func searchComments(
        query: String = "",
        tags: [String] = [],
        numericFilters: [String] = [],
        page: Int = 0,
        hitsPerPage: Int = defaultHitsPerPage,
        newestFirst: Bool = false
    ) async throws -> (comments: [UserComment], hasMore: Bool) {
        guard let url = Self.searchURL(
            query: query, tags: tags, numericFilters: numericFilters,
            page: page, hitsPerPage: hitsPerPage, newestFirst: newestFirst
        ) else {
            throw APIError.unexpectedResponse
        }
        let response: AlgoliaCommentSearchResponse = try await transport.decoded(fromURL: url)
        return Self.comments(in: response, page: page)
    }

    /// The comments on a search page, ready to display, and whether a further
    /// page exists. Hits without text — deleted comments — are left out.
    static func comments(in response: AlgoliaCommentSearchResponse, page: Int) -> (comments: [UserComment], hasMore: Bool) {
        let comments = response.hits.compactMap { hit -> UserComment? in
            guard let id = Int(hit.objectID), let text = hit.commentText else { return nil }
            return UserComment(
                id: id,
                author: hit.author ?? "",
                text: text.normalizeHtmlText(),
                storyTitle: hit.storyTitle,
                storyId: hit.storyId,
                timestamp: Date(timeIntervalSince1970: TimeInterval(hit.createdAtI))
            )
        }
        return (comments, page + 1 < response.nbPages)
    }

    /// Builds a search URL: `/search`, ranked by relevance and points, or
    /// with `newestFirst`, `/search_by_date`. `URLComponents` handles the
    /// percent-encoding, with one correction: it leaves `+` alone, which the
    /// server would read as a space — and "C++" is an entirely ordinary thing
    /// to search Hacker News for.
    static func searchURL(
        query: String,
        tags: [String],
        numericFilters: [String],
        page: Int,
        hitsPerPage: Int,
        newestFirst: Bool = false
    ) -> String? {
        let endpoint = newestFirst ? "search_by_date" : "search"
        guard var components = URLComponents(string: "\(baseUri)/\(endpoint)") else { return nil }
        var items = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "hitsPerPage", value: String(hitsPerPage)),
        ]
        if !tags.isEmpty {
            items.append(URLQueryItem(name: "tags", value: tags.joined(separator: ",")))
        }
        if !numericFilters.isEmpty {
            items.append(URLQueryItem(name: "numericFilters", value: numericFilters.joined(separator: ",")))
        }
        components.queryItems = items
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")

        let tagList = tags.joined(separator: ",")
        let numericList = numericFilters.joined(separator: ",")
        Logger.algoliaSearch.info(
            "Search request: tags=[\(tagList, privacy: .public)] numericFilters=[\(numericList, privacy: .public)] page=\(page, privacy: .public) hitsPerPage=\(hitsPerPage, privacy: .public)"
        )
        return components.url?.absoluteString
    }

    // MARK: - User feeds

    /// Stories submitted by a user, newest first — the same search, narrowed
    /// to one author with no query text. Newest first matters: ranked by
    /// relevance, a prolific user's recent posts sit pages deep.
    func getUserStoryIds(username: String, page: Int = 0) async throws -> (ids: [Int], hasMore: Bool) {
        try await searchStoryIds(tags: ["story", "author_\(username)"], page: page, hitsPerPage: 20, newestFirst: true)
    }

    /// Comments written by a user, newest first, as `getUserStoryIds`.
    func getUserComments(username: String, page: Int = 0) async throws -> (comments: [UserComment], hasMore: Bool) {
        try await searchComments(tags: ["comment", "author_\(username)"], page: page, hitsPerPage: 20, newestFirst: true)
    }
}
