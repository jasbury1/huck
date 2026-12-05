//
//  HackerNewsAPI+Actions.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import Foundation
import OSLog

/// Everything that writes to Hacker News as the signed-in reader — votes,
/// favorites, flags, comments, posts, deletions — and the reads that go with
/// them: poll ballots, and the ids of what the reader just posted.
extension HackerNewsAPI {
    // MARK: - Voting

    /// Upvotes a story on behalf of the logged-in user.
    func upvoteStory(id: Int) async throws {
        try await vote(itemId: id, how: .up)
    }

    /// Removes the logged-in user's upvote from a story.
    func unvoteStory(id: Int) async throws {
        try await vote(itemId: id, how: .unvote)
    }

    /// Upvotes a comment on behalf of the logged-in user.
    ///
    /// The same request as upvoting a story: Hacker News votes on *items*, and a
    /// comment is an item. These exist as their own names only because the
    /// callers are different, and because comment votes are tracked separately —
    /// see `InteractionStore`.
    func upvoteComment(id: Int) async throws {
        try await vote(itemId: id, how: .up)
    }

    /// Removes the logged-in user's upvote from a comment.
    func unvoteComment(id: Int) async throws {
        try await vote(itemId: id, how: .unvote)
    }

    private func vote(itemId: Int, how: NewsYCService.VoteAction) async throws {
        try Self.requireAuthCookie()
        // The vote requires the item's per-user `auth` token, which only lives in
        // the item page's HTML, so fetch it first, then cast the vote.
        guard let voteAuth = try await newsYC.voteAuth(forItem: itemId) else {
            throw APIError.voteUnavailable
        }
        try await newsYC.castVote(id: itemId, how: how, auth: voteAuth.auth)
    }

    /// The points on one of the logged-in user's own comments. Hacker News
    /// shows a comment's score only to its author, so this is `nil` for anyone
    /// else's comment, when logged out, or if the page couldn't be read.
    /// `username` is the logged-in user, whose `/threads` the scores are read
    /// from in bulk — see `CommentScoreCache`.
    func ownCommentScore(id: Int, username: String) async -> Int? {
        guard Self.hasAuthCookie else { return nil }
        return await commentScores.score(for: id, username: username)
    }

    /// A user's upvoted comments, most-recent first, for their own profile's
    /// Likes. Hacker News shows `/upvoted` only to its owner, so `username` must
    /// be the signed-in user. `page` is 0-based to match the other user feeds.
    func getLikedComments(username: String, page: Int) async throws -> (comments: [UserComment], hasMore: Bool) {
        // NewsYCService pages the /upvoted list 1-based.
        try await newsYC.upvotedComments(username: username, page: page + 1)
    }

    // MARK: - Polls

