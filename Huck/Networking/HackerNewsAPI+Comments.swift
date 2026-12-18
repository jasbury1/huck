//
//  HackerNewsAPI+Comments.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import Foundation
import OSLog

/// Comment threads: where a thread is read from, streaming it in, and finding
/// the thread an item belongs to.
extension HackerNewsAPI {
    // MARK: - Comments

    /// How many more comments Firebase must report than Algolia returned before we
    /// treat Algolia's index as stale. A small tolerance absorbs the harmless skew
    /// from deleted/dead comments, which the two sources count differently.
    private static let commentStalenessTolerance = 2

    /// Which source to build a story's comment thread from, plus the counts behind the
    /// choice. Kept as a pure decision, separate from the fetching it drives, so the
    /// policy lives in one readable, testable place.
    private enum CommentFetchPlan {
        /// Algolia's indexed tree is complete enough to serve directly.
        case algolia(count: Int, descendants: Int?)
        /// Algolia has nothing for this story yet (unindexed, or indexed with no
        /// comments).
        case firebaseAlgoliaEmpty
        /// Algolia is missing enough comments that we walk the realtime tree instead.
        case firebaseStale(algoliaCount: Int, descendants: Int)
    }

    /// Decides how to source comments by comparing what Algolia returned against
    /// Firebase's whole-thread `descendants` total. `descendants` counts every nesting
    /// level, so it catches comments missing deep in the tree, not just new top-level
    /// replies. With no Firebase count to compare against, we trust Algolia.
    private static func planCommentFetch(algoliaCount: Int, descendants: Int?) -> CommentFetchPlan {
        if algoliaCount == 0 {
            return .firebaseAlgoliaEmpty
        }
        if let descendants, descendants - algoliaCount > commentStalenessTolerance {
            return .firebaseStale(algoliaCount: algoliaCount, descendants: descendants)
        }
        return .algolia(count: algoliaCount, descendants: descendants)
    }

    /// A stream of progressively-growing snapshots of a story's comment thread.
    ///
    /// Algolia returns the whole tree in one request and is the fast path, but its
    /// crawler lags HN by up to ~a minute, so a live story can come back missing its
    /// newest comments. We fetch the Algolia tree and the realtime Firebase story
    /// metadata together and compare against the story's `descendants` (its
    /// whole-thread comment total). When Algolia looks complete we emit it once and
    /// finish. When it's empty or stale we hand off to `FirebaseThreadWalker`, which
    /// streams the realtime tree in reading order — top comments first, the list only
    /// ever growing downward so it never reflows.
    ///
    /// Each yielded value is a complete, correctly pre-ordered list. Successive values
    /// only ever *append* to the previous one, so consumers can simply assign it.
    ///
    /// Completed threads are cached briefly (see `CommentCache`), so re-opening a post
    /// serves the thread in one snapshot instead of hitting the APIs again.
    /// Drops the cached thread and story for `id`, so the next reads fetch them
    /// fresh. Both go together: the cached story's `descendants` is what
    /// `Self.planCommentFetch` checks Algolia's tree against, so a stale story left
    /// in place would have a fresh fetch confidently serve a stale tree.
    ///
    /// For when the thread is known to have changed — the reader commented, or
    /// deleted a comment — or the reader has asked for it, by pulling to refresh.
    func invalidateThread(for id: Int) async {
        await commentCache.invalidate(id)
        await storyCache.invalidate([id])
    }

