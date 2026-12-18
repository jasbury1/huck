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

/// An immutable, write-once snapshot of a story's server-fetched content.
///
/// A `StoryModel` is populated by `fetchData()` from the server alone — re-read,
/// when it's gone stale, but never edited in place — so the same story shown by
/// multiple instances (feed row, comments view, profile) reads identically. All *mutable*, user-derived state —
/// upvotes and their optimistic effect on the score, saves, hides — lives in
/// `InteractionStore`, keyed by story id, rather than on these per-view instances.
///
/// This is a deliberate design rule; see `docs/story-state-ownership.md`. The
/// fetched properties are `private(set)` to enforce it: mutating one instance's
/// content would silently desync the others (this is what caused the upvote score
/// drift bug). If a field ever needs to change over time (e.g. a live-refreshing
/// score), route it through an id-keyed store overlay — do not make it settable.
/// A story's details, as the API layer returns them.
nonisolated struct StoryDetails: Sendable {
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
}

@Observable
class StoryModel: Equatable, Identifiable {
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

    /// Whether `fetchData()` has populated this model's details. A
    /// `StoryModel` instance is retained by its `StoryFeed` across cell
    /// recycling, so this guard keeps a row that scrolls back into view from
    /// re-fetching and, crucially, from briefly rendering as an empty placeholder.
    /// The thumbnail is tracked by `thumbnailStatus` leaving `.loading`.
    private var isLoaded = false

    /// Whether the details on screen are known to be out of date, so the next
    /// `fetchData()` re-reads them. They stay up meanwhile, and stay up for
    /// good if the re-read fails. Set by `markStale()`.
    private var needsReload = false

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

    init(id: Int) {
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

    /// Loads the story's details, then its thumbnail unless `loadsThumbnail`
    /// is off — as it is while the reader has thumbnails hidden, so their
    /// images aren't fetched for nothing. A later call that asks for the
    /// thumbnail picks it up.
    func fetchData(using api: any HackerNewsService, loadsThumbnail: Bool = true) async {
        // Already populated (e.g. a recycled row) — the existing values stay
        // on screen with no placeholder flash.
        if !isLoaded || needsReload {
            guard await fetchDetails(using: api) else { return }
            isLoaded = true
            needsReload = false
        }
        if loadsThumbnail, case .loading = thumbnailStatus {
            await fetchThumbnail(using: api)
        }
    }

    /// Reads the story's details into the model; `false` if they couldn't be.
    private func fetchDetails(using api: any HackerNewsService) async -> Bool {
        let story: StoryDetails
        do {
            story = try await api.getStory(id: id)
        } catch {
            // A cancelled load (a row scrolled away) isn't a failure; the next
            // appearance simply tries again. Nor is a failed re-read: the
            // details from before are still there and still good.
            if !error.isCancellation, !isLoaded { loadError = error }
            return false
        }
        // Only when there was one: writing an observed property, even with
        // the same value, redraws every view that reads it.
        if loadError != nil { loadError = nil }

        storyType = story.url == nil ? .text : .link
        url = story.url
        // No body comes through as an empty string.
        text = story.text.isEmpty ? nil : story.text
        title = story.title
        by = story.by
        timestamp = story.timestamp
        score = story.score
        pollOptionIDs = story.pollOptionIDs
        commentCount = story.commentCount
        return true
    }

    /// Marks the details as out of date, so the next `fetchData()` re-reads
    /// them — for a feed that's been refreshed, whose rows are reused. The
    /// re-read goes through the story cache, so it's free while that's fresh;
    /// invalidate the cache first to force current numbers.
    func markStale() {
        if isLoaded { needsReload = true }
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
