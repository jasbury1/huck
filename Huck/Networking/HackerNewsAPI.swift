//
//  HackerNewsAPI.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import Foundation
import OSLog
import UIKit

typealias CookieHandler = (Result<HTTPCookie, Error>) -> Void

/// Where an item is read in the app: a story's thread, scrolled to one of its
/// comments when the item is a comment.
struct ThreadLocation: Hashable, Sendable {
    let storyID: Int
    let commentID: Int?
}

/// What Hacker News did with a submission it accepted.
enum SubmissionOutcome: Sendable {
    /// A new post was created. Its id is `nil` if it couldn't be confirmed in
    /// time — the post exists, but there's nowhere certain to open.
    case posted(storyID: Int?)
    /// The link had already been posted, so HN counted the submission as an
    /// upvote on the existing story instead of creating a new one.
    case alreadySubmitted(storyID: Int)
}

/// The single entry point the rest of the app uses to talk to Hacker News.
///
/// `HackerNewsAPI` is an abstraction layer over the underlying API services
/// (Algolia, Firebase, and the reverse-engineered auth endpoints). Callers
/// never interact with those services directly, and every method here returns
/// domain types (`Comment`, `User`, `UserComment`, …) rather than
/// service-specific response objects.
///
/// An instance is the whole API layer: its services, built over one
/// `HTTPTransport`, and the caches in front of them. The live app runs one over
/// the network; fixture builds and tests run one over recorded responses.
final class HackerNewsAPI: HackerNewsService {
    /// The instance that talks to the real Hacker News.
    static let live = HackerNewsAPI(transport: URLSessionTransport())

    // The services and caches are internal rather than private so the facade's
    // extensions in the files beside this one can reach them. Nothing outside
    // the API layer holds a `HackerNewsAPI` — the app sees `HackerNewsService`.
    let algolia: AlgoliaAPIService
    let firebase: FirebaseAPIService
    let newsYC: NewsYCService
    let transport: any HTTPTransport

    let storyCache: StoryCache
    let storyLists: StoryListCache
    let commentCache = CommentCache()
    let commentScores: CommentScoreCache
    let newUserCache: NewUserCache
    let thumbnails: ThumbnailCache
    let trendingRepos: TrendingReposCache

    init(transport: any HTTPTransport) {
        self.transport = transport
        algolia = AlgoliaAPIService(transport: transport)
        firebase = FirebaseAPIService(transport: transport)
        newsYC = NewsYCService(transport: transport)
        storyCache = StoryCache(firebase: firebase)
        storyLists = StoryListCache(firebase: firebase)
        commentScores = CommentScoreCache(newsYC: newsYC)
        newUserCache = NewUserCache(newsYC: newsYC)
        thumbnails = ThumbnailCache(transport: transport)
        trendingRepos = TrendingReposCache(algolia: algolia, storyLists: storyLists)
    }

    nonisolated static let baseUri = URL(string: "https://news.ycombinator.com/")!

    /// How many of a feed's leading stories to warm thumbnails for — roughly one
    /// screen's worth. Shared by the launch warm-up and the feed's own prefetch
    /// so they stay in agreement.
    static let thumbnailPrefetchWindow = 15

    // MARK: - Stories

    /// A feed's ranked story ids, served from `StoryListCache` while fresh.
    func getStoryIds(kind: FeedKind) async throws -> [Int] {
        try await storyLists.ids(for: kind)
    }

    /// Like `getStoryIds(kind:)`, but always fetches the current ranking —
    /// for pull-to-refresh, where a cached list would defeat the point.
    func refreshStoryIds(kind: FeedKind) async throws -> [Int] {
        try await storyLists.refresh(kind)
    }

    /// The story ids of the GitHub repos Hacker News is talking about, best
    /// first — see `TrendingRepos` for how they're ranked. Served from
    /// `TrendingReposCache` while fresh.
    func getTrendingRepoStoryIds() async throws -> [Int] {
        try await trendingRepos.storyIDs()
    }

    /// The feeds warmed at launch, most likely to be opened first.
    private static let launchFeeds: [FeedKind] = [.topStories, .bestStories, .newStories, .showStories]

