//
//  CommentFetcher.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import SwiftUI

@MainActor
@Observable
class CommentFetcher {
    let id: Int
    var comments: [Comment] = []

    /// True while the thread is still loading. Drives the loading indicator: a centred
    /// spinner before any comments arrive, then a footer spinner while the rest of a
    /// streamed Firebase thread fills in.
    private(set) var isLoading = false

    /// Whether the first load has finished. Until it has, an empty `comments`
    /// means nothing yet, not that there are none — the view may appear before
    /// `fetchComments()` has even started.
    private(set) var hasLoaded = false

    /// Why the thread couldn't be loaded, if the last load failed.
    private(set) var loadError: (any Error)?

    /// Whether the thread is known to have no comments, as opposed to not
    /// having loaded them yet, or failing to.
    var isEmpty: Bool { hasLoaded && !isLoading && comments.isEmpty && loadError == nil }

    /// Ids of comments whose reply subtrees are collapsed (hidden).
    var collapsedIds: Set<Int> = []

    /// Users the reader has blocked. Their comments are left out of
    /// `visibleComments` along with the replies beneath them, which would read
    /// as answers to nothing on their own. Set by the view from
    /// `BlockedUsersStore`.
    var blockedAuthors: Set<String> = []

    /// Commenters Hacker News marks as new accounts. Empty until
    /// `fetchNewUsers()` has run, so names simply start out plain.
    private(set) var newUsers: Set<String> = []

    /// The comments the reader has posted to this thread, from
    /// `PostedCommentStore`, oldest first. Set by the view.
    ///
    /// Each is kept in `comments` until a load brings the server's copy — so a
    /// comment just posted stays put however often the thread is reloaded
    /// while the mirrors catch up. See `merged(_:)`.
    var postedComments: [PostedComment] = [] {
        didSet {
            guard postedComments != oldValue else { return }
            withAnimation(.easeIn(duration: 0.2)) {
                comments = merged(comments)
            }
        }
    }

    /// The rows standing in for `postedComments` in the thread, by posted id.
    /// Kept across merges so each keeps its identity, and its place on screen.
    private var postedRows: [Int: Comment] = [:]

    init(id: Int) {
        self.id = id
    }

    /// Loads the thread, updating `comments` as it arrives. Algolia threads land in one
    /// snapshot; a Firebase-walked thread streams in progressively. Each snapshot only
    /// appends to the last, so the list grows downward without reflowing — the animated
    /// assignment simply fades the new rows in.
    ///
    /// A failure is kept in `loadError`; calling this again retries.
    func fetchComments(using api: any HackerNewsService) async {
        isLoading = true
        loadError = nil
        var failure: (any Error)?
        do {
            for try await snapshot in api.streamComments(for: id) {
                withAnimation(.easeIn(duration: 0.2)) {
                    comments = merged(snapshot)
                }
            }
        } catch {
            failure = error
        }
        // A cancelled load ends early, so what it found says nothing about
        // whether the thread has comments. SwiftUI cancels and restarts the
        // view's task as it disappears and reappears, and the cancelled load
        // can finish after its replacement has started — marking the thread
        // loaded then would show "No comments yet." over the load still running.
        guard !Task.isCancelled, failure?.isCancellation != true else { return }
        loadError = failure
        isLoading = false
        hasLoaded = true
    }

    /// Re-reads the thread for pull-to-refresh. Call after
    /// `HackerNewsAPI.invalidateThread(for:)`, or the cache just serves it back.
    ///
    /// Unlike `fetchComments()`, the snapshots aren't shown as they arrive: a
    /// streamed thread restarts from a handful of comments, so assigning those
    /// over a full list would empty the screen and refill it in front of the
    /// reader. Instead the thread is swapped in once, complete.
    ///
    /// A failure leaves the thread as it was and is thrown for the caller to
    /// report — unless there was no thread on screen, when it's simply a
    /// failed load, kept in `loadError`.
    func refreshComments(using api: any HackerNewsService) async throws {
        // The first load is still streaming in; let it finish rather than race it.
        guard !isLoading else { return }
        // Nothing on screen to protect: just load it, streaming as usual.
        guard !comments.isEmpty else {
            await fetchComments(using: api)
            return
        }
        var latest: [Comment] = []
        for try await snapshot in api.streamComments(for: id) {
            latest = snapshot
        }
        // An empty thread over a full one is the mirrors lagging behind
        // comments posted from here, not every comment vanishing at once.
        guard !latest.isEmpty, !Task.isCancelled else { return }
        withAnimation(.easeInOut) {
            comments = merged(latest)
        }
    }

    /// Loads which commenters are new accounts. Separate from `fetchComments()`
    /// so it never holds up the thread — and so it isn't made at all when the
    /// reader has turned the highlight off.
    func fetchNewUsers(using api: any HackerNewsService) async {
        newUsers = await api.newUsers(inThread: id)
    }

    func isNewUser(_ author: String) -> Bool {
        newUsers.contains(author)
    }

    /// Opens up a collapsed comment, as when the reader replies to it — a reply
    /// filed beneath a fold would be posted out of sight.
    func expand(_ comment: Comment) {
        collapsedIds.remove(comment.id)
    }

