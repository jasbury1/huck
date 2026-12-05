//
//  FavoriteCommentsTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

/// Reading a favorited-comments page, and keeping saved interactions readable
/// as sets are added to them.
struct FavoriteCommentsTests {
    // MARK: Comment-list pages

    /// One row of `/favorites?comments=t` as Hacker News serves it signed out:
    /// the author's link carries no `hnuser` class.
    private static let signedOutRow = """
        <tr class="athing" id="49961374"><td class="ind"></td><td class="default">\
        <div><span class="comhead"><a href="user?id=tomhow">tomhow</a> \
        <span class="age" title="2026-10-05T06:35:46"><a href="item?id=49961374">61 days ago</a></span> \
        <span class="navs"> | <a href="item?id=49961329">parent</a>\
        <span class="onstory"> |  on: <a href="item?id=49953288" title="Bill Draper has died">Bill Draper has died</a></span>\
        </span></span></div><br>\
        <div class="comment"><div class="commtext c00">Please spare us the flouncing.</div></div></td></tr>
        """

    @Test func readsAFavoritedCommentWithoutAnHNUserClass() throws {
        let comment = try #require(NewsYCService.comments(in: Self.signedOutRow).first)
        #expect(comment.id == 49_961_374)
        #expect(comment.author == "tomhow")
        #expect(comment.storyId == 49_953_288)
        #expect(comment.storyTitle == "Bill Draper has died")
    }

    @Test func prefersTheHNUserLinkWhenThereIsOne() throws {
        let row = Self.signedOutRow.replacingOccurrences(
            of: #"<a href="user?id=tomhow">tomhow</a>"#,
            with: #"<a href="user?id=tomhow" class="hnuser">tomhow</a>"#
        )
        let comment = try #require(NewsYCService.comments(in: row).first)
        #expect(comment.author == "tomhow")
    }

    // MARK: Saved interactions

    @Test func readsASavedFileFromBeforeCommentFavorites() throws {
        let saved = #"{"upvoted":[1],"upvotedComments":[2],"favorited":[3],"hidden":[4]}"#
        let interactions = try JSONDecoder().decode(PersistedInteractions.self, from: Data(saved.utf8))
        #expect(interactions.upvoted == [1])
        #expect(interactions.upvotedComments == [2])
        #expect(interactions.favorited == [3])
        #expect(interactions.hidden == [4])
        #expect(interactions.favoritedComments.isEmpty)
    }

    @Test func keepsFavoritedCommentsThroughASave() throws {
        var interactions = PersistedInteractions()
        interactions.favoritedComments = [5]
        let data = try JSONEncoder().encode(interactions)
        #expect(try JSONDecoder().decode(PersistedInteractions.self, from: data).favoritedComments == [5])
    }
}
