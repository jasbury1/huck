//
//  APIError.swift
//  Huck
//
//  Created by James Asbury on 12/30/25.
//

import Foundation

/// Everything that can go wrong talking to Hacker News, as the reader needs to
/// hear it.
///
/// The API layer throws nothing else. Transport failures are translated at
/// the one seam to the network (`URLSessionTransport`), and unusable answers
/// where they're read, so a view never has to make sense of a `URLError` or a
/// status code. The one exception is cancellation, which isn't a failure and
/// passes through as `CancellationError` (see `Error.isCancellation`).
///
/// Each case's `errorDescription` is the message shown under an alert's title
/// or a failed page's heading. The title says *what* failed ("Couldn't Post
/// Comment") and comes from the view, which knows; the message says *why*, and
/// what to do about it. See "Errors" in `Networking/README.md` for the
/// conventions they follow.
nonisolated enum APIError: Error, Equatable, LocalizedError {
    // MARK: Connection

    /// The device has no usable connection.
    case offline
    /// The request went out but no answer came back in time.
    case timedOut
    /// Hacker News, or a service behind it, couldn't be reached at all.
    case unreachable
    /// The service answered, but turned the request away: an outage, or its
    /// rate limiter.
    case serviceUnavailable
    /// The service answered with something that can't be read — an upstream
    /// change Huck doesn't understand yet.
    case unexpectedResponse
    /// The story, comment, or user doesn't exist, or no longer does.
    case notFound

    // MARK: Account

    /// No session to act with: never signed in, or one that has since lapsed.
    case notLoggedIn
    case loginFailed
    /// Hacker News answered the login with its reCAPTCHA challenge instead of
    /// accepting or rejecting the credentials. Distinct from `loginFailed` so
    /// we don't tell someone their correct password is wrong.
    case loginValidationRequired

    // MARK: Actions

    /// Hacker News offered no vote link for the item, which it withholds once
    /// an item is archived.
    case voteUnavailable
    case voteFailed
    case favoriteFailed
    /// Hacker News offers this account no flag link for the item — usually
    /// because it hasn't yet earned the karma flagging takes.
    case flagUnavailable
    case flagFailed
    /// Hacker News offered no comment form for the item: the thread is locked
    /// or archived.
    case commentUnavailable
    /// Hacker News refused the comment. It doesn't say why in a form we can
    /// read, and the reasons are varied — a duplicate, posting too fast, a
    /// stale form token.
    case commentFailed
    /// A reply was aimed at a comment the reader posted moments ago whose
    /// Hacker News id still can't be confirmed, so there's nothing to hang the
    /// reply off yet. Retrying usually resolves it.
    case unknownReplyTarget
    /// Hacker News no longer offers to delete the comment — the edit window
    /// has passed, or it has replies.
    case deleteUnavailable
    /// Hacker News offered to delete the comment but didn't accept the request.
    case deleteFailed
    /// Hacker News refused the submission. As with comments, it doesn't say
    /// why in a form we can read.
    case submitFailed

    // The messages read best whole, so they're kept to one line each.
    // swiftlint:disable line_length
    var errorDescription: String? {
        switch self {
        case .offline:
            String(localized: "You're offline. Check your internet connection and try again.", comment: "Error message: the device has no internet connection.")
        case .timedOut:
            String(localized: "Hacker News took too long to respond. Try again in a moment.", comment: "Error message: a request timed out.")
        case .unreachable:
            String(localized: "Huck couldn't reach Hacker News. Try again in a moment.", comment: "Error message: the server couldn't be reached.")
        case .serviceUnavailable:
            String(localized: "Hacker News is busy right now. Wait a moment and try again.", comment: "Error message: the server is overloaded or rate limiting.")
        case .unexpectedResponse:
            String(localized: "Hacker News sent a response Huck didn't understand. Try again later.", comment: "Error message: the server's answer couldn't be read.")
        case .notFound:
            String(localized: "It may have been deleted, or the link may be incorrect.", comment: "Error message: a story, comment, or user doesn't exist.")
        case .notLoggedIn:
            String(localized: "Your Hacker News session has ended. Sign in again to continue.", comment: "Error message: the user's sign-in has expired.")
        case .loginFailed:
            String(localized: "The username or password is incorrect.", comment: "Error message: sign-in was rejected.")
        case .loginValidationRequired:
            String(localized: "Hacker News wants to confirm it's you. Sign in once at news.ycombinator.com in Safari, then try again here.", comment: "Error message: Hacker News asked for a captcha.")
        case .voteUnavailable:
            String(localized: "Hacker News isn't accepting votes on this anymore.", comment: "Error message: voting has closed on an item.")
        case .voteFailed:
            String(localized: "Hacker News didn't record your vote. Try again in a moment.", comment: "Error message: a vote was refused.")
        case .favoriteFailed:
            String(localized: "Hacker News didn't update your favorites. Try again in a moment.", comment: "Error message: favoriting was refused.")
        case .flagUnavailable:
            String(localized: "Hacker News lets accounts flag once they've earned some karma. You can email the moderators instead.", comment: "Error message: the account can't flag yet.")
        case .flagFailed:
            String(localized: "Hacker News didn't accept the flag. Try again in a moment.", comment: "Error message: a flag was refused.")
        case .commentUnavailable:
            String(localized: "This thread isn't accepting comments. It may be locked or too old to reply to.", comment: "Error message: commenting is closed on a thread.")
        case .commentFailed:
            String(localized: "Hacker News didn't accept your comment. You may be posting too quickly. Wait a moment and try again.", comment: "Error message: a comment was refused.")
        case .unknownReplyTarget:
            String(localized: "Hacker News hasn't finished publishing the comment you're replying to. Wait a moment and try again. Your reply is saved.", comment: "Error message: replying to a comment that isn't published yet.")
        case .deleteUnavailable:
            String(localized: "Comments can only be deleted shortly after they're posted, and before anyone replies.", comment: "Error message: a comment can no longer be deleted.")
        case .deleteFailed:
            String(localized: "Hacker News didn't delete the comment. Try again in a moment.", comment: "Error message: deleting a comment was refused.")
        case .submitFailed:
            String(localized: "Hacker News didn't accept your post. You may be posting too quickly, or the title or link may not be allowed. Check them and try again.", comment: "Error message: a submission was refused.")
        }
    }

    // swiftlint:enable line_length

    /// An SF Symbol that suits the failure, for full-page failure states.
    var systemImage: String {
        switch self {
        case .offline: "wifi.slash"
        case .notFound: "doc.questionmark"
        case .notLoggedIn, .loginFailed, .loginValidationRequired: "person.crop.circle.badge.exclamationmark"
        default: "exclamationmark.triangle"
        }
    }
}

