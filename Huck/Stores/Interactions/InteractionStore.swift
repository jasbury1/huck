//
//  InteractionStore.swift
//  Huck
//
//  Created by James Asbury on 8/16/26.
//

import OSLog
import SwiftUI

/// A story's user-interaction state, read by views to drive their appearance
/// (e.g. an orange upvote arrow). Assembled on demand from `InteractionStore`.
struct StoryInteraction {
    var isUpvoted = false
    var isFavorited = false
    var isHidden = false
}

/// The single source of truth for per-story user interactions (upvoted, and later
/// favorited/hidden), keyed by story id.
///
/// This lives apart from `StoryModel` on purpose: the same story appears as
/// *different* `StoryModel` instances across the feed, the comments view, and
/// profiles, so interaction state can't live on the per-view model without
/// fragmenting. Injected app-wide via the environment; every view observes this
/// one instance, and it's where optimistic updates, network confirmation, and
/// (later) drift reconciliation all write.
@MainActor
@Observable
class InteractionStore {
    /// The persisted state, and the store's single observed property — reads in a
    /// view body track it, and any mutation invalidates those views.
    private(set) var interactions = PersistedInteractions()

    /// Who is signed in. Held rather than read globally so the store has one
    /// declared dependency instead of an ambient one.
    private let session: UserSession

    /// The user the *loaded* state belongs to; `nil` for the signed-out guest,
    /// whose state is only ever stories hidden. Distinct from
    /// `session.username`: the in-memory sets belong to whoever they were
    /// loaded for, and persisting against anyone else would corrupt their file.
    private var username: String?

    /// Optimistic, per-story adjustment to the displayed score (e.g. +1 while an
    /// upvote is in effect), keyed by id. This lives here — not on `StoryModel` —
    /// because the same story is shown by multiple `StoryModel` instances (feed vs.
    /// comments view); keeping the delta in one shared place is what keeps their
    /// scores in sync. Not persisted: on relaunch the refetched score is truth.
    private var scoreDeltas: [Int: Int] = [:]

    /// Progress through the current walk of the user's own `/favorites` and
    /// `/upvoted` lists — see `ListWalk` and `reconcile`.
    private var favoritesWalk = ListWalk()
    private var upvotedWalk = ListWalk()
    private var upvotedCommentsWalk = ListWalk()
    private var favoriteCommentsWalk = ListWalk()

    /// Where votes, favorites and the reader's lists are sent and read.
    private let api: any HackerNewsService

    init(session: UserSession, api: any HackerNewsService = HackerNewsAPI.live) {
        self.session = session
        self.api = api
        loadForCurrentUser()
    }

    /// (Re)loads persisted state for whoever is currently logged in. Call after a
    /// login/logout so the store reflects the active account.
    ///
    /// Stories hidden while signed out are carried into the account signing in,
    /// as recently viewed stories are, and the guest starts afresh.
    func loadForCurrentUser() {
        username = session.username
        interactions = InteractionPersistence.load(username: username)
        guard username != nil else { return }
        let guestHidden = InteractionPersistence.load(username: nil).hidden
        guard !guestHidden.isEmpty else { return }
        interactions.hidden.formUnion(guestHidden)
        persist()
        InteractionPersistence.save(PersistedInteractions(), username: nil)
    }

    /// The interaction state for a story id. Views read this to render state.
    func interaction(for id: Int) -> StoryInteraction {
        StoryInteraction(
            isUpvoted: interactions.upvoted.contains(id),
            isFavorited: interactions.favorited.contains(id),
            isHidden: interactions.hidden.contains(id)
        )
    }

    /// The optimistic score adjustment for a story id. Views add this to the
    /// story's fetched score so every view for the same story shows one value.
    func scoreDelta(for id: Int) -> Int {
        scoreDeltas[id] ?? 0
    }