    /// `thread` with each of `postedComments` it doesn't have yet placed where
    /// the server will put it: a top-level comment at the foot of the thread,
    /// a reply at the end of its parent's replies.
    ///
    /// A posted comment is left out once the thread has the server's copy —
    /// matched by Hacker News id, or, while that's still being looked up, as
    /// a comment by the same author under the same parent, written no earlier
    /// than it. It's also left out while its parent isn't in the thread, as
    /// when a streamed thread hasn't reached it yet; a later snapshot places it.
    ///
    /// Merging a fresh load rather than adding posted comments once is what
    /// keeps them through reloads: a thread re-read soon after posting comes
    /// from a mirror that doesn't have the comment yet.
    private func merged(_ thread: [Comment]) -> [Comment] {
        // Stand-ins are placed afresh each time, so start from the server's
        // comments alone.
        var merged = thread.filter { postedRows[$0.id] == nil }
        let served = merged
        let live = Set(postedComments.map(\.id))
        postedRows = postedRows.filter { live.contains($0.key) }

        for posted in postedComments {
            if isServed(posted, in: served) {
                postedRows[posted.id] = nil
                continue
            }
            let parentIndex = merged.firstIndex { $0.itemID == posted.parentID }
            // A reply whose parent hasn't loaded has nowhere to go yet.
            guard posted.parentID == id || parentIndex != nil else { continue }
            let nestingLevel = parentIndex.map { merged[$0].nestingLevel + 1 } ?? 0
            let row = postedRows[posted.id] ?? Comment(posted: posted, nestingLevel: nestingLevel)
            row.itemID = posted.itemID
            row.nestingLevel = nestingLevel
            postedRows[posted.id] = row
            merged.insert(row, at: parentIndex.map { endOfReplies(to: $0, in: merged) } ?? merged.endIndex)
        }
        return merged
    }

    /// Whether `thread`, as loaded from the server, already has `posted`.
    private func isServed(_ posted: PostedComment, in thread: [Comment]) -> Bool {
        if let itemID = posted.itemID {
            return thread.contains { $0.itemID == itemID }
        }
        // A minute's grace for any difference between our clock and HN's.
        let earliest = posted.timestamp.addingTimeInterval(-60)
        return thread.indices.contains { index in
            thread[index].author == posted.author
                && thread[index].timestamp >= earliest
                && parentID(ofCommentAt: index, in: thread) == posted.parentID
        }
    }

    /// The item a comment answers: the nearest comment above it one level
    /// shallower, or the story for a top-level comment. In this flat
    /// pre-order list that's all a parent is.
    private func parentID(ofCommentAt index: Int, in thread: [Comment]) -> Int? {
        let level = thread[index].nestingLevel
        guard level > 0 else { return id }
        return thread[..<index].last { $0.nestingLevel == level - 1 }?.itemID
    }

    /// Where a new reply to the comment at `parentIndex` goes: the end of its
    /// existing replies, which in this flat pre-order list is just past the run
    /// of deeper-nested comments following it — the same shape
    /// `visibleComments` relies on below.
    private func endOfReplies(to parentIndex: Int, in thread: [Comment]) -> Int {
        var index = parentIndex + 1
        while index < thread.count, thread[index].nestingLevel > thread[parentIndex].nestingLevel {
            index += 1
        }
        return index
    }

    /// Takes a comment the reader has deleted out of the thread, along with any
    /// replies beneath it — the run of deeper-nested comments that follows it.
    /// This edits the list in place rather than re-reading the thread, which
    /// would empty and refill the screen. The caller lets go of a posted
    /// comment in `PostedCommentStore` too, or the next merge restores it.
    func removeDeletedComment(_ comment: Comment) {
        guard let index = comments.firstIndex(where: { $0.id == comment.id }) else { return }
        let end = endOfReplies(to: index, in: comments)
        withAnimation(.easeInOut) {
            for removed in comments[index..<end] {
                collapsedIds.remove(removed.id)
            }
            comments.removeSubrange(index..<end)
        }
    }

    /// The comments currently on screen: the flat, pre-order list with the reply
    /// subtree of every collapsed comment removed, and every blocked author's
    /// comment removed along with its subtree. Because the list is depth-first
    /// and each comment carries its `nestingLevel`, a comment's descendants are
    /// exactly the following run of deeper-nested comments — so one linear pass
    /// is enough to drop them.
    var visibleComments: [Comment] {
        var result: [Comment] = []
        // While set, skip every comment nested deeper than this level.
        var hiddenBelowLevel: Int?
        for comment in comments {
            if let threshold = hiddenBelowLevel {
                if comment.nestingLevel > threshold { continue }
                // Back at the hidden comment's level or shallower: stop hiding.
                hiddenBelowLevel = nil
            }
            if blockedAuthors.contains(comment.author) {
                hiddenBelowLevel = comment.nestingLevel
                continue
            }
            result.append(comment)
            if collapsedIds.contains(comment.id) {
                hiddenBelowLevel = comment.nestingLevel
            }
        }
        return result
    }

    func isCollapsed(_ comment: Comment) -> Bool {
        collapsedIds.contains(comment.id)
    }

    /// Folds away the whole reply chain this comment sits in, collapsing it at
    /// the top-level comment it descends from.
    ///
    /// In the flat pre-order list that root is simply the nearest comment at
    /// nesting level 0 at or before this one — the same structure
    /// `visibleComments` walks. A top-level comment is its own root, so this
    /// behaves like `toggleCollapsed` for one.
    ///
    /// Returns the comment it folded at, which is the one worth scrolling to:
    /// the root can be far above the reply the reader acted on, and everything
    /// between just disappeared.
    @discardableResult
    func collapseThread(containing comment: Comment) -> Comment? {
        guard let index = comments.firstIndex(where: { $0.id == comment.id }) else { return nil }
        let root = comments[...index].last { $0.nestingLevel == 0 } ?? comment
        collapsedIds.insert(root.id)
        return root
    }

    func toggleCollapsed(_ comment: Comment) {
        if collapsedIds.contains(comment.id) {
            collapsedIds.remove(comment.id)
        } else {
            collapsedIds.insert(comment.id)
        }
    }
}
