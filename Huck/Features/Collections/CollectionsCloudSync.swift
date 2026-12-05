//
//  CollectionsCloudSync.swift
//  Huck
//
//  Created by James Asbury on 10/11/26.
//

import Foundation
import OSLog

/// Mirrors collections to the iCloud key-value store so they follow the user
/// across their devices. The local file (`CollectionsPersistence`) stays the
/// source of truth — this is only the transport — so collections keep working
/// with iCloud signed out, and nothing essential depends on iCloud.
///
/// Each collection is stored under its own key rather than all of them under
/// one. The key-value store resolves conflicts per key, last writer wins, so
/// two devices editing *different* collections never overwrite each other. The
/// data is tiny — a few collections of story ids — far inside the store's 1 MB
/// quota.
///
/// Deleting a collection leaves a tombstone: a key recording when it was
/// deleted. A collection missing from the store therefore never means it was
/// deleted — only a tombstone does. Absence can't be trusted: the store starts
/// empty on a freshly restored device and fills in whenever iCloud gets to it,
/// and a version written by a newer Huck may not decode here. See
/// `docs/architecture/collections.md`.
enum CollectionsCloudSync {
    /// Everything the store holds about collections, read in one pass.
    struct Snapshot: Equatable {
        var collections: [StoryCollection.ID: StoryCollection] = [:]
        /// When each deleted collection was deleted.
        var tombstones: [StoryCollection.ID: Date] = [:]
        /// Collections that are in the store but didn't decode — most likely
        /// written by a newer version of Huck on another device. They exist;
        /// this version just can't read them, so they must be left alone.
        var unreadableIDs: Set<StoryCollection.ID> = []
    }

    /// Whether this build syncs at all (`BuildConfiguration.isCloudSyncEnabled`).
    /// While off, every method here is a no-op and collections stay on the
    /// device.
    static var isEnabled: Bool { BuildConfiguration.isCloudSyncEnabled }

    private static let collectionPrefix = "collection."
    private static let tombstonePrefix = "deleted."
    private static var store: NSUbiquitousKeyValueStore { .default }

    /// Whether sync is on and the device is signed in to iCloud — whether
    /// changes here actually reach the user's other devices.
    static var isAvailable: Bool {
        isEnabled && FileManager.default.ubiquityIdentityToken != nil
    }

    /// Every collection and tombstone currently in iCloud.
    static func snapshot() -> Snapshot {
        guard isEnabled else { return Snapshot() }
        let decoder = JSONDecoder()
        var snapshot = Snapshot()
        for (key, value) in store.dictionaryRepresentation {
            if let id = id(in: key, after: collectionPrefix) {
                do {
                    guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
                    let collection = try decoder.decode(StoryCollection.self, from: data)
                    snapshot.collections[collection.id] = collection
                } catch {
                    Logger.cloudSync.error("Leaving alone iCloud collection \(key, privacy: .public) that didn't decode: \(error, privacy: .public)")
                    snapshot.unreadableIDs.insert(id)
                }
            } else if let id = id(in: key, after: tombstonePrefix), let seconds = value as? Double {
                snapshot.tombstones[id] = Date(timeIntervalSince1970: seconds)
            }
        }
        return snapshot
    }

    /// Uploads a collection, replacing any earlier version of it. Clears any
    /// tombstone for it: a collection saved after its deletion was edited
    /// since, and the edit outlives the deletion.
    static func save(_ collection: StoryCollection) {
        guard isEnabled else { return }
        do {
            try store.set(JSONEncoder().encode(collection), forKey: collectionPrefix + collection.id.uuidString)
            store.removeObject(forKey: tombstonePrefix + collection.id.uuidString)
        } catch {
            Logger.cloudSync.fault("Couldn't encode collection \(collection.id, privacy: .public) for iCloud: \(error, privacy: .public)")
        }
    }

    /// Removes a collection from iCloud and leaves a tombstone in its place,
    /// which deletes it on the user's other devices.
    static func remove(_ id: StoryCollection.ID, at date: Date = .now) {
        guard isEnabled else { return }
        store.removeObject(forKey: collectionPrefix + id.uuidString)
        store.set(date.timeIntervalSince1970, forKey: tombstonePrefix + id.uuidString)
    }

    /// Drops tombstones that have done their job. A device that still holds
    /// the collection after this would upload it again — the safe direction.
    static func removeTombstones(_ ids: some Sequence<StoryCollection.ID>) {
        guard isEnabled else { return }
        for id in ids {
            store.removeObject(forKey: tombstonePrefix + id.uuidString)
        }
    }

    /// Asks the store to exchange changes with iCloud soon. Call at launch, as
    /// Apple recommends, so changes made elsewhere arrive promptly.
    static func synchronize() {
        guard isEnabled else { return }
        store.synchronize()
    }

    /// Fires each time iCloud changes the store underneath us — another
    /// device's edit, the first download after install, or a switch of iCloud
    /// account — for as long as the caller iterates. Every one is handled the
    /// same way: merge again. Quota violations are logged rather than
    /// surfaced: they can't realistically happen at this data size, and the
    /// local copy is intact.
    static func changes() -> some AsyncSequence<Void, Never> {
        // No `object` filter: the store isn't `Sendable`, and the default
        // store is the only one in the app, so every notification is its.
        NotificationCenter.default
            .notifications(named: NSUbiquitousKeyValueStore.didChangeExternallyNotification)
            .compactMap { notification -> Void? in
                let reason = notification.userInfo?[NSUbiquitousKeyValueStoreChangeReasonKey] as? Int
                switch reason {
                case NSUbiquitousKeyValueStoreAccountChange:
                    Logger.cloudSync.notice("iCloud account changed")
                case NSUbiquitousKeyValueStoreQuotaViolationChange:
                    Logger.cloudSync.error("iCloud key-value quota exceeded while syncing collections")
                    return nil
                default:
                    break
                }
                return ()
            }
    }

    /// The collection id a store key names, if it starts with `prefix`.
    private static func id(in key: String, after prefix: String) -> StoryCollection.ID? {
        guard key.hasPrefix(prefix) else { return nil }
        return UUID(uuidString: String(key.dropFirst(prefix.count)))
    }
}
