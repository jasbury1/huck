//
//  CommentFetcherTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

/// The thread the posted-comment tests are in.
private let storyID = 1

@MainActor
struct CommentFetcherTests {
    @Test func aThreadNotYetLoadedIsntEmpty() {
        // Before the first load, no comments means none yet — not none at all,
        // so the thread shows a spinner rather than "No comments yet."
        let fetcher = CommentFetcher(id: 1)
        #expect(!fetcher.hasLoaded)
        #expect(!fetcher.isEmpty)
    }

    // MARK: Posted comments

    /// A thread loaded from the server: 10, with a reply 11 and its reply 12,
    /// then 20.
    private func loadedThread() -> CommentFetcher {
        let fetcher = CommentFetcher(id: storyID)
        fetcher.comments = [
            .loaded(id: 10, level: 0),
            .loaded(id: 11, level: 1),
            .loaded(id: 12, level: 2),
            .loaded(id: 20, level: 0),
        ]
        return fetcher
    }

    private func posted(
        id: Int = -1,
        itemID: Int? = nil,
        parentID: Int = storyID,
        at timestamp: Date = .now
    ) -> PostedComment {
        PostedComment(
            id: id,
            itemID: itemID,
            author: "me",
            text: "posted",
            storyID: storyID,
            parentID: parentID,
            storyTitle: nil,
            timestamp: timestamp
        )
    }

    @Test func placesATopLevelCommentAtTheFootOfTheThread() {
        let fetcher = loadedThread()
        fetcher.postedComments = [posted()]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20, -1])
        #expect(fetcher.comments.last?.nestingLevel == 0)
    }

    @Test func placesAReplyAtTheEndOfItsParentsReplies() {
        let fetcher = loadedThread()
        fetcher.postedComments = [posted(parentID: 10)]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, -1, 20])
        #expect(fetcher.comments[3].nestingLevel == 1)
    }

    @Test func placesAReplyToAPostedComment() {
        let fetcher = loadedThread()
        fetcher.postedComments = [
            posted(id: -1, itemID: 30),
            posted(id: -2, parentID: 30),
        ]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20, -1, -2])
        #expect(fetcher.comments.last?.nestingLevel == 1)
    }

    @Test func waitsForAReplysParentToLoad() {
        let fetcher = loadedThread()
        fetcher.postedComments = [posted(parentID: 99)]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20])
    }

    @Test func givesTheRowItsIDOnceKnown() {
        let fetcher = loadedThread()
        fetcher.postedComments = [posted()]
        let row = fetcher.comments.last
        fetcher.postedComments = [posted(itemID: 30)]
        // The same row, so SwiftUI updates it in place.
        #expect(fetcher.comments.last === row)
        #expect(row?.itemID == 30)
    }

    @Test func dropsTheStandInOnceTheServerHasItByID() {
        let fetcher = loadedThread()
        fetcher.comments.append(.loaded(id: 30, by: "me"))
        fetcher.postedComments = [posted(itemID: 30)]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20, 30])
    }

    @Test func recognisesTheServersCopyBeforeItsIDIsKnown() {
        let postedAt = Date.now
        let fetcher = loadedThread()
        fetcher.comments.insert(.loaded(id: 30, by: "me", level: 1, at: postedAt), at: 3)
        fetcher.postedComments = [posted(parentID: 10, at: postedAt)]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 30, 20])
    }

    @Test func doesntMistakeAnEarlierCommentForTheServersCopy() {
        let postedAt = Date.now
        let fetcher = loadedThread()
        // The same author under the same parent, but from an hour before.
        fetcher.comments.append(.loaded(id: 5, by: "me", at: postedAt.addingTimeInterval(-3600)))
        fetcher.postedComments = [posted(at: postedAt)]
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20, 5, -1])
    }

    @Test func letsGoOfACommentNoLongerPosted() {
        let fetcher = loadedThread()
        fetcher.postedComments = [posted()]
        fetcher.postedComments = []
        #expect(fetcher.comments.map(\.id) == [10, 11, 12, 20])
    }
}
