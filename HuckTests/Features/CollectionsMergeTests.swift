//
//  CollectionsMergeTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

struct CollectionsMergeTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func collection(_ name: String, stories: [Int] = [], modifiedAfter seconds: TimeInterval = 0) -> StoryCollection {
        var collection = StoryCollection(name: name, storyIDs: stories, createdAt: start)
        collection.modifiedAt = start.addingTimeInterval(seconds)
        return collection
    }

    private func snapshot(
        _ collections: [StoryCollection] = [],
        tombstones: [UUID: Date] = [:],
        unreadable: Set<UUID> = []
    ) -> CollectionsCloudSync.Snapshot {
        CollectionsCloudSync.Snapshot(
            collections: Dictionary(uniqueKeysWithValues: collections.map { ($0.id, $0) }),
            tombstones: tombstones,
            unreadableIDs: unreadable
        )
    }

    /// The restored-device case: the store hasn't downloaded yet, so it's
    /// empty. Nothing local may be lost; everything is uploaded instead.
    @Test func emptyCloudKeepsAndUploadsLocal() {
        let local = [collection("A"), collection("B")]
        let merge = CollectionsMerge(local: local, cloud: snapshot(), now: start)
        #expect(merge.collections == local)
        #expect(merge.uploads == local)
    }

    /// The reinstall case: nothing local, everything comes from iCloud.
    @Test func cloudOnlyCollectionsAreAdded() {
        let cloud = [collection("A")]
        let merge = CollectionsMerge(local: [], cloud: snapshot(cloud), now: start)
        #expect(merge.collections == cloud)
        #expect(merge.uploads.isEmpty)
    }

    @Test func newerVersionWins() {
        let old = collection("A", stories: [1])
        var new = old
        new.storyIDs = [1, 2]
        new.modifiedAt = start.addingTimeInterval(10)

        let cloudNewer = CollectionsMerge(local: [old], cloud: snapshot([new]), now: start)
        #expect(cloudNewer.collections == [new])
        #expect(cloudNewer.uploads.isEmpty)

        let localNewer = CollectionsMerge(local: [new], cloud: snapshot([old]), now: start)
        #expect(localNewer.collections == [new])
        #expect(localNewer.uploads == [new])
    }

    @Test func unchangedCollectionIsNotReuploaded() {
        let a = collection("A")
        let merge = CollectionsMerge(local: [a], cloud: snapshot([a]), now: start)
        #expect(merge.collections == [a])
        #expect(merge.uploads.isEmpty)
    }

    @Test func tombstoneDeletesOlderCollection() {
        let a = collection("A")
        let tombstone = [a.id: start.addingTimeInterval(5)]
        #expect(CollectionsMerge(local: [a], cloud: snapshot(tombstones: tombstone), now: start).collections.isEmpty)
        // A lingering copy in iCloud from a race is ignored too.
        #expect(CollectionsMerge(local: [], cloud: snapshot([a], tombstones: tombstone), now: start).collections.isEmpty)
    }

    /// Edited on one device after being deleted on another: the edit survives.
    @Test func editAfterDeletionSurvives() {
        let a = collection("A", modifiedAfter: 10)
        let merge = CollectionsMerge(local: [a], cloud: snapshot(tombstones: [a.id: start]), now: start)
        #expect(merge.collections == [a])
        #expect(merge.uploads == [a])
    }

    /// Written by a newer Huck: kept as-is locally, and never overwritten.
    @Test func unreadableCloudCollectionIsLeftAlone() {
        let a = collection("A")
        let merge = CollectionsMerge(local: [a], cloud: snapshot(unreadable: [a.id]), now: start)
        #expect(merge.collections == [a])
        #expect(merge.uploads.isEmpty)
    }

    @Test func onlyOldTombstonesExpire() {
        let old = UUID()
        let recent = UUID()
        let now = start.addingTimeInterval(CollectionsMerge.tombstoneLifetime + 1)
        let merge = CollectionsMerge(
            local: [],
            cloud: snapshot(tombstones: [old: start, recent: now]),
            now: now
        )
        #expect(merge.expiredTombstones == [old])
    }

    /// Files written before tombstones carry a `syncedIDs` key; they must
    /// still decode.
    @Test func decodesLegacyPersistedFile() throws {
        let a = collection("A", stories: [42])
        let legacy = """
        {"collections":[\(String(decoding: try JSONEncoder().encode(a), as: UTF8.self))],"syncedIDs":["\(a.id.uuidString)"]}
        """
        let decoded = try JSONDecoder().decode(PersistedCollections.self, from: Data(legacy.utf8))
        #expect(decoded.collections == [a])
    }
}