    /// A poll's options, in the poll's order, fetched together. An option that
    /// fails to load is left out rather than failing the poll; only when none
    /// load does this throw.
    func getPollOptions(ids: [Int]) async throws -> [PollOption] {
        let (loaded, failure) = await withTaskGroup(of: Result<FirebasePollOptionData, any Error>.self) { group in
            for id in ids {
                group.addTask { [firebase] in
                    do {
                        return try await .success(firebase.getPollOptionAsync(id: id))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            var loaded: [Int: FirebasePollOptionData] = [:]
            var failure: (any Error)?
            for await result in group {
                switch result {
                case let .success(option): loaded[option.id] = option
                case let .failure(error): failure = error
                }
            }
            return (loaded, failure)
        }
        if loaded.isEmpty, let failure { throw failure }
        return ids.compactMap { id in
            loaded[id].map {
                PollOption(id: id, text: $0.text?.normalizeHtmlText() ?? "", votes: $0.score ?? 0)
            }
        }
    }

    /// The signed-in reader's votes in a poll, and the tokens to change them.
    /// `nil` when logged out; throws if the poll's page couldn't be read.
    func pollBallot(pollID: Int, optionIDs: [Int]) async throws -> PollBallot? {
        guard Self.hasAuthCookie else { return nil }
        let votes = try await newsYC.pollVotes(pollID: pollID, optionIDs: optionIDs)
        return PollBallot(
            voted: Set(votes.filter(\.value.alreadyUpvoted).keys),
            tokens: votes.mapValues(\.auth)
        )
    }

    /// Votes for, or withdraws a vote from, one of a poll's options. The token
    /// comes from the reader's `PollBallot`, so this costs a single request.
    func setPollVote(optionID: Int, voted: Bool, ballot: PollBallot) async throws {
        try Self.requireAuthCookie()
        guard let auth = ballot.tokens[optionID] else { throw APIError.voteUnavailable }
        try await newsYC.castVote(id: optionID, how: voted ? .up : .unvote, auth: auth)
    }

    // MARK: - Favorites

    /// Favorites a story on behalf of the logged-in user.
    func favoriteStory(id: Int) async throws {
        try await fave(itemId: id, un: false)
    }

    /// Removes the logged-in user's favorite from a story.
    func unfavoriteStory(id: Int) async throws {
        try await fave(itemId: id, un: true)
    }

    /// Favorites a comment on behalf of the logged-in user.
    ///
    /// The same request as favoriting a story, as with votes: the favorite
    /// link lives on the comment's own page. Their own names for the same
    /// reason as `upvoteComment(id:)`.
    func favoriteComment(id: Int) async throws {
        try await fave(itemId: id, un: false)
    }

    /// Removes the logged-in user's favorite from a comment.
    func unfavoriteComment(id: Int) async throws {
        try await fave(itemId: id, un: true)
    }

    private func fave(itemId: Int, un: Bool) async throws {
        try Self.requireAuthCookie()
        // Like voting, favoriting needs the item's per-user `auth` token from its
        // page HTML.
        guard let faveAuth = try await newsYC.faveAuth(forItem: itemId) else {
            throw APIError.favoriteFailed
        }
        try await newsYC.castFave(id: itemId, un: un, auth: faveAuth.auth)
    }

    /// A user's favorited stories, most-recent first, paginated. Favorites are
    /// public on Hacker News, so this works for any `username`. `page` is 0-based to
    /// match the other user feeds.
    func getFavoriteStories(username: String, page: Int) async throws -> (ids: [Int], hasMore: Bool) {
        // NewsYCService pages the /favorites list 1-based.
        try await newsYC.favoriteStoryIds(username: username, page: page + 1)
    }

    /// A user's favorited comments, most-recent first, paginated. Public, like
    /// favorited stories, so this works for any `username`. `page` is 0-based
    /// to match the other user feeds.
    func getFavoriteComments(username: String, page: Int) async throws -> (comments: [UserComment], hasMore: Bool) {
        // NewsYCService pages the /favorites list 1-based.
        try await newsYC.favoriteComments(username: username, page: page + 1)
    }

    // MARK: - Flagging

    /// Flags a story or comment for Hacker News' moderators on behalf of the
    /// logged-in user. Already flagged counts as done. Throws
    /// `APIError.flagUnavailable` when Hacker News offers this account no flag
    /// link — usually because it hasn't yet earned the karma flagging takes.
    func flagItem(id: Int) async throws {
        try Self.requireAuthCookie()
        // Like voting, flagging needs the item's per-user `auth` token from its
        // page HTML.
        guard let flagAuth = try await newsYC.flagAuth(forItem: id) else {
            throw APIError.flagUnavailable
        }
        guard !flagAuth.alreadyFlagged else { return }
        try await newsYC.castFlag(id: id, auth: flagAuth.auth)
    }

    // MARK: - Commenting

    /// Posts a comment as the logged-in user and returns once Hacker News has
    /// accepted it.
    ///
    /// `parentId` is the item being answered: the story itself for a new
    /// top-level comment, or a comment for a reply — Hacker News makes no
    /// distinction between the two, so neither do we. `storyId` identifies the
    /// thread the comment lands in, which is what HN's form redirects back to
    /// and what we invalidate afterwards.
    ///
    /// Recovering the id Hacker News assigned is a separate, slower step — see
    /// `findPostedCommentId(username:parentId:)`.
    func postComment(parentId: Int, storyId: Int, text: String) async throws {
        try Self.requireAuthCookie()
        // Like voting, posting needs a token that only exists in the form's
        // HTML, so scrape the form first and then send it back with the text.
        guard let form = try await newsYC.commentForm(parentId: parentId, storyId: storyId) else {
            throw APIError.commentUnavailable
        }
        try await newsYC.postComment(fields: form, text: text)

        // The thread now has a comment neither cache knows about.
        await invalidateThread(for: storyId)
    }

    // MARK: - Submitting

    /// Submits a new post as the logged-in user. Pass an empty `url` for a
    /// text post; `text` may be empty for either kind.
    ///
    /// A link that's already on Hacker News isn't posted again — HN upvotes the
    /// existing story instead, reported as `.alreadySubmitted`.
    ///
    /// `username` is the poster, whose submissions are where the new post's id
    /// is recovered from.
    func submitStory(
        title: String,
        url: String,
        text: String,
        username: String
    ) async throws -> SubmissionOutcome {
        try Self.requireAuthCookie()
        // No form is almost always HN's login wall: the session has lapsed.
        guard let form = try await newsYC.submitForm() else {
            throw APIError.notLoggedIn
        }
        let submittedAt = Date.now
        switch try await newsYC.submitStory(fields: form, title: title, url: url, text: text) {
        case .posted:
            return await .posted(storyID: findSubmittedStoryId(username: username, after: submittedAt))
        case let .repost(id):
            return .alreadySubmitted(storyID: id)
        }
    }

    /// How long to wait before each attempt at recovering a new post's id.
    /// Firebase usually has it straight away; the retries cover the moments
    /// when it lags.
    private static let submittedStoryIdDelays: [Duration] = [
        .zero, .seconds(1), .seconds(2),
    ]

    /// The id of the story the user just submitted, or `nil` if it couldn't be
    /// confirmed.
    ///
    /// As with comments, HN's redirect doesn't report the new id, so it's read
    /// from the front of the author's Firebase submissions. Confirming it is a
    /// story — a comment won't decode as one — posted no earlier than this
    /// submission keeps a lagging mirror from handing back the author's
    /// previous post. The title isn't compared because HN sometimes edits it.
    private func findSubmittedStoryId(username: String, after date: Date) async -> Int? {
        // A minute's grace for any difference between our clock and HN's.
        let earliest = Int(date.timeIntervalSince1970) - 60
        var ruledOut: Int?

        for delay in Self.submittedStoryIdDelays {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return nil
            }
            guard let newest = await firebase.getUserAsync(username: username)?.submitted?.first,
                  newest != ruledOut else {
                continue
            }
            guard let story = try? await firebase.getStoryAsync(id: newest),
                  story.by == username, story.time >= earliest else {
                ruledOut = newest
                continue
            }
            return newest
        }
        Logger.posting.warning("Couldn't confirm the id of the story just submitted after \(Self.submittedStoryIdDelays.count, privacy: .public) attempts")
        return nil
    }

    /// How long after posting Hacker News lets a comment's author delete it.
    private static let commentDeleteWindow: TimeInterval = 2 * 60 * 60

    /// Whether a comment posted at `timestamp` is still young enough to delete.
    /// Used to offer Delete only while it can work; HN has the final say (it
    /// also refuses once a comment has replies).
    static func isWithinDeleteWindow(_ timestamp: Date) -> Bool {
        timestamp.timeIntervalSinceNow > -commentDeleteWindow
    }

    /// Deletes one of the logged-in user's comments.
    ///
    /// Throws `APIError.deleteUnavailable` when HN no longer offers deletion —
    /// past the edit window, or once it has replies.
    func deleteComment(id: Int, storyId: Int) async throws {
        try Self.requireAuthCookie()
        guard let form = try await newsYC.deleteForm(commentId: id, storyId: storyId) else {
            throw APIError.deleteUnavailable
        }
        try await newsYC.deleteComment(fields: form)

        // As after posting: both caches now describe a thread that no longer
        // exists.
        await invalidateThread(for: storyId)
    }

    /// How long to wait before each attempt at recovering a posted comment's id.
    ///
    /// The first attempt is immediate. Callers ask for an id only when they need
    /// one — which in practice is a while after the comment was written — so the
    /// mirror has usually caught up and the first ask succeeds. The two short
    /// retries are there for the case where it's asked for straight away.
    private static let postedCommentIdDelays: [Duration] = [
        .zero, .seconds(1), .seconds(2),
    ]

    /// The id Hacker News assigned to a comment the user posted, or `nil` if it
    /// couldn't be confirmed.
    ///
    /// Neither the comment form nor its redirect reports the new id — the
    /// redirect only echoes back the `goto` we sent it. So we ask Firebase for
    /// the author's submissions, which come newest-first, putting their most
    /// recent comment at the front.
    ///
    /// Confirming it is what makes that guess safe rather than merely likely.
    /// A miss doesn't return nothing — it returns the author's *previous*
    /// comment, whose `parent` won't match the one we posted to. Without the
    /// check we'd hand back a real id belonging to a different comment, and a
    /// reply aimed at it would land in an unrelated thread.
    ///
    /// `parentID` is the item the comment was posted under, which is what makes
    /// that confirmation possible. Honours cancellation between attempts.
    func findPostedCommentId(username: String, parentID: Int) async -> Int? {
        // The newest submission we've already ruled out. Seeing the same id
        // again means the mirror simply hasn't caught up, so we can skip the
        // second request that would re-confirm what we already know — which is
        // what keeps a run of failed attempts down to one request each.
        var ruledOut: Int?

        for delay in Self.postedCommentIdDelays {
            do {
                try await Task.sleep(for: delay)
            } catch {
                return nil
            }
            guard let newest = await firebase.getUserAsync(username: username)?.submitted?.first,
                  newest != ruledOut else {
                continue
            }
            guard let comment = await firebase.getCommentAsync(id: newest),
                  comment.by == username, comment.parent == parentID else {
                ruledOut = newest
                continue
            }
            return newest
        }
        Logger.posting.warning("Couldn't confirm the id of a comment just posted under \(parentID, privacy: .public)")
        return nil
    }
}
