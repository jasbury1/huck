//
//  StoryFeed.swift
//  Huck
//
//  Created by James Asbury on 8/23/26.
//

import SwiftUI

/// A feed of stories built on a pluggable source of story ids. Every story
/// surface — the main feed, a user's posts, their favorites, recently viewed —
/// is the same pipeline: fetch a page of ids, turn them into retained
/// `StoryModel`s, and warm the details of the rows just ahead so scrolling
/// stays smooth. Only *where the ids come from* differs, so that is the sole
/// injected dependency (`PageLoader`); the factories below supply it.
///
/// A one-page source (the main feed's full ranked list) is just a loader that
/// answers page 0 and reports `hasMore == false` — pagination with a single
/// page. Multi-page sources (Algolia, news.ycombinator) return `hasMore` until
/// exhausted.
@MainActor
@Observable
final class StoryFeed {
    /// The stories loaded so far, in order — the table's data.
    private(set) var stories: [StoryModel] = []
    /// Whether another page remains. Starts `true` so the first `loadMore()`
    /// fetches page 0.
    private(set) var hasMore = true
    /// True while a page fetch is in flight, guarding against overlapping loads.
    private(set) var isLoading = false
    /// Why the last page load failed, or `nil` if it didn't. Cleared by the
    /// next load to succeed. With no stories loaded it's the page's failure;
    /// with some, it's the next page's, shown at the foot of the list.
    private(set) var loadError: (any Error)?

    /// Whether the first page is still on its way, with nothing yet to show.
    var isLoadingFirstPage: Bool {
        isLoading && stories.isEmpty
    }

    /// Whether the first page failed to load, leaving nothing to show.
    var firstPageError: (any Error)? {
        stories.isEmpty ? loadError : nil
    }

    /// Whether the feed loaded and has no stories at all — as opposed to not
    /// having loaded them yet, failing to, or the filters hiding them.
    var isEmpty: Bool {
        stories.isEmpty && !hasMore && loadError == nil
    }

    /// Zero-based index of the next page to request.
    private var nextPage = 0

    /// Stories whose author, once their details arrived, turned out to be
    /// blocked. Recorded by `noteAuthor(_:of:)` as rows load, rather than found
    /// by reading every story's author in `visibleStories` — which would make
    /// the feed depend on all of them, and redraw as each one loaded.
    private(set) var blockedStoryIDs: Set<Int> = []

    /// The filters `visibleStories` applies, and the snapshot they judge
    /// against. Set together by `applyFilters(_:context:)`.
    private(set) var filters = FeedFilters()
    private var filterContext = FeedFilterContext()

    /// The title search narrowing the feed, already trimmed; empty when not
    /// searching. Set by `search(_:)`.
    private(set) var searchText = ""
    /// True while titles the search needs are still being fetched.
    var isLoadingTitles: Bool { titleLoadsInFlight > 0 }
    /// Counted rather than flagged: each keystroke starts its own load, and
    /// the first to finish mustn't report the search done while another runs.
    private var titleLoadsInFlight = 0
    /// Titles of the loaded stories, gathered on the first search and kept so
    /// each further keystroke matches instantly.
    private var titlesByID: [Int: String] = [:]

    var isSearching: Bool { !searchText.isEmpty }

    /// The stories to show: `stories`, less any the filters leave out, and —
    /// while searching — only those whose titles match.
    ///
    /// Filtering is a view over what's loaded rather than a change to it, so
    /// switching a filter off brings stories back without refetching them.
    ///
    /// Filters that judge a story by its details, such as its author, are
    /// applied through `blockedStoryIDs` rather than by reading those details
    /// here (see `FeedFilter.judgesDetails`), so a story loading never
    /// re-filters the whole feed.
    var visibleStories: [StoryModel] {
        let rules = filters.applied.filter { !$0.judgesDetails }
        return stories.filter { story in
            !blockedStoryIDs.contains(story.id)
                && rules.allSatisfy { $0.includes(story, in: filterContext) }
                && matchesSearch(story)
        }
    }

