//
//  CollectionsStore.swift
//  Huck
//
//  Created by James Asbury on 8/29/26.
//

import OSLog
import SwiftUI

/// The single source of truth for the device's collections — named, ordered
/// lists of story ids. Collections never touch Hacker News, so they don't
/// depend on being signed in: they belong to the device, are saved locally, and
/// sync across the user's devices through iCloud (`CollectionsCloudSync`).
/// Injected app-wide via the environment and observed by the home feed's "Your
/// Collections" section and the story options menu.
@MainActor
@Observable
final class CollectionsStore {
    /// The collections, in creation order — the store's single observed
    /// property, so reads in a view body refresh when it mutates.
    private(set) var collections: [StoryCollection] = []

    init() {
        let stored = CollectionsPersistence.load()
        collections = stored.collections.sorted { $0.createdAt < $1.createdAt }
        syncWithCloud()
    }

    /// Asks iCloud to exchange changes soon and merges what the store already
    /// holds. Run at launch and on returning to the foreground — the backstop
    /// for a change notification missed while suspended. Cheap: a no-op merge
    /// reads a few kilobytes from memory and publishes nothing.
    func syncWithCloud() {
        CollectionsCloudSync.synchronize()
        reconcileWithCloud()
    }

    /// Applies changes iCloud delivers from the user's other devices, for as
    /// long as the calling task runs. Start it once, at the app's root.
    func observeCloudChanges() async {
        guard CollectionsCloudSync.isEnabled else { return }
        // On an iCloud account switch the store now holds the new account's
        // collections; merging uploads this device's into it, as it would on
        // first sign-in.
        for await _ in CollectionsCloudSync.changes() {
            reconcileWithCloud()
        }
    }

    /// Whether the user is under the collection cap and may create another.
    var canCreateCollection: Bool {
        collections.count < CollectionsPersistence.maxCollections
    }

    /// Creates a collection with a trimmed `name`, appends it, and persists.
    /// Returns the new collection, or `nil` if the cap is reached or the name is
    /// blank.
    @discardableResult
    func createCollection(named name: String) -> StoryCollection? {
        guard canCreateCollection else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let collection = StoryCollection(name: trimmed)
        collections.append(collection)
        CollectionsCloudSync.save(collection)
        persist()
        return collection
    }

    /// Adds a story to a collection, then persists. No-op if the story is already
    /// in it or the collection no longer exists.
    func addStory(_ storyID: Int, to collectionID: StoryCollection.ID) {
        guard let index = collections.firstIndex(where: { $0.id == collectionID }),
              !collections[index].storyIDs.contains(storyID) else { return }
        collections[index].storyIDs.append(storyID)
        didModify(at: index)
    }

    /// Removes a story from a collection, then persists.
    func removeStory(_ storyID: Int, from collectionID: StoryCollection.ID) {
        guard let index = collections.firstIndex(where: { $0.id == collectionID }) else { return }
        collections[index].storyIDs.removeAll { $0 == storyID }
        didModify(at: index)
    }

    /// Whether a collection already contains a story — drives the checkmarks in
    /// the "Add to Collection" picker.
    func collection(_ collectionID: StoryCollection.ID, contains storyID: Int) -> Bool {
        collections.first { $0.id == collectionID }?.storyIDs.contains(storyID) ?? false
    }

    /// Deletes a collection entirely — here and, through iCloud, on the user's
    /// other devices — then persists.
    func deleteCollection(_ collectionID: StoryCollection.ID) {
        collections.removeAll { $0.id == collectionID }
        CollectionsCloudSync.remove(collectionID)
        persist()
    }

    // MARK: - Sync

    /// Stamps a just-edited collection, uploads it, and persists.
    private func didModify(at index: Int) {
        collections[index].modifiedAt = .now
        CollectionsCloudSync.save(collections[index])
        persist()
    }

    /// Merges iCloud's collections with the local ones (see
    /// `CollectionsMerge` for the rules), uploads what iCloud is missing, and
    /// persists. Run by `syncWithCloud()` and on every change from iCloud.
    private func reconcileWithCloud() {
        let merge = CollectionsMerge(local: collections, cloud: CollectionsCloudSync.snapshot())

        for removed in collections where !merge.collections.contains(where: { $0.id == removed.id }) {
            Logger.cloudSync.notice("Removing collection \(removed.id, privacy: .public): deleted on another device")
        }
        merge.uploads.forEach(CollectionsCloudSync.save)
        CollectionsCloudSync.removeTombstones(merge.expiredTombstones)

        // Only publish a real change, so views observing `collections` (and
        // the feeds reloading off them) don't churn on no-op syncs.
        if merge.collections != collections {
            collections = merge.collections
            persist()
        }
    }

    private func persist() {
        CollectionsPersistence.save(PersistedCollections(collections: collections))
    }
}