    /// How many stories the launch warm-up may cache in all, short of the
    /// cache's capacity so browsing afterwards has room before anything warmed
    /// is evicted.
    private static let launchWarmBudget = StoryCache.capacity * 9 / 10

    /// Warms the main feeds at launch so opening any of them is immediate:
    /// their id lists, then every feed's first screen (details, and thumbnails
    /// if `includingThumbnails`), then as much of the rest as the budget allows.
    ///
    /// Top Stories goes first throughout — it's the feed most likely to be
    /// opened, and opened soonest. Its first screen's details are fetched
    /// before anyone else's, and its thumbnails are loaded to completion before
    /// the other feeds' are even queued: the thumbnail queue serves the newest
    /// request first, so queuing them together would put Top's at the back.
    /// That thumbnail chain runs alongside the story warming rather than ahead
    /// of it, so a slow image host can't hold up the rest.
    ///
    /// The deeper pass takes the feeds a rank at a time — every feed's 16th
    /// story, then every feed's 17th, and so on — rather than one feed after
    /// another, so if the budget runs out, or the app is closed partway, each
    /// feed is covered to the same depth instead of one completely and the last
    /// not at all. Stories in more than one feed are fetched once.
    func warmLaunchFeeds(includingThumbnails: Bool) async {
        // The lists themselves: four requests, all at once.
        let lists = await withTaskGroup(of: (Int, [Int]).self) { group in
            for (index, kind) in Self.launchFeeds.enumerated() {
                // A list that can't be read is simply left out of the warm-up;
                // the feed reports the failure itself when it's opened.
                group.addTask { await (index, (try? self.getStoryIds(kind: kind)) ?? []) }
            }
            var lists = Array(repeating: [Int](), count: Self.launchFeeds.count)
            for await (index, ids) in group { lists[index] = ids }
            return lists
        }

        let firstScreens = Self.interleavedByRank(lists.map { Array($0.prefix(Self.thumbnailPrefetchWindow)) })
        let topFirstScreen = Array(lists[0].prefix(Self.thumbnailPrefetchWindow))
        let otherFirstScreens = firstScreens.filter { !topFirstScreen.contains($0) }

        await prefetchStories(ids: topFirstScreen)
        async let thumbnails: Void = {
            guard includingThumbnails else { return }
            await loadThumbnails(ids: topFirstScreen)
            await prefetchThumbnails(ids: otherFirstScreens)
        }()

        await prefetchStories(ids: otherFirstScreens)
        await prefetchStories(ids: Array(Self.interleavedByRank(lists).prefix(Self.launchWarmBudget)))

        // The first screens were cached first, which makes them the first to
        // go when the cache fills. Reading them again — all hits, no requests —
        // marks them most recently used, so they're the last instead.
        await prefetchStories(ids: firstScreens)
        await thumbnails
    }

    /// Merges lists rank by rank — every list's first item, then every list's
    /// second — dropping ids already taken from an earlier list.
    private static func interleavedByRank(_ lists: [[Int]]) -> [Int] {
        var seen = Set<Int>()
        var merged: [Int] = []
        for rank in 0..<(lists.map(\.count).max() ?? 0) {
            for list in lists where rank < list.count && seen.insert(list[rank]).inserted {
                merged.append(list[rank])
            }
        }
        return merged
    }

    /// Returns a single story, served from the cache when available. Throws
    /// `APIError.notFound` for a story that's been deleted.
    func getStory(id: Int) async throws -> StoryDetails {
        let entry = try await storyCache.entry(id: id)
        return StoryDetails(firebase: entry.story, fetchedAt: entry.fetchedAt)
    }

    /// Warms the cache for the given story ids ahead of display.
    func prefetchStories(ids: [Int]) async {
        await storyCache.prefetch(ids: ids)
    }

    /// Drops the given stories from the cache, so their next reads fetch
    /// current scores and comment counts — for pull-to-refresh.
    func invalidateStories(ids: [Int]) async {
        await storyCache.invalidate(ids)
    }

