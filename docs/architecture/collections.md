# Collections — storage, sync, and keeping them safe

This document explains how Huck stores a user's collections, syncs them across
their devices through iCloud, and makes sure they aren't lost when the app is
updated, reinstalled, or restored onto a new phone. The code is in
`Huck/Features/Collections/`.

"Collections" here means the user's own collections: named, ordered lists of
story ids, shown under **Your Collections** on the home screen. The curated,
read-only **Huck's Collections** (`HuckCollections.swift`) ship with the app and
are never stored or synced.

## The cast of characters

| Piece | Where | Role |
|---|---|---|
| `StoryCollection` | `CollectionsPersistence.swift` | One collection: id, name, story ids, `createdAt`, `modifiedAt` |
| `CollectionsPersistence` | `CollectionsPersistence.swift` | Reads and writes the local JSON file, the source of truth |
| `CollectionsCloudSync` | `CollectionsCloudSync.swift` | The iCloud key-value store: collections, tombstones, change notifications |
| `CollectionsMerge` | `CollectionsMerge.swift` | Pure merge of local and iCloud state; holds every conflict rule |
| `CollectionsStore` | `CollectionsStore.swift` | The `@Observable` store views read; applies edits and merge results |

`ContentView` creates one `CollectionsStore` and injects it into the
environment. A `.task` there runs `observeCloudChanges()` for the app's whole
lifetime.

## Collections belong to the device, not the HN account

Collections never touch Hacker News, so they don't depend on being signed in.
There's one set per device no matter which HN user is signed in, and iCloud
carries it to the user's other devices. The same split explains why the info
popover says "No Account Needed".

## Local storage: the source of truth

The device's collections live in a single file:

```
Application Support/Collections/collections.json
```

- **Shape:** `PersistedCollections { collections: [StoryCollection] }`, encoded
  as JSON by `JSONFile` and written atomically.
- **Every change goes to disk at once.** `CollectionsStore` saves after every
  create, add, remove, delete, and after any merge that changes something.
- **Backed up.** Application Support is included in iCloud and Finder device
  backups. Nothing in Huck excludes it.
- **Survives app updates.** iOS keeps the app container across updates.
- **Removed on uninstall.** Uninstalling deletes the container. The iCloud copy
  (below) is what brings collections back.

### When the local file can't be read

If `collections.json` exists but can't be read or decoded,
`CollectionsPersistence.load()` **moves it aside** to
`collections-unreadable-<unix time>.json` before the store starts empty.
Without this, the next save would overwrite what might be the only copy of the
user's data (for example, a user who doesn't use iCloud). The failure is logged
to the `Persistence` category, and a later version can recover the file.

### Changing the data format

Other devices may be running older or newer versions of Huck, and old files
stay on disk for a long time. Swift's generated `Codable` **ignores default
values**: a non-optional property requires its key to be present when
decoding. So:

- New fields on `StoryCollection` or `PersistedCollections` must be `Optional`,
  or decoded with `decodeIfPresent` in a custom `init(from:)`.
- Never rename or remove an existing key.
- Removing a field is safe, since decoding ignores unknown keys. Older files
  still contain a `syncedIDs` key from the previous sync design. It is ignored,
  and `decodesLegacyPersistedFile` in the tests keeps that true.

## iCloud: the transport

Sync uses `NSUbiquitousKeyValueStore`, the iCloud key-value store. It was
chosen over CloudKit because the data is tiny (at most five lists of integers),
it needs no schema or server setup, and it works the same in TestFlight and App
Store builds.

### Turning it on

One build setting controls it: `HUCK_ICLOUD_SYNC` in `Config/App.xcconfig`.
When it's `YES`, the build includes:

- the entitlement `com.apple.developer.ubiquity-kvstore-identifier` =
  `$(TeamIdentifierPrefix)$(CFBundleIdentifier)` (`Config/Huck-iCloud.entitlements`);
- the `ICLOUD_SYNC` compilation condition, read by
  `BuildConfiguration.isCloudSyncEnabled`.

When it's off, every `CollectionsCloudSync` method does nothing and collections
stay on the device.

> **Never change the bundle ID or team.** The store identifier is derived from
> them. A new identifier means a new, empty store, and every user's collections
> would stop syncing.

### Key layout

| Key | Value | Meaning |
|---|---|---|
| `collection.<UUID>` | JSON-encoded `StoryCollection` (`Data`) | A live collection |
| `deleted.<UUID>` | Seconds since 1970 (`Double`) | A tombstone: when that collection was deleted |

**One key per collection.** The store resolves conflicts per key, and the last
write wins. Keeping each collection under its own key means two devices editing
*different* collections never overwrite each other. Limits: the store allows
1 MB total, 1 MB per key, and 1,024 keys. Five collections plus tombstones stay
far below all of them.

### Why tombstones

The obvious design is "a collection that disappeared from iCloud was deleted on
another device". It isn't safe. Something can be missing from the store
without having been deleted:

- **A freshly restored or migrated device.** The local file comes back from the
  backup at once, but the key-value store starts empty and downloads whenever
  iCloud gets to it. There is no API that says "the first download has
  finished."
- **A collection written by a newer Huck** that this version can't decode.

