//
//  TrendingReposCache.swift
//  Huck
//
//  Created by James Asbury on 11/1/26.
//

import Foundation

/// Caches the "Trending repos" ranking, behind the API facade.
///
/// Building it takes an Algolia search plus three feed lists (the lists come
/// from `StoryListCache`, so they're usually free). The ranking only shifts as
/// stories age and climb, so it's kept for a while rather than rebuilt on
/// every open.
actor TrendingReposCache {
    private let timeToLive: TimeInterval = 15 * 60

    /// Hits requested from Algolia. A week of GitHub stories with some
    /// traction is a few hundred, so one request covers it.
    private let candidateLimit = 300

    private var ids: [Int] = []
    private var fetchedAt: Date?
    /// The build in progress, so opens during one share its requests.
    private var inFlight: Task<[Int], any Error>?

    private let algolia: AlgoliaAPIService
    private let storyLists: StoryListCache

    init(algolia: AlgoliaAPIService, storyLists: StoryListCache) {
        self.algolia = algolia
        self.storyLists = storyLists
    }

    /// The trending repos' story ids, from memory when fresh, otherwise built.
    /// A failed build falls back to the last ranking, and only throws when
    /// there's none to fall back to.
    func storyIDs() async throws -> [Int] {
        if let fetchedAt, Date.now.timeIntervalSince(fetchedAt) < timeToLive {
            return ids
        }
        if let inFlight { return try await inFlight.value }

        let limit = candidateLimit
        let task = Task { [algolia, storyLists] in
            try await Self.build(candidateLimit: limit, algolia: algolia, storyLists: storyLists)
        }
        inFlight = task
        defer { inFlight = nil }
        do {
            let built = try await task.value
            ids = built
            fetchedAt = .now
            return built
        } catch {
            guard fetchedAt != nil else { throw error }
            return ids
        }
    }

    private static func build(
        candidateLimit: Int,
        algolia: AlgoliaAPIService,
        storyLists: StoryListCache
    ) async throws -> [Int] {
        let now = Date.now
        // The feed lists only lift repos already on the front pages, so the
        // ranking goes ahead without any that couldn't be read.
        async let top = (try? storyLists.ids(for: .topStories)) ?? []
        async let show = (try? storyLists.ids(for: .showStories)) ?? []
        async let best = (try? storyLists.ids(for: .bestStories)) ?? []
        async let hits = algolia.getRecentLinkStories(
            domain: "github.com",
            since: now.addingTimeInterval(-TrendingRepos.window),
            minPoints: TrendingRepos.minimumPoints,
            hitsPerPage: candidateLimit
        )

        let candidates = try await hits.compactMap { hit -> TrendingRepos.Candidate? in
            guard let id = Int(hit.objectID), let url = hit.url else { return nil }
            return TrendingRepos.Candidate(
                id: id,
                url: url,
                points: hit.points ?? 0,
                createdAt: Date(timeIntervalSince1970: TimeInterval(hit.createdAtI))
            )
        }
        return await TrendingRepos.rank(candidates, top: top, show: show, best: best, now: now)
    }
}
