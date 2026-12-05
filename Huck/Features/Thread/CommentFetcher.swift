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

    /// What's needed to recover the Hacker News id of a comment posted from this
    /// thread, keyed by that comment's `id`, for as long as it's still unknown.
    ///
    /// Held here rather than on `Comment` so the model stays a model: this is
    /// bookkeeping for one narrow case, not a property of a comment.
    private var unresolvedPosts: [Int: (author: String, parentID: Int)] = [:]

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
                    comments = snapshot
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
        // Comments posted from here, still awaiting an id lookup, are replaced
        // by the server's copies, which carry their real ids.
        let ids = Set(latest.map(\.id))
        unresolvedPosts = unresolvedPosts.filter { ids.contains($0.key) }
        withAnimation(.easeInOut) {
            comments = latest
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

    /// Places a comment the reader has just posted into the thread, where the
    /// server will eventually put it.
    ///
    /// This is deliberately done instead of re-fetching. A refetch reads the
    /// thread back as *growing* snapshots — the realtime walk starts from a
    /// handful of comments and builds up — and assigning those over a list
    /// that's already full empties the screen and refills it in front of the
    /// reader. Posting already invalidated the caches, so the server's copy,
    /// carrying a real id, arrives on the next load of the story.
    /// The comment arrives with no Hacker News id, and no lookup is made to find
    /// one — that waits until something actually needs it. See
    /// `resolveItemID(for:)`.
    ///
    /// Returns the comment as placed, so the caller can bring it into view.
    @discardableResult
    func insertPostedComment(text: String, author: String, replyingTo parent: Comment?) -> Comment {
        let comment = Comment(
            posted: text,
            author: author,
            nestingLevel: (parent?.nestingLevel ?? -1) + 1
        )
        // Note what a later lookup would need. The parent's own id is read now,
        // while it's certainly known: a pending comment can only have been
        // replied to through `resolveItemID`, which resolves it first, so a
        // chain of self-replies never leaves a gap here.
        unresolvedPosts[comment.id] = (author: author, parentID: parent?.itemID ?? id)
        withAnimation(.easeIn(duration: 0.2)) {
            guard let parent,
                  let parentIndex = comments.firstIndex(where: { $0.id == parent.id }) else {
                // A new top-level comment goes at the foot of the thread.
                comments.append(comment)
                return
            }
            // Replying to a comment that's collapsed would file the reply out of
            // sight, so open it back up.
            collapsedIds.remove(parent.id)
            // A reply joins the end of the parent's existing replies. In this
            // flat pre-order list that's just past the run of deeper-nested
            // comments following the parent — the same shape `visibleComments`
            // relies on below.
            var insertionIndex = parentIndex + 1
            while insertionIndex < comments.count,
                  comments[insertionIndex].nestingLevel > parent.nestingLevel {
                insertionIndex += 1
            }
            comments.insert(comment, at: insertionIndex)
        }
        return comment
    }

    /// The comment's Hacker News id, looking it up first if it isn't known yet.
    /// `nil` only if the lookup couldn't confirm one.
    ///
    /// Resolution is deliberately lazy. Hacker News' comment form never reports
    /// the id it assigns, and recovering one costs a couple of reads against a
    /// mirror that trails the site — but the id is needed for exactly one thing:
    /// replying to a comment the reader posted in this same sitting. That's rare,
    /// so paying for it after every post was almost always waste. Waiting until
    /// it's asked for also makes it far more likely to succeed: by the time
    /// someone has read their comment and decided to answer it, the lag that made
    /// an immediate lookup fail has long since passed.
    ///
    /// Assigning `itemID` (rather than `id`) keeps the row's identity stable, so
    /// SwiftUI updates the comment in place instead of tearing it down.
    func resolveItemID(for comment: Comment, using api: any HackerNewsService) async -> Int? {
        if let itemID = comment.itemID { return itemID }
        guard let post = unresolvedPosts[comment.id] else { return nil }

        let resolved = await api.findPostedCommentId(
            username: post.author,
            parentID: post.parentID
        )
        guard let resolved else { return nil }
        comment.itemID = resolved
        unresolvedPosts[comment.id] = nil
        return resolved
    }

    /// Takes a comment the reader has deleted out of the thread, along with any
    /// replies beneath it — the run of deeper-nested comments that follows it.
    /// Like `insertPostedComment`, this edits the list in place rather than
    /// re-reading the thread, which would empty and refill the screen.
    func removeDeletedComment(_ comment: Comment) {
        guard let index = comments.firstIndex(where: { $0.id == comment.id }) else { return }
        var end = index + 1
        while end < comments.count, comments[end].nestingLevel > comment.nestingLevel {
            end += 1
        }
        withAnimation(.easeInOut) {
            for removed in comments[index..<end] {
                collapsedIds.remove(removed.id)
                unresolvedPosts[removed.id] = nil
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