So **only a tombstone deletes a collection**. Missing from iCloud means "upload
it". Deleting writes a `deleted.<UUID>` key and removes the `collection.<UUID>`
key (`CollectionsCloudSync.remove`). Saving a collection clears any tombstone
for it, because the edit came after the deletion.

## The merge

`CollectionsMerge(local:cloud:now:)` is a pure value. It reads no store and
writes nothing, so `HuckTests/Features/CollectionsMergeTests.swift` can test
every rule directly. `CollectionsStore.reconcileWithCloud()` takes a
`CollectionsCloudSync.snapshot()`, runs the merge, then:

1. uploads `merge.uploads`;
2. clears `merge.expiredTombstones`;
3. publishes and saves `merge.collections`, but only if something changed, so
   views and feeds don't redraw on syncs that changed nothing.

The rules, checked in this order for each collection id:

| Situation | Outcome |
|---|---|
| Tombstone at least as new as the collection's `modifiedAt` | Deleted on another device. It's removed. |
| In iCloud but unreadable here (`unreadableIDs`) | The local copy is kept as it is and **not uploaded**, so an old version never overwrites a newer one it can't read. |
| In both, iCloud's `modifiedAt` ≥ local | iCloud's version wins. Ties go to iCloud, so devices settle on one version instead of re-uploading back and forth. |
| In both, local is newer | Local wins and is uploaded. |
| Only in iCloud | New from another device. It's added. |
| Only on this device | Uploaded. **Never treated as a deletion.** |
| Tombstone older than the collection's last edit | The edit wins. The collection is kept or uploaded, and the upload clears the tombstone. |

The result is sorted by `createdAt`. Creation order is the display order, so no
separate ordering record needs syncing.

### Tombstone lifetime

Tombstones expire after `CollectionsMerge.tombstoneLifetime` (180 days). A
device that stays offline longer than that and still holds the deleted
collection will upload it again. That's deliberate: if a rule must fail, it
should bring a collection back, never delete one.

### When the merge runs

- **At launch**, in `CollectionsStore.init`, and **on returning to the
  foreground**, from `ContentView`'s `scenePhase` handler. Both go through
  `syncWithCloud()`, which calls `synchronize()` (asking the store to exchange
  changes with iCloud soon) and then merges. The foreground merge catches any
  change notification missed while the app was suspended. When nothing has
  changed it publishes nothing, so no view redraws. Only the home screen's
  "Your Collections" section, a collection's screen, and the Add-to-Collection
  sheet observe the store; story rows don't.
- **On every `didChangeExternallyNotification`**, via
  `CollectionsCloudSync.changes()`. That covers edits from other devices, the
  first download after install, and switching iCloud accounts. All are handled
  the same way: merge again. Quota violations are logged and otherwise ignored.

Local edits don't run a merge. They write the one changed collection to iCloud
directly (`didModify` / `createCollection` / `deleteCollection`).

## Scenarios

| Scenario | What happens |
|---|---|
| **App update** | The local file is untouched, and the merge at launch reconciles any changes made while the app wasn't running. |
| **Uninstall → reinstall** | The local file is gone, so the store starts empty. iCloud's first download arrives as a change notification, and every collection is added back. They may appear a few seconds after launch. |
| **New phone (backup restore or Quick Start)** | The local file comes back from the backup. The iCloud store is still empty, so local collections are kept and uploaded (writing what's already in iCloud again does no harm). Later, iCloud's copy merges in by `modifiedAt`. |
| **Two devices** | Edits to different collections never collide. Edits to the same collection: the newest `modifiedAt` wins the whole collection. |
| **Deleted on one device** | The tombstone reaches the other device and removes it there. |
| **Deleted on A, edited later on B while offline** | B's edit is newer than the tombstone, so the collection survives on both. |
| **Older Huck sees a newer Huck's collection** | It can't decode it, so it keeps its own copy, doesn't upload, and doesn't delete anything. |
| **Signed out of iCloud** | Writes go only to the store's copy on the device, and collections keep working locally. |
| **Switching iCloud accounts** | The store now holds the new account's data. The merge adds the device's collections into it, as on a first sign-in. |
| **Sync turned off in the build** | Local storage only. |

## Known limitations

These can't lose data, but they may surprise a user:

- **Same collection edited on two devices while offline.** Whole-collection
  last-writer-wins keeps only one device's changes. Merging the story lists
  instead would bring back stories the user had removed.
- **Deleted while signed out of iCloud.** The tombstone lives only on the
  device and is dropped when iCloud's data replaces it at sign-in, so the
  collection comes back from iCloud.
- **Account switch** copies the device's collections into the new account.
- **The five-collection limit** is enforced only when creating a collection. A
  merge of two devices that each created collections offline can go over it.
  Nothing is dropped, and "New Collection" stays hidden until the user is back
  under the limit.
- **Clock skew.** `modifiedAt` and tombstone times come from each device's own
  clock.

## Debugging

- Logs: subsystem Huck, categories **CloudSync** (merges, deletions applied
  from other devices, unreadable entries, account changes, quota) and
  **Persistence** (local read/write failures, moved-aside files).
- To test sync between devices: sign both into the same iCloud account, edit
  on one, and bring the other to the foreground. Key-value store delivery is
  throttled and can take from seconds to a minute or so.