    /// The titles of the given stories, keyed by id. Missing stories are
    /// fetched first through the cache's bounded prefetch, so a feed the
    /// launch warm-up has already covered costs no requests at all.
    func storyTitles(ids: [Int]) async -> [Int: String] {
        await storyCache.prefetch(ids: ids)
        var titles: [Int: String] = [:]
        for id in ids {
            if let story = try? await storyCache.story(id: id) {
                titles[id] = story.title
            }
        }
        return titles
    }

    /// Warms thumbnails for the given story ids ahead of display. Resolves each
    /// story's page URL from the cache (a fast hit once `prefetchStories` has
    /// run) and hands the link URLs to the thumbnail cache. Text posts, which
    /// have no URL, are skipped.
    func prefetchThumbnails(ids: [Int]) async {
        await thumbnails.prefetch(urls: thumbnailURLs(for: ids))
    }

    /// A linked page's thumbnail — its Open Graph image, else its favicon —
    /// downsampled for a cell, or `nil` if neither could be loaded.
    func thumbnail(for pageURL: URL) async -> UIImage? {
        await thumbnails.thumbnail(for: pageURL)
    }

    /// Like `prefetchThumbnails(ids:)`, but returns only once every thumbnail
    /// has loaded (or failed), for when what follows should wait on them.
    private func loadThumbnails(ids: [Int]) async {
        let urls = await thumbnailURLs(for: ids)
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask { [thumbnails] in _ = await thumbnails.thumbnail(for: url) }
            }
        }
    }

    /// The linked pages of the given stories, in order. Text posts, which have
    /// no URL, are skipped.
    private func thumbnailURLs(for ids: [Int]) async -> [URL] {
        var urls: [URL] = []
        for id in ids {
            guard let story = try? await storyCache.story(id: id),
                  let urlString = story.url,
                  let url = URL(string: urlString) else { continue }
            urls.append(url)
        }
        return urls
    }

    // MARK: - Search

    /// Searches for stories, polls, or Show/Ask HN posts, returning their ids.
    ///
    /// `tags` and `numericFilters` are Algolia's own vocabulary, built by
    /// `SearchQuery` — the category tag, an optional `author_`, and numeric
    /// bounds on `num_comments`/`created_at_i`. Passing them through rather than
    /// re-deriving them here keeps one translation of a search in the app.
    func searchStoryIds(
        query: String,
        tags: [String],
        numericFilters: [String],
        page: Int
    ) async throws -> (ids: [Int], hasMore: Bool) {
        try await algolia.searchStoryIds(
            query: query, tags: tags, numericFilters: numericFilters, page: page
        )
    }

    /// Searches comments, returning them ready to display.
    func searchComments(
        query: String,
        tags: [String],
        numericFilters: [String],
        page: Int
    ) async throws -> (comments: [UserComment], hasMore: Bool) {
        try await algolia.searchComments(
            query: query, tags: tags, numericFilters: numericFilters, page: page
        )
    }

    // MARK: - Users

    /// A user's profile. Throws `APIError.notFound` for a name with no account.
    func getUser(for username: String) async throws -> User {
        try await User(from: algolia.getUserData(username))
    }

    /// Finds a user by name, tolerating the capitalisation someone typed.
    ///
    /// Algolia indexes no people: `/users/:username` is an exact match, and
    /// there's no user index to search loosely. So on a miss this retries the
    /// name lowercased — which is precisely what iOS's automatic
    /// capitalisation costs, and Hacker News names are overwhelmingly
    /// lowercase. Only the miss pays for a second request; `getUser(for:)`
    /// stays exact for callers that already hold a real username.
    ///
    /// `nil` when there's no such user, which is an answer rather than a
    /// failure; a lookup that couldn't be made throws.
    func findUser(named username: String) async throws -> User? {
        do {
            return try await getUser(for: username)
        } catch APIError.notFound {
            let lowercased = username.lowercased()
            guard lowercased != username else { return nil }
            do {
                return try await getUser(for: lowercased)
            } catch APIError.notFound {
                return nil
            }
        }
    }

    func getUserStories(username: String, page: Int) async throws -> (ids: [Int], hasMore: Bool) {
        try await algolia.getUserStoryIds(username: username, page: page)
    }

    /// A user's comments, newest first. Algolia supplies them in pages, but
    /// it indexes new comments a while after Hacker News takes them, so the
    /// first page also reads the user's realtime `submitted` list from
    /// Firebase and puts any comment newer than Algolia's newest on top — a
    /// comment just posted shows straight away.
    func getUserComments(username: String, page: Int) async throws -> (comments: [UserComment], hasMore: Bool) {
        guard page == 0 else {
            return try await algolia.getUserComments(username: username, page: page)
        }
        async let submitted = firebase.getUserAsync(username: username)?.submitted
        let indexed = try await algolia.getUserComments(username: username, page: 0)
        // Ids rise with time, so anything above Algolia's newest is newer
        // than all it has. Capped, as each costs requests of its own; the
        // gap is normally a comment or two.
        let newestIndexed = indexed.comments.first?.id ?? 0
        let unindexedIDs = await (submitted ?? [])
            .prefix { $0 > newestIndexed }
            .prefix(Self.unindexedCommentLimit)
        let unindexed = await unindexedComments(ids: Array(unindexedIDs), by: username)
        return (unindexed + indexed.comments, indexed.hasMore)
    }

    /// The most items `getUserComments` reads from Firebase to cover what
    /// Algolia hasn't indexed yet.
    private static let unindexedCommentLimit = 5

    /// The given items, read from Firebase, that are live comments by
    /// `username`, newest first. The list they come from mixes in stories,
    /// which are skipped, as is anything that can't be read.
    private func unindexedComments(ids: [Int], by username: String) async -> [UserComment] {
        await withTaskGroup(of: UserComment?.self) { group in
            for id in ids {
                group.addTask { await self.unindexedComment(id: id, by: username) }
            }
            var comments: [UserComment] = []
            for await comment in group {
                if let comment { comments.append(comment) }
            }
            return comments.sorted { $0.id > $1.id }
        }
    }

    /// One item from `unindexedComments(ids:by:)`, with the story it sits
    /// under — which a Firebase comment doesn't record, so it's looked up.
    private func unindexedComment(id: Int, by username: String) async -> UserComment? {
        guard let item = await firebase.getCommentAsync(id: id),
              item.type == "comment", item.by == username,
              item.deleted != true, item.dead != true,
              let text = item.text, let time = item.time else { return nil }
        let storyID = try? await threadLocation(ofItem: id).storyID
        let storyTitle: String? = if let storyID {
            try? await storyCache.story(id: storyID).title
        } else {
            nil
        }
        return UserComment(
            id: id,
            author: username,
            text: text.normalizeHtmlText(),
            storyTitle: storyTitle,
            storyId: storyID,
            timestamp: Date(timeIntervalSince1970: TimeInterval(time))
        )
    }

    /// A user's liked (upvoted) stories, most-recent first, for their own
    /// profile's "Liked" tab. Hacker News exposes `/upvoted` only to its owner, so
    /// `username` must be the signed-in user for this to return anything. `page`
    /// is 0-based to match the other user feeds.
    func getLikedStories(username: String, page: Int) async throws -> (ids: [Int], hasMore: Bool) {
        // NewsYCService pages the /upvoted list 1-based.
        try await newsYC.upvotedStoryIds(username: username, page: page + 1)
    }
}

private extension StoryDetails {
    /// Maps Firebase's story item, at the facade, so no service type reaches
    /// the app.
    init(firebase story: FirebaseStoryData, fetchedAt: Date) {
        self.init(
            title: story.title,
            by: story.by,
            score: story.score,
            timestamp: Date(timeIntervalSince1970: TimeInterval(story.time)),
            url: story.url.flatMap(URL.init(string:)),
            // Kept for links too: a link can be posted with text, which
            // Hacker News shows at the top of its thread.
            text: story.text?.normalizeHtmlText() ?? "",
            pollOptionIDs: story.parts ?? [],
            // `descendants` is the whole-thread total; `kids` only the
            // top-level replies, the fallback when it's absent.
            commentCount: story.descendants ?? story.kids?.count ?? 0,
            fetchedAt: fetchedAt
        )
    }
}
