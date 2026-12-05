//
//  CollectionsMerge.swift
//  Huck
//
//  Created by James Asbury on 12/5/26.
//

import Foundation

/// Merges the device's collections with what iCloud holds. Pure — it reads no
/// store and writes nothing — so the rules that decide whether a user's data
/// survives can be tested directly. `CollectionsStore` applies the result.
///
/// The rules, for each collection id:
/// - a tombstone at least as new as the collection's last edit: deleted on
///   another device, so it goes;
/// - in iCloud but unreadable here: kept as it is locally and not uploaded, so
///   an older version never overwrites a newer one it can't read;
/// - in both: the more recently modified version wins, on both sides (a tie
///   goes to iCloud, so devices agree rather than trade uploads);
/// - only in iCloud: new from another device, so it's added here;
/// - only here: uploaded. Missing from iCloud never means deleted — the store
///   may simply not have downloaded yet.
struct CollectionsMerge: Equatable {
    /// How long a tombstone stays in iCloud. Long enough for any device in
    /// regular use to have seen it; a device away for longer re-uploads the
    /// collection instead, which errs toward keeping data.
    static let tombstoneLifetime: TimeInterval = 180 * 24 * 60 * 60

    /// The device's collections after the merge, in creation order.
    var collections: [StoryCollection] = []
    /// Collections iCloud is missing or holds an older version of.
    var uploads: [StoryCollection] = []
    /// Tombstones past `tombstoneLifetime`, to clear from iCloud.
    var expiredTombstones: Set<StoryCollection.ID> = []

    init(local: [StoryCollection], cloud: CollectionsCloudSync.Snapshot, now: Date = .now) {
        var remote = cloud.collections

        for local in local {
            let cloudVersion = remote.removeValue(forKey: local.id)
            if let deletedAt = cloud.tombstones[local.id], deletedAt >= local.modifiedAt {
                continue
            } else if cloud.unreadableIDs.contains(local.id) {
                collections.append(local)
            } else if let cloudVersion, cloudVersion.modifiedAt >= local.modifiedAt {
                collections.append(cloudVersion)
            } else {
                uploads.append(local)
                collections.append(local)
            }
        }
        for cloudVersion in remote.values {
            if let deletedAt = cloud.tombstones[cloudVersion.id], deletedAt >= cloudVersion.modifiedAt {
                continue
            }
            collections.append(cloudVersion)
        }
        collections.sort { $0.createdAt < $1.createdAt }

        expiredTombstones = Set(
            cloud.tombstones.filter { now.timeIntervalSince($0.value) > Self.tombstoneLifetime }.keys
        )
    }
}
