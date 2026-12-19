//
//  Story.swift
//  Huck
//
//  Created by James Asbury on 12/28/25.
//

import SwiftUI

/// One of Hacker News' front-page rankings. `Codable` so a feed left open can be
/// restored; the case names are stored, so don't rename them.
nonisolated enum FeedKind: String, Codable {
    case topStories
    case bestStories
    case newStories
    case askStories
    case showStories
    case jobStories

    func displayName() -> String {
        switch self {
        case .topStories:
            String(localized: "Top Stories")
        case .bestStories:
            String(localized: "Best Stories")
        case .newStories:
            String(localized: "New Stories")
        case .askStories:
            String(localized: "Ask Hacker News")
        case .showStories:
            String(localized: "Show Hacker News")
        case .jobStories:
            String(localized: "Job Listings")
        }
    }

    /// Short name used in the feed's search field prompt, e.g. "Search Jobs".
    var searchName: String {
        switch self {
        case .topStories:
            String(localized: "Top Stories")
        case .bestStories:
            String(localized: "Best Stories")
        case .newStories:
            String(localized: "New Stories")
        case .askStories:
            String(localized: "Ask HN")
        case .showStories:
            String(localized: "Show HN")
        case .jobStories:
            String(localized: "Jobs")
        }
    }
}

enum StoryType {
    case link
    case text
    case unknown
}

enum ThumbnailType {
    case loading
    case image(Image)
    case failed
    case text
}

/// A story's details, as the API layer returns them.
nonisolated struct StoryDetails: Sendable {
    /// How long a story's details are trusted before they're read again. Its
    /// score and comment count move by the minute on the front page, so this
    /// is short — but long enough that scrolling a feed and opening its
    /// threads don't keep re-asking. `StoryCache` keeps stories for as long.
    static let shelfLife: TimeInterval = 5 * 60

    let title: String
    let by: String
    let score: Int
    let timestamp: Date
    /// The linked page; `nil` for a text post.
    let url: URL?
    /// The post's body, as Markdown; empty when there's none, as for most links.
    let text: String
    /// A poll's options, in display order; empty for anything else.
    let pollOptionIDs: [Int]
    /// The whole thread's comment count, every nesting level included.
    let commentCount: Int
    /// When Hacker News was read for these details — which, coming from a
    /// cache, may be a while before they were asked for.
    let fetchedAt: Date

    /// Whether details fetched at `date` are still within their shelf life.
    static func areCurrent(fetchedAt date: Date) -> Bool {
        Date.now.timeIntervalSince(date) < shelfLife
    }
}

/// A story as the app shows it: its details from Hacker News, and its thumbnail.
///
/// There's one instance per story, shared by every view showing it — a feed
/// row, the thread, a profile — and reached through `model(for:)`. So when the
/// thread re-reads a story that's gone stale, the row behind it in the feed is
/// already showing the new numbers when the reader goes back.
///
/// Its content comes from the server alone: re-read when it goes stale, never
/// edited in place, which is why the fetched properties are `private(set)`.
/// Mutable, user-derived state — upvotes and their optimistic effect on the
/// score, saves, hides — lives in `InteractionStore`, keyed by story id.
@Observable
final class StoryModel: Equatable, Identifiable {
    let id: Int
    private(set) var storyType: StoryType
    private(set) var title: String
    private(set) var by: String
    private(set) var timestamp: Date
    private(set) var score: Int
    private(set) var url: URL?
    private(set) var commentCount: Int
    private(set) var thumbnailStatus: ThumbnailType
    /// The post's body — a text post's, or a link's posted with text — or
    /// `nil` when there's none, as for most links.
    private(set) var text: String?
    /// A poll's option ids, in order; empty for anything else. A poll is
    /// otherwise a text post — its question is the title and its body the text.
    private(set) var pollOptionIDs: [Int] = []

    var isPoll: Bool { !pollOptionIDs.isEmpty }

    /// How current the details on screen are, which decides whether
    /// `fetchData()` reads them again. No view draws from it, so it isn't
    /// observed: re-reading a story mustn't redraw what didn't change.
    private enum Freshness {
        /// Nothing read yet; the model is a placeholder.
        case unloaded
        /// Read from details fetched at this time, current until their shelf
        /// life runs out.
        case fetched(at: Date)
        /// Known to be out of date, whatever their age — see `markStale()`.
        case stale
    }

    @ObservationIgnored private var freshness = Freshness.unloaded

    /// Whether the details need reading — for the first time, or again.
    private var needsDetails: Bool {
        switch freshness {
        case .unloaded, .stale: true
        case let .fetched(date): !StoryDetails.areCurrent(fetchedAt: date)
        }
    }

    /// Why the story couldn't be loaded, if the last attempt failed; cleared by
    /// one that succeeds. `APIError.notFound` means there's nothing to load:
    /// the story was deleted or killed (see `isUnavailable`).
    private(set) var loadError: (any Error)?

    /// Whether the story's details have arrived, so there's something to show.
    var hasContent: Bool {
        storyType != .unknown
    }

    /// Whether the story is gone for good — deleted or killed — rather than
    /// not loaded yet or failed for a reason a retry might fix.
    var isUnavailable: Bool {
        (loadError as? APIError) == .notFound
    }

    // MARK: - Shared instances

    /// The live instance for each story, held weakly: a story stays here only
    /// while some view or feed is using it.
    private static var instances: [Int: WeakReference] = [:]

