//
//  PostedCommentStore.swift
//  Huck
//
//  Created by James Asbury on 12/5/26.
//

import Foundation

/// A comment the reader posted from the app.
struct PostedComment: Identifiable, Equatable, Sendable {
    /// A negative stand-in for the comment's identity, fixed for as long as
    /// the app holds it. It becomes the id of the comment's row in its thread,
    /// so the row keeps its identity when `itemID` arrives. Negative, so it
    /// can never collide with a Hacker News id.
    let id: Int
    /// The Hacker News id, once recovered. HN's comment form doesn't report
    /// it, so it starts out `nil`; see `PostedCommentStore.itemID(for:)`.
    var itemID: Int?
    let author: String
    let text: String
    /// The thread the comment is in.
    let storyID: Int
    /// What it answers: the story for a top-level comment, else a comment.
    let parentID: Int
    let storyTitle: String?
    let timestamp: Date

    /// As a row in its author's profile. `nil` until `itemID` is known, as a
    /// profile row is addressed by its Hacker News id.
    var userComment: UserComment? {
        itemID.map {
            UserComment(
                id: $0,
                author: author,
                text: text,
                storyTitle: storyTitle,
                storyId: storyID,
                timestamp: timestamp
            )
        }
    }
}

/// The comments the reader has posted from the app, until the APIs have them.
///
/// Hacker News takes a comment at once, but the mirrors the app reads from
/// lag behind it: Algolia indexes a comment around a minute later, and a
/// thread or profile loaded in between comes back without it. So every place
/// that shows the reader's comments — the thread, their profile — shows the
/// ones held here as well, until a load includes the server's copy. That keeps
/// a just-posted comment on screen however the page is reloaded, instead of
/// it vanishing for the length of the mirror's lag.
///
/// Comments are held for `retention`, comfortably past the mirrors' lag and
/// the thread cache's lifetime. Readers drop any whose server copy they
/// already show, by `itemID`, so nothing is shown twice.
///
/// Injected app-wide via the environment. Nothing is persisted: by the next
/// launch the mirrors have long caught up.
@MainActor
@Observable
final class PostedCommentStore {
    /// Every comment held, oldest first. Read through the queries below,
    /// which leave out those past `retention`.
    private(set) var comments: [PostedComment] = []

    /// How long a posted comment is held.
    static let retention: TimeInterval = 15 * 60

    /// Id lookups in flight, by posted comment, so concurrent asks share one.
    private var lookups: [Int: Task<Int?, Never>] = [:]

    private let api: any HackerNewsService

    init(api: any HackerNewsService = HackerNewsAPI.live) {
        self.api = api
    }

    // MARK: Recording

    /// Holds a comment Hacker News has just accepted, and starts recovering
    /// its id. The id is wanted soon after — the profile lists the comment by
    /// it, and replying to or deleting it needs it — and Firebase, where it's
    /// read from, has it within a second of posting.
    @discardableResult
    func record(
        text: String,
        author: String,
        storyID: Int,
        parentID: Int,
        storyTitle: String?
    ) -> PostedComment {
        comments.removeAll(where: isExpired)
        let posted = PostedComment(
            id: Int.random(in: Int.min..<0),
            itemID: nil,
            author: author,
            text: text,
            storyID: storyID,
            parentID: parentID,
            storyTitle: storyTitle,
            timestamp: .now
        )
        comments.append(posted)
        Task { _ = await itemID(for: posted.id) }
        return posted
    }

    /// Lets go of a comment the reader has deleted, so it isn't shown again.
    /// `id` is the posted comment's or its Hacker News id; either is accepted,
    /// as a deletion is made from wherever the comment was on screen.
    func forget(_ id: Int) {
        comments.removeAll { $0.id == id || $0.itemID == id }
    }

    // MARK: Reading

    /// The comments held for a thread, oldest first, so each reply comes
    /// after a parent it might have been written to.
    func comments(inStory storyID: Int) -> [PostedComment] {
        comments.filter { $0.storyID == storyID && !isExpired($0) }
    }

    /// The comments held for an author's profile, newest first, as the
    /// profile lists them. Only those whose id is known.
    func userComments(by author: String) -> [UserComment] {
        comments.reversed()
            .filter { $0.author == author && !isExpired($0) }
            .compactMap(\.userComment)
    }

    /// A posted comment's Hacker News id, looking it up if it isn't known
    /// yet. `nil` if it couldn't be confirmed, or isn't held.
    func itemID(for id: Int) async -> Int? {
        guard let posted = comments.first(where: { $0.id == id }) else { return nil }
        if let itemID = posted.itemID { return itemID }
        if let lookup = lookups[id] { return await lookup.value }

        let lookup = Task { [api] in
            await api.findPostedCommentId(username: posted.author, parentID: posted.parentID)
        }
        lookups[id] = lookup
        let itemID = await lookup.value
        lookups[id] = nil
        if let itemID, let index = comments.firstIndex(where: { $0.id == id }) {
            comments[index].itemID = itemID
        }
        return itemID
    }

    private func isExpired(_ posted: PostedComment) -> Bool {
        posted.timestamp.timeIntervalSinceNow < -Self.retention
    }
}
