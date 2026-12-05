//
//  APIErrorTests.swift
//  HuckTests
//

import Foundation
@testable import Huck
import Testing

/// How failures are translated into what the reader is told.
struct APIErrorTests {
    @Test(arguments: [
        (URLError.Code.notConnectedToInternet, APIError.offline),
        (.networkConnectionLost, .offline),
        (.timedOut, .timedOut),
        (.cannotFindHost, .unreachable),
        (.cannotConnectToHost, .unreachable),
        (.badServerResponse, .unexpectedResponse),
    ])
    func transportErrorsMapToReaderFacingCases(code: URLError.Code, expected: APIError) {
        #expect(APIError(transportError: URLError(code)) == expected)
    }

    @Test func anAPIErrorPassesThroughUnchanged() {
        #expect(APIError(transportError: APIError.voteFailed) == .voteFailed)
    }

    @Test(arguments: [
        (404, APIError.notFound),
        (429, .serviceUnavailable),
        (503, .serviceUnavailable),
        (403, .unexpectedResponse),
    ])
    func statusesMapToFailures(status: Int, expected: APIError) {
        #expect(APIError(status: status) == expected)
    }

    @Test func successIsNotAFailure() {
        #expect(APIError(status: 200) == nil)
        #expect(APIError(status: 204) == nil)
    }

    @Test func cancellationIsNotShown() {
        #expect(CancellationError().isCancellation)
        #expect(URLError(.cancelled).isCancellation)
        #expect(!APIError.offline.isCancellation)
    }

    @Test func everyMessageIsASentence() {
        let all: [APIError] = [
            .offline, .timedOut, .unreachable, .serviceUnavailable, .unexpectedResponse,
            .notFound, .notLoggedIn, .loginFailed, .loginValidationRequired,
            .voteUnavailable, .voteFailed, .favoriteFailed, .flagUnavailable, .flagFailed,
            .commentUnavailable, .commentFailed, .unknownReplyTarget, .deleteUnavailable,
            .deleteFailed, .submitFailed,
        ]
        for error in all {
            let message = error.readerMessage
            #expect(message.hasSuffix("."), "\(error)'s message ends with a period")
            #expect(message.first?.isUppercase == true, "\(error)'s message starts with a capital")
        }
    }

    @Test func otherErrorsGetAGeneralMessage() {
        struct Unexpected: Error {}
        #expect(Unexpected().readerMessage == "Something went wrong. Try again in a moment.")
    }

    // MARK: Deleted stories

    @Test func aMissingStoryIsUnavailable() throws {
        let item = try JSONDecoder().decode(FirebaseStoryItem.self, from: Data("null".utf8))
        guard case .unavailable = item else {
            Issue.record("Expected a null item to be unavailable")
            return
        }
    }

    @Test func aDeletedStoryIsUnavailable() throws {
        let json = #"{"deleted": true, "id": 1, "time": 1700000000, "type": "story"}"#
        let item = try JSONDecoder().decode(FirebaseStoryItem.self, from: Data(json.utf8))
        guard case .unavailable = item else {
            Issue.record("Expected a deleted story to be unavailable")
            return
        }
    }

    @Test func aLiveStoryDecodes() throws {
        let json = #"{"by": "pg", "id": 1, "score": 57, "time": 1160418111, "title": "Y Combinator", "type": "story"}"#
        let item = try JSONDecoder().decode(FirebaseStoryItem.self, from: Data(json.utf8))
        guard case let .story(story) = item else {
            Issue.record("Expected a story")
            return
        }
        #expect(story.title == "Y Combinator")
    }
}