    /// Whether stories were loaded but the filters left none to show — the
    /// difference between an empty feed and one the reader has emptied. A
    /// search with no matches is reported separately, by `isSearchEmpty`.
    var isFilteredEmpty: Bool {
        !isSearching && !stories.isEmpty && visibleStories.isEmpty
    }

    /// Whether a search has finished looking and found nothing.
    var isSearchEmpty: Bool {
        isSearching && !isLoadingTitles && visibleStories.isEmpty
    }

    /// Retained models keyed by id. Because a story reused across cell recycling
    /// — or one that survives a `reload()` — is read from here, it renders from
    /// its already-populated instance instead of flashing a placeholder.
    private var modelsByID: [Int: StoryModel] = [:]

    /// Fetches one page of story ids, from `api` if the source is remote, and
    /// reports whether any remain after it.
    typealias PageLoader = (_ api: any HackerNewsService, _ page: Int) async throws -> (ids: [Int], hasMore: Bool)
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
            let newStories = models(for: result.ids)
            if nextPage == 0 { await prepareFirstScreen(of: newStories, using: api) }
            stories.append(contentsOf: newStories)
            hasMore = result.hasMore
            nextPage += 1
        } catch {
            if !error.isCancellation { loadError = error }
            return
        }
        await loadMissingTitles(using: api)
    }

    /// Rebuilds the feed from its first page, reusing existing model instances by
    /// id so stories still on screen don't flash placeholders. For sources that
    /// are re-read rather than re-fetched — collections, hidden stories — and
    /// for retrying a feed whose first page failed.
    ///
    /// Reused stories re-read their details through the story cache, so ones
    /// held past its time-to-live pick up current numbers without a request
    /// for the rest.
    func reload(using api: any HackerNewsService) async {
        try? await rebuild(refetchingStories: false, using: api)
    }

    /// Pull-to-refresh: rebuilds the feed from its first page. If that fails,
    /// what's on screen stays — a dropped connection shouldn't wipe it — and
    /// the error is thrown for the caller to report. With nothing on screen,
    /// the failure is also kept in `loadError`, as the page's own.
    ///
    /// A pull asks for current numbers, so unlike `reload(using:)` the stories
    /// already loaded are fetched again past the cache — only those, as rows
    /// still to appear read fresh enough from it when they do.
    func refresh(using api: any HackerNewsService) async throws {
        try await rebuild(refetchingStories: true, using: api)
    }

    private func rebuild(refetchingStories: Bool, using api: any HackerNewsService) async throws {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let result = try await loadPage(api, 0)
            loadError = nil
            if refetchingStories {
                await api.invalidateStories(ids: stories.filter(\.hasContent).map(\.id))
            }
            let newStories = models(for: result.ids)
            // Reused rows would otherwise keep the details they first loaded.
            for story in newStories { story.markStale() }
            await prepareFirstScreen(of: newStories, using: api)
            stories = newStories
            hasMore = result.hasMore
            nextPage = 1
        } catch {
            if error.isCancellation { return }
            if stories.isEmpty { loadError = error }
            throw error
        }
        await loadMissingTitles(using: api)
    }

    /// Narrows the feed to stories whose titles contain `text`, ignoring case
    /// and diacritics; empty text shows everything again. The search runs
    /// over the stories already loaded, not the whole of Hacker News — the
    /// Search tab is for that.
    func search(_ text: String, using api: any HackerNewsService) async {
        searchText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        await loadMissingTitles(using: api)
    }

    private func matchesSearch(_ story: StoryModel) -> Bool {
        guard isSearching else { return true }
        return titlesByID[story.id]?.localizedStandardContains(searchText) ?? false
    }

    /// Fetches the titles a search needs that haven't been gathered yet. Only
    /// while searching, so a feed that's never searched costs nothing extra.
    private func loadMissingTitles(using api: any HackerNewsService) async {
        guard isSearching else { return }
        let missing = stories.map(\.id).filter { titlesByID[$0] == nil }
        guard !missing.isEmpty else { return }
        titleLoadsInFlight += 1
        defer { titleLoadsInFlight -= 1 }
        await titlesByID.merge(api.storyTitles(ids: missing)) { _, new in new }
    }

    /// Sets the filters `visibleStories` applies, with a fresh snapshot of what
    /// they judge against. Call when they change, and after a load or refresh
    /// — not as the reader browses, or a story would vanish as it's read.
    func applyFilters(_ filters: FeedFilters, context: FeedFilterContext) {
        self.filters = filters
        filterContext = context
    }

    /// Updates which stories are hidden, and nothing else in the snapshot, so
    /// a story hidden (or brought back) changes the list at once without the
    /// stories read since the last refresh dropping out with it.
    func updateHiddenIDs(_ ids: Set<Int>) {
        filterContext.hiddenIDs = ids
    }

    /// Updates which users are blocked, and which loaded stories that leaves
    /// out. Reads the loaded stories' authors here, outside any view's body,
    /// so the feed doesn't come to depend on them.
    func updateBlockedUsernames(_ usernames: Set<String>) {
        filterContext.blockedUsernames = usernames
        blockedStoryIDs = Set(
            stories.filter { !$0.by.isEmpty && usernames.contains($0.by) }.map(\.id)
        )
    }

    /// Notes a story's author once its details arrive, leaving the story out
    /// if they're blocked. Changes the feed only then, so the many stories by
    /// anyone else load without touching it.
    func noteAuthor(_ author: String, of storyID: Int) {
        guard filterContext.blockedUsernames.contains(author),
              !blockedStoryIDs.contains(storyID) else { return }
        blockedStoryIDs.insert(storyID)
    }

    /// Warms details and thumbnails for the window of stories following `id`.
    /// Called as each row appears; already-cached or in-flight work is skipped,
    /// so the overlapping windows from adjacent rows stay cheap. Follows the
    /// visible stories, so the window is the rows actually about to scroll in.
    /// Thumbnails are skipped while the reader has them hidden.
    func prefetchAhead(after id: Int, using api: any HackerNewsService) async {
        let stories = visibleStories
        guard let index = stories.firstIndex(where: { $0.id == id }) else { return }
        let start = index + 1
        guard start < stories.count else { return }
        let end = min(start + HackerNewsAPI.thumbnailPrefetchWindow, stories.count)
        let ids = stories[start..<end].map(\.id)
        await api.prefetchStories(ids: ids)
        if ThumbnailSize.stored != .hidden {
            await api.prefetchThumbnails(ids: ids)
        }
    }

    /// The longest the first page waits on its first screen before showing
    /// anyway, with whatever rows are still loading filling in as they arrive.
    private static let firstScreenDeadline = Duration.seconds(1.5)

    /// Loads the details and thumbnails of the first screen of `stories`
    /// before they're shown, so the feed appears whole rather than row by row
    /// while the loading screen stays up. Usually all cache hits after the
    /// launch warm-up. Gives up waiting at `firstScreenDeadline`, so a slow
    /// image host can't hold the feed back — the loads carry on regardless,
    /// and the rows pick them up.
    private func prepareFirstScreen(of stories: [StoryModel], using api: any HackerNewsService) async {
        let firstScreen = stories.prefix(HackerNewsAPI.thumbnailPrefetchWindow)
        let loadsThumbnails = ThumbnailSize.stored != .hidden
        let loads = Task {
            await withTaskGroup(of: Void.self) { group in
                for story in firstScreen {
                    group.addTask { await story.fetchData(using: api, loadsThumbnail: loadsThumbnails) }
                }
            }
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await loads.value }
            group.addTask { try? await Task.sleep(for: Self.firstScreenDeadline) }
            await group.next()
            // Stops the timer if the loads won; awaiting `loads` doesn't
            // cancel it, so if the timer won they keep going.
            group.cancelAll()
        }
    }

    /// Maps ids to retained models, creating one per id that doesn't have an
    /// instance yet and reusing the rest.
    private func models(for ids: [Int]) -> [StoryModel] {
        ids.map { id in
            if let existing = modelsByID[id] { return existing }
            let model = StoryModel(id: id)
            modelsByID[id] = model
            return model
        }
    }
}

