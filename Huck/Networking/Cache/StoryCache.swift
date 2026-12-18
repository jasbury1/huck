//
//  StoryCache.swift
//  Huck
//
//  Created by James Asbury on 12/24/25.
//

import Foundation

/// Caches stories by id, behind the API facade.
///
/// `StoryCache` is an internal detail of the API layer — callers reach it only through
/// `HackerNewsAPI` (`getStory` / `prefetchStories`), never directly.
///
/// Storage, request coalescing, and LRU eviction all come from the shared `LRUCache`;
/// this type adds the story-specific fetch, a time-to-live, and the
/// bounded-concurrency prefetch pass on top.
///
/// The time-to-live is what keeps a story's score and comment count honest. The
/// launch warm-up caches most of the main feeds at once, and the app can live
/// in the background for days; without one, a story read while it had two
/// comments would show two for as long as the app stayed alive.
actor StoryCache {
    /// How many stories are kept. Sized to hold the launch warm-up — most of
    /// the Top, Best, New and Show lists at once (see
    /// `HackerNewsAPI.warmLaunchFeeds()`) — with room to browse beyond them.
    static let capacity = 1000

    /// How long a cached story is served before it's re-fetched. Long enough
    /// that scrolling a feed and opening its threads cost no repeat requests,
    /// short enough that its numbers are never far behind — the same span as
    /// `CommentCache`, so a thread and its header age together.
    static let timeToLive: TimeInterval = 5 * 60

    private struct Entry: Sendable {
        let story: FirebaseStoryData
        let fetchedAt: Date

        var isFresh: Bool { Date.now.timeIntervalSince(fetchedAt) < StoryCache.timeToLive }
    }

    private let cache = LRUCache<Int, Entry>(capacity: capacity)

    /// Maximum number of concurrent fetches during a prefetch pass.
    private let maxConcurrentPrefetches = 8

    private let firebase: FirebaseAPIService

    init(firebase: FirebaseAPIService) {
        self.firebase = firebase
    }

    /// Returns a story, from the cache while fresh and fetched otherwise.
    /// Concurrent calls for the same id share one network request.
    ///
    /// A failed re-fetch falls back to the copy already held, however old —
    /// slightly stale numbers beat an error row — so this throws only when
    /// there's none, or when the story has been deleted (`APIError.notFound`).
    func story(id: Int) async throws -> FirebaseStoryData {
        let held = await cache.cachedValue(for: id)
        if let held, held.isFresh { return held.story }
        // Drop the stale copy so the fetch below actually runs; it's kept
        // here to fall back on.
        if held != nil { await cache.remove(id) }
        do {
            return try await cache.value(for: id) { [firebase] in
                try await Entry(story: firebase.getStoryAsync(id: id), fetchedAt: .now)
            }.story
        } catch {
            guard let held, !error.isCancellation, (error as? APIError) != .notFound else { throw error }
            // Back in the cache, still stamped stale, so the next read retries.
            await cache.insert(held, for: id)
            return held.story
        }
    }

    /// Drops the cached stories for `ids`, so their next reads re-fetch them.
    ///
    /// The time-to-live covers stories going stale on their own; this covers
    /// the times they're known or asked to be. The reader commenting is one —
    /// the comment machinery compares Algolia's tree against the cached
    /// `descendants` count to decide whether its index is stale — and pulling
    /// to refresh, an explicit ask for current numbers, is the other.
    func invalidate(_ ids: some Sequence<Int>) async {
        for id in ids {
            await cache.remove(id)
        }
    }

    /// Warms the cache for the given ids, fetching missing ones in parallel with a
    /// bounded degree of concurrency. Ids already cached or in flight cost nothing —
    /// `story(id:)` serves them without a network request.
    func prefetch(ids: [Int]) async {
        var iterator = ids.makeIterator()
        await withTaskGroup(of: Void.self) { group in
            var active = 0
            // Seed the group up to the concurrency limit.
            while active < maxConcurrentPrefetches, let id = iterator.next() {
                group.addTask { _ = try? await self.story(id: id) }
                active += 1
            }
            // As each finishes, start the next pending id.
            while await group.next() != nil {
                active -= 1
                if let id = iterator.next() {
                    group.addTask { _ = try? await self.story(id: id) }
                    active += 1
                }
            }
        }
    }
}
