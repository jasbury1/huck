//
//  Comment.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//
import SwiftUI

@Observable
class Comment {
    /// Identifies the comment to SwiftUI, and never changes for the lifetime of
    /// the object. For a comment from either API this is its Hacker News id; for
    /// one the reader just posted it's a negative stand-in, because HN's comment
    /// form doesn't report the id it assigned. Use `itemID` to *act* on a
    /// comment; this is only for identity and diffing.
    var id: Int
    /// The Hacker News item id, once known — what's needed to reply to or vote
    /// on this comment.
    ///
    /// Normally just `id`. For a comment the reader has posted it starts out
    /// `nil` and is filled in once recovered from the API, a second or two
    /// later. Keeping it apart from `id` is what lets that happen without
    /// changing the row's identity, which would make SwiftUI tear the comment
    /// down and build it again in front of the reader.
    var itemID: Int?
    var nestingLevel: Int
    var text: String
    var points: Int
    var author: String
    var timestamp: Date
    var parent: Comment?
    var children: [Comment]

    init(item: AlgoliaItemData) {
        id = item.id
        itemID = item.id
        nestingLevel = 0
        text = item.text?.normalizeHtmlText() ?? ""
        points = item.points ?? 0
        author = item.author
        parent = nil
        children = []
        timestamp = Date(timeIntervalSince1970: TimeInterval(item.createdAtI))
    }

    /// Builds a comment the reader has posted, so the thread can show it
    /// before the APIs have it.
    ///
    /// Its `id` is the posted comment's negative stand-in, which can never
    /// collide with a real item id. Its `itemID` may not be known yet: Hacker
    /// News' comment form never reports the id it assigned, so that's
    /// recovered in the background and set afterwards (see
    /// `PostedCommentStore`). Until then the comment is real and posted but
    /// not yet addressable, which `isPending` reports.
    init(posted: PostedComment, nestingLevel: Int) {
        id = posted.id
        itemID = posted.itemID
        self.nestingLevel = nestingLevel
        text = posted.text
        points = 1
        author = posted.author
        parent = nil
        children = []
        timestamp = posted.timestamp
    }

    /// Whether this comment is posted but not yet addressable, because its
    /// Hacker News id hasn't come back yet.
    var isPending: Bool { itemID == nil }

    /// This comment's permalink on Hacker News, matching `StoryModel`'s. `nil`
    /// while `itemID` is unknown — there's nothing to link to until then.
    var hackerNewsURL: URL? {
        itemID.flatMap { URL(string: "https://news.ycombinator.com/item?id=\($0)") }
    }

    /// Builds a comment from the realtime Firebase API, used as a fallback when a
    /// story is too new to be indexed by Algolia. Firebase omits a comment's
    /// score, so `points` defaults to 0.
    init(firebase item: FirebaseCommentData, nestingLevel: Int) {
        id = item.id
        itemID = item.id
        self.nestingLevel = nestingLevel
        text = item.text?.normalizeHtmlText() ?? ""
        points = 0
        author = item.by ?? ""
        parent = nil
        children = []
        timestamp = Date(timeIntervalSince1970: TimeInterval(item.time ?? 0))
    }
}