    /// Toggles the upvote on a story: updates local state and the shared score
    /// delta optimistically, calls the API, and rolls both back — then rethrows,
    /// for the caller to report — if the request fails. No-op when logged out (callers should route to login first).
    ///
    /// Note it adjusts the shared `scoreDeltas` rather than `story.score`: because
    /// the same story is represented by multiple `StoryModel` instances, mutating a
    /// single instance's score would desync the others (see the score-drift bug).
    func toggleUpvote(_ story: StoryModel) async throws {
        guard session.isSignedIn else { return }

        let id = story.id
        let wasUpvoted = interactions.upvoted.contains(id)

        // Optimistic: flip local state and the shared score delta immediately.
        setUpvoted(!wasUpvoted, for: id)
        adjustScoreDelta(by: wasUpvoted ? -1 : 1, for: id)

        do {
            if wasUpvoted {
                try await api.unvoteStory(id: id)
            } else {
                try await api.upvoteStory(id: id)
            }
            persist()
        } catch {
            // Roll back to the pre-tap state.
            setUpvoted(wasUpvoted, for: id)
            adjustScoreDelta(by: wasUpvoted ? 1 : -1, for: id)
            Logger.interactions.error("\(wasUpvoted ? "Unvote" : "Upvote", privacy: .public) on story \(id, privacy: .public) failed, rolled back: \(error, privacy: .public)")
            throw error
        }
    }

    /// Replaces the upvoted set for the current user (used by drift reconciliation
    /// in a later phase) and persists.
    func replaceUpvoted(with ids: Set<Int>) {
        interactions.upvoted = ids
        persist()
    }

    /// A page of a user's liked (upvoted) stories for display (most-recent first).
    /// When the list belongs to the user whose state is loaded, `/upvoted` is
    /// authoritative for it, so each page is folded in by `reconcile` — keeping
    /// that invariant here, in the owner of upvote state, rather than at each call
    /// site. No score delta is applied: the fetched score already reflects these
    /// votes. In practice `username` is always the signed-in user, since Hacker
    /// News shows `/upvoted` to no one else.
    func likedStories(username: String, page: Int = 0) async throws -> (ids: [Int], hasMore: Bool) {
        let result = try await api.getLikedStories(username: username, page: page)
        if username == self.username {
            reconcile(&upvotedWalk, page: page, result: result, into: \.upvoted)
        }
        return result
    }

    // MARK: - Comment votes

    /// Whether the reader has upvoted a comment. Read by every comment row to
    /// colour its arrow.
    func isCommentUpvoted(_ id: Int) -> Bool {
        interactions.upvotedComments.contains(id)
    }

    /// Toggles the upvote on a comment: flips local state optimistically, calls
    /// the API, and rolls back and rethrows if the request fails. No-op when
    /// logged out (callers route to login first).
    ///
    /// No score delta, unlike a story: Hacker News doesn't publish a comment's
    /// score, so there's no number on screen for a vote to move.
    func toggleCommentUpvote(id: Int) async throws {
        guard session.isSignedIn else { return }

        let wasUpvoted = interactions.upvotedComments.contains(id)
        setCommentUpvoted(!wasUpvoted, for: id)

        do {
            if wasUpvoted {
                try await api.unvoteComment(id: id)
            } else {
                try await api.upvoteComment(id: id)
            }
            persist()
        } catch {
            setCommentUpvoted(wasUpvoted, for: id)
            Logger.interactions.error("\(wasUpvoted ? "Unvote" : "Upvote", privacy: .public) on comment \(id, privacy: .public) failed, rolled back: \(error, privacy: .public)")
            throw error
        }
    }

    /// A page of a user's upvoted comments for display, most-recent first.
    ///
    /// As with `likedStories`, `/upvoted` is authoritative for the list it
    /// covers, so each page is folded into the store — which is what fills in
    /// orange arrows for comments upvoted on the web or before this install.
    /// Hacker News shows the list to no one but its owner, so in practice
    /// `username` is always the signed-in user.
    func likedComments(username: String, page: Int = 0) async throws -> (comments: [UserComment], hasMore: Bool) {
        let result = try await api.getLikedComments(username: username, page: page)
        if username == self.username {
            reconcile(
                &upvotedCommentsWalk,
                page: page,
                result: (result.comments.map(\.id), result.hasMore),
                into: \.upvotedComments
            )
        }
        return result
    }