// MARK: - Translating failures

nonisolated extension APIError {
    /// The failure a transport error stands for. Callers handle cancellation
    /// before getting here; it isn't a failure.
    init(transportError error: any Error) {
        if let error = error as? APIError {
            self = error
            return
        }
        guard let urlError = error as? URLError else {
            self = .unreachable
            return
        }
        switch urlError.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed,
             .internationalRoamingOff, .callIsActive:
            self = .offline
        case .timedOut:
            self = .timedOut
        case .badServerResponse, .cannotDecodeContentData, .cannotDecodeRawData,
             .cannotParseResponse, .zeroByteResource:
            self = .unexpectedResponse
        default:
            self = .unreachable
        }
    }

    /// The failure an HTTP status stands for, or `nil` for a success.
    init?(status: Int) {
        switch status {
        case 200..<300: return nil
        case 404: self = .notFound
        // 429 and 503 are how Hacker News and its mirrors say "slow down".
        case 429, 500..<600: self = .serviceUnavailable
        default: self = .unexpectedResponse
        }
    }
}

// MARK: - Presenting

extension Error {
    /// Whether this is a cancelled task rather than a failure — a view that
    /// scrolled away, a search retyped. Never shown to the reader.
    nonisolated var isCancellation: Bool {
        self is CancellationError || (self as? URLError)?.code == .cancelled
    }

    /// What to tell the reader about this error: an `APIError`'s own message,
    /// and a general one for anything else, whose system description wouldn't
    /// be written for them.
    var readerMessage: String {
        if let error = self as? APIError, let description = error.errorDescription {
            return description
        }
        return String(
            localized: "Something went wrong. Try again in a moment.",
            comment: "Error message: a failure with no more specific explanation."
        )
    }

    /// An SF Symbol for a full-page failure state.
    var systemImage: String {
        (self as? APIError)?.systemImage ?? "exclamationmark.triangle"
    }
}