// MARK: - Sources

extension StoryFeed {
    /// The main feed of a kind (Top/Best/New/…). Firebase returns the whole
    /// ranked list at once, so this is a single page with no more to follow.
    static func topStories(kind: FeedKind) -> StoryFeed {
        StoryFeed { api, page in
            guard page == 0 else { return ([], false) }
            return try await (api.getStoryIds(kind: kind), false)
        }
    }

    /// Stories submitted by a user, paged via Algolia.
    static func userStories(username: String) -> StoryFeed {
        StoryFeed { api, page in
            try await api.getUserStories(username: username, page: page)
        }
    }

    /// A user's favorited stories, paged via news.ycombinator. Routed through
    /// `InteractionStore` rather than the API directly so that, when the list is
    /// the current user's own, each page also reconciles their favorite state —
    /// otherwise rows would show an empty heart for anything favorited outside
    /// this install.
    static func favorites(username: String, in store: InteractionStore) -> StoryFeed {
        StoryFeed { _, page in
            try await store.favoriteStories(username: username, page: page)
        }
    }

    /// A user's liked (upvoted) stories, paged via news.ycombinator. Hacker News
    /// exposes `/upvoted` only to its owner, so in practice `username` is always
    /// the signed-in user. Routed through `InteractionStore` so each page
    /// reconciles upvote state, as `favorites` does for hearts.
    static func liked(username: String, in store: InteractionStore) -> StoryFeed {
        StoryFeed { _, page in
            try await store.likedStories(username: username, page: page)
        }
    }

