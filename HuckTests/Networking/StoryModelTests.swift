//
//  StoryModelTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

/// One shared model per story, and when it reads its details again.
///
/// Models are shared app-wide, so each test reads a story no other test loads
/// into a model, and counts only requests made after its own first read.
@MainActor
struct StoryModelTests {
    /// Counts requests on their way to the recorded fixtures.
    private final class CountingTransport: HTTPTransport, @unchecked Sendable {
        private let fixtures: FixtureTransport
        private let lock = NSLock()
        private var count = 0

        init(store: FixtureStore) {
            fixtures = FixtureTransport(store: store)
        }

        var requestCount: Int { lock.withLock { count } }

        func data(
            for request: URLRequest,
            kind: RequestKind,
            endpoint: String?
        ) async throws -> (Data, HTTPURLResponse) {
            lock.withLock { count += 1 }
            return try await fixtures.data(for: request, kind: kind, endpoint: endpoint)
        }
    }

    // MARK: Sharing

    @Test func aStoryHasOneModelWhereverItsShown() {
        let model = StoryModel.model(for: 9_100_001)
        #expect(StoryModel.model(for: 9_100_001) === model)
        #expect(StoryModel.model(for: 9_100_002) !== model)
    }

    @Test func aModelNothingUsesIsReleased() {
        var model: StoryModel? = StoryModel.model(for: 9_100_003)
        weak let released = model
        model = nil
        #expect(released == nil)
    }

    @Test func aThreadOpensOnWhatItsFeedRowLoaded() async throws {
        let store = try #require(FixtureStore.bundled)
        let api = HackerNewsAPI(transport: FixtureTransport(store: store))
        let id = try await api.getStoryIds(kind: .bestStories)[0]
        let feed = StoryFeed.fixed([id])
        await feed.loadMore(using: api)

        let thread = StoryModel.model(for: id)
        #expect(thread === feed.stories.first)
        #expect(thread.hasContent)
    }

    // MARK: Freshness

    @Test func currentDetailsAreNotReadAgain() async throws {
        let transport = try CountingTransport(store: #require(FixtureStore.bundled))
        let api = HackerNewsAPI(transport: transport)
        let id = try await api.getStoryIds(kind: .newStories)[0]
        let model = StoryModel.model(for: id)

        await model.fetchData(using: api, loadsThumbnail: false)
        let afterFirstRead = transport.requestCount
        await model.fetchData(using: api, loadsThumbnail: false)

        #expect(model.hasContent)
        #expect(transport.requestCount == afterFirstRead)
    }

    @Test func staleDetailsAreReadAgainPastTheCache() async throws {
        let transport = try CountingTransport(store: #require(FixtureStore.bundled))
        let api = HackerNewsAPI(transport: transport)
        let id = try await api.getStoryIds(kind: .showStories)[0]
        let model = StoryModel.model(for: id)
        await model.fetchData(using: api, loadsThumbnail: false)
        let afterFirstRead = transport.requestCount

        await api.invalidateStories(ids: [id])
        model.markStale()
        await model.fetchData(using: api, loadsThumbnail: false)

        #expect(transport.requestCount == afterFirstRead + 1)
    }
}