    // MARK: - Comment favorites

    /// Whether the reader has favorited a comment. Read by every comment row
    /// to fill its heart.
    func isCommentFavorited(_ id: Int) -> Bool {
        interactions.favoritedComments.contains(id)
    }

    /// Toggles the favorite on a comment: flips local state optimistically,
    /// calls the API, and rolls back and rethrows if the request fails. No-op
    /// when logged out (callers route to login first).
    func toggleCommentFavorite(id: Int) async throws {
        guard session.isSignedIn else { return }

        let wasFavorited = interactions.favoritedComments.contains(id)
        setCommentFavorited(!wasFavorited, for: id)

        do {
            if wasFavorited {
                try await api.unfavoriteComment(id: id)
            } else {
                try await api.favoriteComment(id: id)
            }
            persist()
        } catch {
            setCommentFavorited(wasFavorited, for: id)
            Logger.interactions.error("\(wasFavorited ? "Unfavorite" : "Favorite", privacy: .public) on comment \(id, privacy: .public) failed, rolled back: \(error, privacy: .public)")
            throw error
        }
    }

    /// A page of a user's favorited comments for display, most-recent first.
    ///
    /// As with `favoriteStories`, the reader's own list is authoritative for
    /// their favorite state, so each page is folded into the store; another
    /// user's list says nothing about what the reader has favorited.
    func favoriteComments(username: String, page: Int = 0) async throws -> (comments: [UserComment], hasMore: Bool) {
        let result = try await api.getFavoriteComments(username: username, page: page)
        if username == self.username {
            reconcile(
                &favoriteCommentsWalk,
                page: page,
                result: (result.comments.map(\.id), result.hasMore),
                into: \.favoritedComments
            )
        }
        return result
    }

    // MARK: - Hidden stories

    /// Stories the reader has hidden from their feeds.
    var hiddenIDs: Set<Int> {
        interactions.hidden
    }

    /// Hides a story from the reader's feeds, or brings it back. Kept on this
    /// device, per account like the rest of the store — and, signed out, in the
    /// guest's state, which signing in carries over. Hacker News has its own
    /// hide, which this doesn't send to, so no account is needed.
    func setHidden(_ isHidden: Bool, for id: Int) {
        if isHidden {
            interactions.hidden.insert(id)
        } else {
            interactions.hidden.remove(id)
        }
        persist()
    }

    /// Brings every hidden story back into the reader's feeds.
    func unhideAll() {
        interactions.hidden.removeAll()
        persist()
    }

    /// Toggles the favorite on a story: flips local state optimistically, calls the
    /// API, and rolls back and rethrows if it fails. No-op when logged out
    /// (callers route to login first). Unlike voting, favoriting doesn't affect the score.
    func toggleFavorite(_ story: StoryModel) async throws {
        guard session.isSignedIn else { return }

        let id = story.id
        let wasFavorited = interactions.favorited.contains(id)

        setFavorited(!wasFavorited, for: id)

        do {
            if wasFavorited {
                try await api.unfavoriteStory(id: id)
            } else {
                try await api.favoriteStory(id: id)
            }
            persist()
        } catch {
            setFavorited(wasFavorited, for: id)
            Logger.interactions.error("\(wasFavorited ? "Unfavorite" : "Favorite", privacy: .public) on story \(id, privacy: .public) failed, rolled back: \(error, privacy: .public)")
            throw error
        }
    }