    /// When `instances` is next swept of stories nothing uses any more.
    /// Doubling it after each sweep keeps the sweeps' cost constant per
    /// story added.
    private static var sweepThreshold = 256

    private struct WeakReference {
        weak var model: StoryModel?
    }

    /// The story's shared instance, created on first use.
    static func model(for id: Int) -> StoryModel {
        if let model = instances[id]?.model { return model }
        let model = StoryModel(id: id)
        instances[id] = WeakReference(model: model)
        if instances.count > sweepThreshold {
            instances = instances.filter { $0.value.model != nil }
            sweepThreshold = max(256, instances.count * 2)
        }
        return model
    }

    private init(id: Int) {
        self.id = id
        storyType = .unknown
        title = ""
        by = ""
        timestamp = Date()
        score = 0
        commentCount = 0
        url = nil
        thumbnailStatus = .loading
        text = nil
    }

    // MARK: - Loading

    /// Loads the story's details if they're missing or stale, then its
    /// thumbnail unless `loadsThumbnail` is off — as it is while the reader
    /// has thumbnails hidden, so their images aren't fetched for nothing. A
    /// later call that asks for the thumbnail picks it up.
    ///
    /// Cheap to call whenever the story comes into view: with current details
    /// it returns at once, without a request or a suspension. Stale ones stay
    /// on screen until the new ones replace them.
    func fetchData(using api: any HackerNewsService, loadsThumbnail: Bool = true) async {
        if needsDetails {
            await fetchDetails(using: api)
        }
        // Nothing to show a thumbnail beside until the details first arrive.
        guard hasContent else { return }
        if loadsThumbnail, case .loading = thumbnailStatus {
            await fetchThumbnail(using: api)
        }
    }

    /// Reads the story's details into the model.
    private func fetchDetails(using api: any HackerNewsService) async {
        let details: StoryDetails
        do {
            details = try await api.getStory(id: id)
        } catch {
            // A cancelled load (a row scrolled away) isn't a failure; the next
            // appearance simply tries again. Nor is a failed re-read: the
            // details from before are still there and still good.
            if !error.isCancellation, case .unloaded = freshness { loadError = error }
            return
        }
        // Only when there was one: an error isn't `Equatable`, so writing it
        // redraws every view that reads it even when nothing changed.
        if loadError != nil { loadError = nil }

        if hasContent {
            // A re-read changes numbers already on screen; animated, they read
            // as an update rather than a glitch. A first read fills a
            // placeholder, which shouldn't roll up from zero.
            withAnimation { apply(details) }
        } else {
            apply(details)
        }
        freshness = .fetched(at: details.fetchedAt)
    }

    /// Copies `details` into the observed properties. Only the ones that
    /// changed redraw anything: `@Observable` skips writes of an equal value.
    private func apply(_ details: StoryDetails) {
        storyType = details.url == nil ? .text : .link
        url = details.url
        // No body comes through as an empty string.
        text = details.text.isEmpty ? nil : details.text
        title = details.title
        by = details.by
        timestamp = details.timestamp
        score = details.score
        pollOptionIDs = details.pollOptionIDs
        commentCount = details.commentCount
    }

    /// Marks the details as out of date, so the next `fetchData()` reads them
    /// again however recently they were fetched. Pair it with invalidating
    /// the story in the cache, or the re-read is served the same details.
    func markStale() {
        if hasContent { freshness = .stale }
    }

    /// Re-reads the story now, picking up a new score and comment count. Call
    /// after `HackerNewsAPI.invalidateThread(for:)`, or the cache just serves
    /// it back. The current values stay on screen until the new ones arrive,
    /// and stay put if the fetch fails.
    func reloadData(using api: any HackerNewsService) async {
        markStale()
        await fetchData(using: api)
    }

    /// Resolves the cell's thumbnail from the shared cache. Text posts and
    /// missing-URL posts get their placeholder state directly.
    private func fetchThumbnail(using api: any HackerNewsService) async {
        guard storyType == .link else {
            thumbnailStatus = .text
            return
        }
        guard let url else {
            thumbnailStatus = .failed
            return
        }
        if let image = await api.thumbnail(for: url) {
            thumbnailStatus = .image(Image(uiImage: image))
        } else {
            thumbnailStatus = .failed
        }
    }

    /// The link's host with a leading "www." stripped, e.g. "github.com". Nil for
    /// text posts or links without a host. Shown after the title in the feed when
    /// the "Display story domain" setting is on.
    var displayDomain: String? {
        guard let host = url?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The story's Hacker News discussion page — the canonical permalink to the
    /// post itself, valid for every post type. Used as the Share target and the
    /// "Copy Hacker News Link" action. The string is a fixed, always-valid URL.
    var hackerNewsURL: URL {
        URL(string: "https://news.ycombinator.com/item?id=\(id)")!
    }

    /// The linked article's URL for link posts; `nil` for text posts (Ask/Show
    /// HN and self-posts), whose only link is the Hacker News page.
    var contentURL: URL? {
        url
    }

    /// Two models are equal when they're the same story. Compared by id alone,
    /// which never changes: comparing an observed property such as the title
    /// would make whatever compares stories — a list diffing its rows — depend
    /// on that property, and redraw as each story's details arrived.
    static func == (lhs: StoryModel, rhs: StoryModel) -> Bool {
        lhs.id == rhs.id
    }
}
