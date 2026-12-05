//
//  PaginatedFeed.swift
//  Huck
//
//  Created by James Asbury on 8/23/26.
//

import SwiftUI

/// A generic, append-only list that pages in more content until the source is
/// exhausted. It owns the paging state — the accumulated `items`, whether more
/// remain, and whether a fetch is in flight — and defers only the "fetch one
/// page" step to an injected closure, so each new feed is just a different
/// `PageLoader` added via a factory extension.
///
/// This is the engine for lists whose elements arrive fully-formed in the page
/// (a user's comments). Story lists — where each id must be materialized into a
/// retained `StoryModel` and its details warmed ahead of the scroll — use
/// `StoryFeed` instead.
@MainActor
@Observable
final class PaginatedFeed<Element> {
    /// Everything loaded so far, in order.
    private(set) var items: [Element] = []
    /// Whether another page remains after the ones already loaded. Starts `true`
    /// so the first `loadMore()` fetches the first page.
    private(set) var hasMore = true
    /// True while a page fetch is in flight, guarding against overlapping loads.
    private(set) var isLoading = false
    /// Why the last page load failed, or `nil` if it didn't. Cleared by the
    /// next load to succeed. With no items loaded it's the page's failure;
    /// with some, it's the next page's, shown at the foot of the list.
    private(set) var loadError: (any Error)?

    /// Whether the feed loaded and has no items at all — as opposed to not
    /// having loaded them yet, or failing to.
    var isEmpty: Bool {
        items.isEmpty && !hasMore && loadError == nil
    }

    /// Zero-based index of the next page to request.
    private var nextPage = 0

    /// Fetches one page, from `api` if the source is remote, and reports
    /// whether any remain after it.
    typealias PageLoader = (_ api: any HackerNewsService, _ page: Int) async throws -> (elements: [Element], hasMore: Bool)
    private let loadPage: PageLoader

    init(loadPage: @escaping PageLoader) {
        self.loadPage = loadPage
    }

    /// Loads the next page and appends it. The first call (page 0) is the initial
    /// load, so callers never need a separate first-page path. Re-entrant calls
    /// and calls past the end of the list are no-ops. A failure is kept in
    /// `loadError`, and calling this again retries the same page.
    func loadMore(using api: any HackerNewsService) async {
        guard !isLoading, hasMore else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await loadPage(api, nextPage)
            loadError = nil
            items.append(contentsOf: result.elements)
            hasMore = result.hasMore
            nextPage += 1
        } catch {
            if !error.isCancellation { loadError = error }
        }
    }

    /// Rebuilds the list from its first page, for pull-to-refresh. Later pages
    /// are dropped and page back in as the list is scrolled.
    ///
    /// If that fails, what's on screen stays — a dropped connection shouldn't
    /// wipe it — and the error is thrown for the caller to report. With nothing
    /// on screen, the failure is also kept in `loadError`, as the page's own.
    func refresh(using api: any HackerNewsService) async throws {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await loadPage(api, 0)
            loadError = nil
            items = result.elements
            hasMore = result.hasMore
            nextPage = 1
        } catch {
            if error.isCancellation { return }
            if items.isEmpty { loadError = error }
            throw error
        }
    }

    /// Drops loaded items, for when the reader has removed one at the source —
    /// deleting their own comment, say — and the list shouldn't wait for a
    /// reload to reflect it.
    func removeAll(where shouldRemove: (Element) -> Bool) {
        withAnimation {
            items.removeAll(where: shouldRemove)
        }
    }
}

// MARK: - Comment feeds

extension PaginatedFeed where Element == UserComment {
    /// Comments authored by a user.
    static func userComments(username: String) -> PaginatedFeed {
        PaginatedFeed { api, page in
            let result = try await api.getUserComments(username: username, page: page)
            return (result.comments, result.hasMore)
        }
    }

    /// A user's upvoted comments, scraped from news.ycombinator. Routed through
    /// `InteractionStore` rather than the API directly so each page also
    /// reconciles comment-upvote state — otherwise rows in a list of comments
    /// the reader has upvoted could show grey arrows, which is absurd on its
    /// face.
    static func likedComments(username: String, in store: InteractionStore) -> PaginatedFeed {
        PaginatedFeed { _, page in
            let result = try await store.likedComments(username: username, page: page)
            return (result.comments, result.hasMore)
        }
    }

    /// A user's favorited comments, scraped from news.ycombinator. Routed
    /// through `InteractionStore` for the same reason as `likedComments`: the
    /// reader's own list fills in the hearts on the rows it shows.
    static func favoriteComments(username: String, in store: InteractionStore) -> PaginatedFeed {
        PaginatedFeed { _, page in
            let result = try await store.favoriteComments(username: username, page: page)
            return (result.comments, result.hasMore)
        }
    }

    /// Comment search results, paged via Algolia. Comments arrive complete from
    /// the search index — text, author, and the story they sit in — so unlike
    /// story results they need no second fetch to render.
    static func searchComments(_ query: SearchQuery) -> PaginatedFeed {
        PaginatedFeed { api, page in
            let result = try await api.searchComments(
                query: query.text,
                tags: query.tags,
                numericFilters: query.numericFilters,
                page: page
            )
            return (result.comments, result.hasMore)
        }
    }
}

// MARK: - User feeds

extension PaginatedFeed where Element == User {
    /// A username lookup, as a one-page feed of at most one user.
    ///
    /// Algolia indexes no people: the only user endpoint is `/users/:username`,
    /// an exact match, so there is nothing to page through. Modelling the
    /// answer as a feed anyway lets the Users tab reuse the same list, empty
    /// state, and paging plumbing as every other tab. Capitalisation is
    /// forgiven — see `HackerNewsAPI.findUser(named:)`.
    static func user(named username: String) -> PaginatedFeed {
        PaginatedFeed { api, page in
            guard page == 0, let user = try await api.findUser(named: username) else {
                return ([], false)
            }
            return ([user], false)
        }
    }
}