    /// A page of a user's favorited stories for display. When the list belongs to
    /// the *current* user it is authoritative for their favorite state, so each
    /// page is folded into the store by `reconcile` — filling in hearts for
    /// stories favorited on the web or before this install, and, once a walk
    /// reaches the end of the list, clearing ones unfavorited elsewhere. Another
    /// user's favorites are returned untouched: they say nothing about what *we*
    /// have favorited.
    func favoriteStories(username: String, page: Int = 0) async throws -> (ids: [Int], hasMore: Bool) {
        let result = try await api.getFavoriteStories(username: username, page: page)
        if username == self.username {
            reconcile(&favoritesWalk, page: page, result: result, into: \.favorited)
        }
        return result
    }

    // MARK: - Reconciliation

    /// Progress through one walk of a server-side list (`/favorites`, `/upvoted`)
    /// as its pages are read in order. Traversal-scoped and never persisted.
    private struct ListWalk {
        /// Every id seen so far in this walk.
        var seen: Set<Int> = []
        /// The page number that must come next for `seen` to stay meaningful.
        var expectedPage = 0
    }

    /// Folds one page of a server list into the matching local set.
    ///
    /// Each page proves the ids on it *are* in the list, so they're always added.
    /// Removal needs more: only once a walk has read the list from page 0 through
    /// to its end (`hasMore == false`) is `seen` the complete server-side truth,
    /// and only then can ids missing from it be dropped — which is what clears a
    /// story unfavorited on the web but still showing a filled heart here.
    ///
    /// Two guards keep that from ever removing wrongly. Pages must arrive in
    /// sequence, so a gap (two feeds paging the same list concurrently) demotes
    /// the walk to add-only. And a failed fetch throws upstream rather than
    /// arriving as an empty final page, so a network blip mid-walk can't be
    /// mistaken for the end of the list.
    private func reconcile(
        _ walk: inout ListWalk,
        page: Int,
        result: (ids: [Int], hasMore: Bool),
        into keyPath: WritableKeyPath<PersistedInteractions, Set<Int>>
    ) {
        if page == 0 { walk = ListWalk() }
        let inSequence = page == walk.expectedPage
        walk.seen.formUnion(result.ids)
        walk.expectedPage = page + 1

        if inSequence, !result.hasMore {
            // The one place local state is removed on the server's word, so
            // it's logged: a wrong removal here would look like lost votes.
            let onServer = walk.seen.count
            let removed = interactions[keyPath: keyPath].subtracting(walk.seen).count
            Logger.interactions.info("Walk of \(String(describing: keyPath), privacy: .public) complete at page \(page, privacy: .public): \(onServer, privacy: .public) on HN, \(removed, privacy: .public) removed locally")
            interactions[keyPath: keyPath] = walk.seen
        } else {
            interactions[keyPath: keyPath].formUnion(result.ids)
        }
        persist()
    }

    // MARK: - Helpers

    private func setUpvoted(_ value: Bool, for id: Int) {
        if value {
            interactions.upvoted.insert(id)
        } else {
            interactions.upvoted.remove(id)
        }
    }

    private func setCommentUpvoted(_ value: Bool, for id: Int) {
        if value {
            interactions.upvotedComments.insert(id)
        } else {
            interactions.upvotedComments.remove(id)
        }
    }

    private func setCommentFavorited(_ value: Bool, for id: Int) {
        if value {
            interactions.favoritedComments.insert(id)
        } else {
            interactions.favoritedComments.remove(id)
        }
    }

    private func setFavorited(_ value: Bool, for id: Int) {
        if value {
            interactions.favorited.insert(id)
        } else {
            interactions.favorited.remove(id)
        }
    }

    private func adjustScoreDelta(by amount: Int, for id: Int) {
        let updated = (scoreDeltas[id] ?? 0) + amount
        // Drop zero entries so the dictionary doesn't grow unbounded.
        if updated == 0 {
            scoreDeltas[id] = nil
        } else {
            scoreDeltas[id] = updated
        }
    }

    private func persist() {
        InteractionPersistence.save(interactions, username: username)
    }
}