    ///
    /// The stream finishes by throwing when the thread couldn't be read at all —
    /// as distinct from a thread that has no comments, which finishes normally
    /// after an empty snapshot.
    func streamComments(for id: Int) -> AsyncThrowingStream<[Comment], any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                if let cached = await commentCache.thread(for: id) {
                    Logger.commentFetch.info("Comments[\(id, privacy: .public)]: served \(cached.count, privacy: .public) comments from cache")
                    continuation.yield(cached)
                    continuation.finish()
                    return
                }
                do {
                    let thread = try await produceComments(for: id) { continuation.yield($0) }
                    // Cache only a real, complete result: skip empties, so they're
                    // re-checked, and cancelled walks, whose thread is only partial.
                    if !thread.isEmpty, !Task.isCancelled {
                        await commentCache.store(thread, for: id)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Runs the source decision and drives the emissions behind `streamComments`,
    /// returning the final, complete thread.
    ///
    /// Either source failing alone is survivable — the other serves the
    /// thread — so this throws only when both do.
    private func produceComments(for id: Int, emit: ([Comment]) -> Void) async throws -> [Comment] {
        // The story is usually already warm in the cache from the feed, so reading it
        // for its `descendants` count costs nothing; run it alongside the Algolia fetch.
        async let storyRequest = storyCache.story(id: id)
        async let algoliaRequest = algolia.getItemById(id: id)
        var story: FirebaseStoryData?
        var storyError: (any Error)?
        do { story = try await storyRequest } catch { storyError = error }
        var algoliaItem: AlgoliaItemData?
        var algoliaError: (any Error)?
        do { algoliaItem = try await algoliaRequest } catch { algoliaError = error }
        try Task.checkCancellation()
        if algoliaItem == nil, let storyError {
            Logger.commentFetch.error("Comments[\(id, privacy: .public)]: neither Algolia nor Firebase could be read")
            throw storyError
        }

        let algoliaThread = Self.thread(from: algoliaItem)

        switch Self.planCommentFetch(algoliaCount: algoliaThread.count, descendants: story?.descendants) {
        case let .algolia(count, descendants):
            let reported = descendants.map(String.init) ?? "unknown"
            Logger.commentFetch.info("Comments[\(id, privacy: .public)]: serving \(count, privacy: .public) comments from Algolia (Firebase descendants: \(reported, privacy: .public)); index fresh")
            emit(algoliaThread)
            return algoliaThread
        case .firebaseAlgoliaEmpty:
            Logger.commentFetch.info("Comments[\(id, privacy: .public)]: Algolia has no comments yet; streaming realtime Firebase tree")
        case let .firebaseStale(algoliaCount, descendants):
            Logger.commentFetch.info("Comments[\(id, privacy: .public)]: Algolia stale (\(algoliaCount, privacy: .public) of \(descendants, privacy: .public) comments); streaming realtime Firebase tree")
        }

        // The Firebase walk needs the story's top-level `kids` to seed the frontier.
        guard let story, let rootKids = story.kids, !rootKids.isEmpty else {
            Logger.commentFetch.warning("Comments[\(id, privacy: .public)]: Firebase story unavailable; serving \(algoliaThread.count, privacy: .public) Algolia comments instead")
            emit(algoliaThread)
            return algoliaThread
        }

        let finalThread = await FirebaseThreadWalker(rootKids: rootKids, firebase: firebase).walk(emit: emit)
        try Task.checkCancellation()

        // The story says it has comments, but neither source could produce
        // one: the walk's requests failed, most likely for the same reason
        // Algolia's did. That's a failed load, not an empty thread.
        if finalThread.isEmpty, algoliaThread.isEmpty, (story.descendants ?? 0) > 0 {
            Logger.commentFetch.error("Comments[\(id, privacy: .public)]: Firebase walk read nothing for a thread of \(story.descendants ?? 0, privacy: .public)")
            throw algoliaError ?? APIError.unreachable
        }

        // Safety net: if the realtime walk produced less than the Algolia tree we
        // already had (e.g. a mid-walk network failure), fall back to Algolia so the
        // reader isn't left with less than we could show.
        if finalThread.count < algoliaThread.count {
            Logger.commentFetch.warning("Comments[\(id, privacy: .public)]: Firebase walk yielded \(finalThread.count, privacy: .public) < Algolia's \(algoliaThread.count, privacy: .public); serving Algolia instead")
            emit(algoliaThread)
            return algoliaThread
        }
        Logger.commentFetch.info("Comments[\(id, privacy: .public)]: Firebase walk complete — \(finalThread.count, privacy: .public) comments")
        return finalThread
    }

    /// Where an item is read: the thread it belongs to, and the comment within
    /// it if it's a comment. Throws `APIError.notFound` if the item doesn't
    /// exist, and the request's failure if it couldn't be fetched.
    ///
    /// For when all that's known is an id, as with a link to Hacker News. The
    /// Firebase lookup comes first because it's the lightest read and settles a
    /// story at once. A comment's story then comes from Algolia, which records
    /// it however deep the comment sits; only if Algolia hasn't indexed it yet
    /// do we climb its parents one Firebase request at a time.
    func threadLocation(ofItem id: Int) async throws -> ThreadLocation {
        let item = try await firebase.getItemHeaderAsync(id: id)
        // An option is read as part of its poll.
        if item.type == "pollopt", let poll = item.poll {
            return ThreadLocation(storyID: poll, commentID: nil)
        }
        guard item.type == "comment" else {
            return ThreadLocation(storyID: id, commentID: nil)
        }
        if let storyID = try? await algolia.getItemById(id: id).storyId {
            return ThreadLocation(storyID: storyID, commentID: id)
        }
        var parent = item.parent
        while let ancestorID = parent {
            try Task.checkCancellation()
            let ancestor = try await firebase.getItemHeaderAsync(id: ancestorID)
            if ancestor.type != "comment" {
                return ThreadLocation(storyID: ancestorID, commentID: id)
            }
            parent = ancestor.parent
        }
        // A comment that hangs from nothing: a thread that's gone.
        throw APIError.notFound
    }

    /// An Algolia item's comment tree, flattened into reading order. Empty
    /// without an item.
    private static func thread(from item: AlgoliaItemData?) -> [Comment] {
        var thread = [Comment]()
        for child in item?.children ?? [] {
            getChildComments(nestLevel: 0, itemData: child, comments: &thread)
        }
        return thread
    }

    private static func getChildComments(nestLevel: Int, itemData: AlgoliaItemData, comments: inout [Comment]) {
        let comment = Comment(item: itemData)
        comment.nestingLevel = nestLevel
        comments.append(comment)
        if let children = itemData.children {
            for child in children {
                Self.getChildComments(nestLevel: nestLevel + 1, itemData: child, comments: &comments)
            }
        }
    }

    /// The commenters on a story whose accounts Hacker News marks as new, so
    /// their names can be shown the way HN shows them. One read of the story's
    /// page covers the whole thread, and it's cached briefly — see
    /// `NewUserCache`. Empty if the page couldn't be read.
    ///
    /// Empty, with no request made, when logged out: HN marks new accounts
    /// only on pages served to a signed-in reader, so a logged-out read would
    /// cost a whole thread's page and find nothing.
    func newUsers(inThread id: Int) async -> Set<String> {
        guard Self.hasAuthCookie else { return [] }
        return await newUserCache.usernames(inThread: id)
    }
}
