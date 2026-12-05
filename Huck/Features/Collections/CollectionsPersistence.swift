//
//  CollectionsPersistence.swift
//  Huck
//
//  Created by James Asbury on 8/29/26.
//

import Foundation
import OSLog

/// A user-created collection: a named, ordered list of the story ids the user
/// has gathered. Order is preserved so a collection can show its stories in the
/// order they were added.
///
/// Stored on disk and in iCloud, where other devices may run older or newer
/// versions of Huck. Any field added later must be optional (or decoded with
/// `decodeIfPresent`) so data written before it still decodes — synthesized
/// `Codable` ignores default values and requires every non-optional key.
struct StoryCollection: Codable, Identifiable, Equatable, Hashable {
    let id: UUID
    var name: String
    var storyIDs: [Int]
    /// When the collection was made. Collections are listed in creation order,
    /// which lets each one sync independently without a separate order record.
    let createdAt: Date
    /// When the collection last changed — the tiebreak when two devices hold
    /// different versions of it, the newer one winning.
    var modifiedAt: Date

    init(id: UUID = UUID(), name: String, storyIDs: [Int] = [], createdAt: Date = .now) {
        self.id = id
        self.name = name
        self.storyIDs = storyIDs
        self.createdAt = createdAt
        modifiedAt = createdAt
    }
}

/// The device's collections in the shape we persist to disk. A struct (rather
/// than a bare array) so bookkeeping can live alongside the collections; the
/// same rule as `StoryCollection` applies to anything added here. (Files
/// written before tombstones also hold a `syncedIDs` key, which decoding
/// ignores.)
struct PersistedCollections: Codable {
    var collections: [StoryCollection] = []
}

/// Loads and saves `PersistedCollections` as a single JSON file in Application
/// Support. Collections belong to the device, not to a Hacker News account, so
/// there's one file regardless of who is signed in. This local copy is the
/// source of truth; `CollectionsCloudSync` mirrors it to iCloud.
enum CollectionsPersistence {
    /// The largest number of collections a user may create.
    static let maxCollections = 5

    private static var directoryURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Collections", isDirectory: true)
    }

    private static var fileURL: URL {
        directoryURL.appendingPathComponent("collections.json")
    }

    /// The stored collections, or empty state if nothing is saved yet.
    ///
    /// A file that exists but can't be loaded is moved aside first, so the
    /// next save can't overwrite the only copy. Without iCloud it may be all
    /// that's left of the user's collections, and a later version can recover
    /// it.
    static func load() -> PersistedCollections {
        if let stored = JSONFile.load(PersistedCollections.self, from: fileURL, name: "collections") {
            return stored
        }
        preserveUnreadableFile()
        return PersistedCollections()
    }

    /// Writes the collections atomically.
    static func save(_ collections: PersistedCollections) {
        JSONFile.save(collections, to: fileURL, name: "collections")
    }

    private static func preserveUnreadableFile() {
        guard FileManager.default.fileExists(atPath: fileURL.path()) else { return }
        let backupURL = directoryURL
            .appendingPathComponent("collections-unreadable-\(Int(Date.now.timeIntervalSince1970)).json")
        do {
            try FileManager.default.moveItem(at: fileURL, to: backupURL)
            Logger.persistence.error("Moved unreadable collections aside to \(backupURL.lastPathComponent, privacy: .public)")
        } catch {
            Logger.persistence.fault("Couldn't move unreadable collections aside: \(error, privacy: .public)")
        }
    }
}