    /// The current user's recently-viewed stories, most-recent first. A one-page
    /// feed whose id list is re-read from the store on each `reload()`, so this
    /// must stay a *single* instance that is reloaded — never rebuilt — to keep
    /// its `StoryModel` cache. Rebuilding would hand each row a fresh blank model
    /// under the same id, and since the cell's fetch `.task` is keyed to that
    /// (unchanged) identity it wouldn't re-run, leaving placeholder cards.
    static func recentlyViewed(_ store: RecentlyViewedStore) -> StoryFeed {
        StoryFeed { _, page in
            page == 0 ? (store.viewedIDs, false) : ([], false)
        }
    }

    /// The stories in a user collection, in the order they were added. A one-page
    /// feed whose id list is re-read from the store on each `reload()`, so adding
    /// or removing a story is reflected on the next reload. Like `recentlyViewed`,
    /// keep a single instance and reload it — never rebuild — to preserve its
    /// `StoryModel` cache.
    static func collection(_ collectionID: StoryCollection.ID, in store: CollectionsStore) -> StoryFeed {
        StoryFeed { _, page in
            guard page == 0 else { return ([], false) }
            let ids = store.collections.first { $0.id == collectionID }?.storyIDs ?? []
            return (ids, false)
        }
    }

    /// The stories the reader has hidden, newest first: hiding keeps no order
    /// of its own, and a story's id rises with its age. Like `collection`,
    /// keep a single instance and reload it as stories are unhidden.
    static func hidden(in store: InteractionStore) -> StoryFeed {
        StoryFeed { _, page in
            page == 0 ? (store.hiddenIDs.sorted(by: >), false) : ([], false)
        }
    }

    /// Search results for a story-shaped category — stories, polls, Show HN,
    /// Ask HN — paged via Algolia.
    ///
    /// Algolia returns only ids here, so each story's details are then read
    /// through `StoryCache` exactly as the main feed's are. That keeps the
    /// cells, thumbnails, and prefetch-ahead identical to every other story
    /// list, and puts the per-story requests on Firebase rather than on
    /// Algolia's hourly allowance.
    static func search(_ query: SearchQuery) -> StoryFeed {
        StoryFeed { api, page in
            try await api.searchStoryIds(
                query: query.text,
                tags: query.tags,
                numericFilters: query.numericFilters,
                page: page
            )
        }
    }

    /// A one-page feed over a fixed list of story ids — for curated, static
    /// sources such as a Huck collection.
    static func fixed(_ ids: [Int]) -> StoryFeed {
        StoryFeed { _, page in
            page == 0 ? (ids, false) : ([], false)
        }
    }
}
