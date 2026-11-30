//
//  StoryListCache.swift
//  Huck
//
//  Created by James Asbury on 10/3/26.
//

import Foundation

/// Caches the ranked id lists behind the main feeds (Top, Best, New, …), behind
/// the API facade.
///
/// Opening a feed starts from its list, so caching stories alone isn't enough
/// for a feed to appear instantly: without this, every open would wait on a
/// Firebase round trip before a single row could draw. The launch warm-up
/// fills it, so the feeds it covers open with no request at all.
///
/// The time-to-live is short because these lists are why the feeds use
/// Firebase — rankings move by the minute. Pull-to-refresh bypasses it
/// (see `refresh(_:)`).
actor StoryListCache {
    private let timeToLive: TimeInterval = 2 * 60

    private struct Entry {
        let ids: [Int]
        let fetchedAt: Date
    }

    private var entries: [FeedKind: Entry] = [:]
    /// Fetches in progress, so a feed opened mid-warm-up shares its request.
    private var inFlight: [FeedKind: Task<[Int], any Error>] = [:]

    private let firebase: FirebaseAPIService

    init(firebase: FirebaseAPIService) {
        self.firebase = firebase
    }

    /// The feed's ids, from memory when fresh, otherwise fetched. A failed
    /// fetch falls back to the list already held, however old — a feed that's
    /// a few minutes stale beats an error — and only throws when there's none.
    func ids(for kind: FeedKind) async throws -> [Int] {
        if let entry = entries[kind],
           Date.now.timeIntervalSince(entry.fetchedAt) < timeToLive {
            return entry.ids
        }
        do {
            return try await fetch(kind)
        } catch {
            guard let held = entries[kind]?.ids, !error.isCancellation else { throw error }
            return held
        }
    }

    /// Fetches the feed's current ranking regardless of age, for
    /// pull-to-refresh. Unlike `ids(for:)`, a failure throws even when a list
    /// is held: the reader asked for the current one, and should hear that
    /// they didn't get it.
    func refresh(_ kind: FeedKind) async throws -> [Int] {
        try await fetch(kind)
    }

    private func fetch(_ kind: FeedKind) async throws -> [Int] {
        if let existing = inFlight[kind] { return try await existing.value }

        let task = Task { [firebase] in try await firebase.getStoryIdsAsync(kind: kind) }
        inFlight[kind] = task
        defer { inFlight[kind] = nil }
        let ids = try await task.value
        entries[kind] = Entry(ids: ids, fetchedAt: .now)
        return ids
    }
}
