//
//  NewsYCService.swift
//  Huck
//
//  Created by James Asbury on 8/15/26.
//

import Foundation
import OSLog

// MARK: - Service

/// Reverse-engineered access to `news.ycombinator.com` itself, for the actions the
/// official JSON APIs (Algolia, Firebase) don't offer — currently voting.
///
/// Unlike the JSON services, this one scrapes HTML: HN embeds a per-user, per-item
/// `auth` token inside the vote links on its pages, and that token is required to
/// cast a vote. Requests are authenticated automatically because the transport's
/// standard session attaches the `user` cookie we store in `HTTPCookieStorage.shared`.
///
/// This service is an implementation detail of the API layer — callers reach it only
/// through `HackerNewsAPI`, never directly. All HTML parsing is localized here and in
/// this type's `+Reading` and `+Parsing` extensions, so a markup change upstream is
/// fixed within the service.
struct NewsYCService {
    let transport: any HTTPTransport

    static let baseUri = "https://news.ycombinator.com"

    /// A polite, identifiable User-Agent for our scraping requests.
    static let userAgent = "Huck (iOS; Hacker News client)"

    /// The direction of a vote. HN uses `how=up` to upvote and `how=un` to undo.
    enum VoteAction: String {
        case up
        case unvote = "un"
    }

    // MARK: - Voting

    /// Fetches an item's page and extracts the `auth` token needed to vote on it,
    /// along with whether the current user has already upvoted it. Returns `nil`
    /// if the page has no token (e.g. not logged in, voting closed, or markup
    /// changed), and throws if the page couldn't be read.
    func voteAuth(forItem id: Int) async throws -> (auth: String, alreadyUpvoted: Bool)? {
        let html = try await fetchHTML(from: Self.itemURL(id: id))
        // The story's own vote anchor is `id='up_<ID>'` (or `id='un_<ID>'` once
        // voted); its href carries `auth=<TOKEN>`. Scope the match to that anchor
        // so we don't pick up a comment's token.
        guard let auth = Self.firstMatch(
            in: html,
            pattern: "id=['\"](?:up|un)_\(id)['\"][^>]*?auth=([0-9a-fA-F]+)"
        ) else {
            Logger.scraping.warning("No vote token for item \(id, privacy: .public) on its page (logged out, voting closed, or markup changed)")
            return nil
        }
        // When already upvoted, HN swaps the up arrow for an `un_<ID>` unvote link.
        let alreadyUpvoted = Self.contains(in: html, pattern: "id=['\"]un_\(id)['\"]")
        return (auth, alreadyUpvoted)
    }

    /// The vote token and current vote for each of a poll's options, read from
    /// the poll's page in one request rather than one per option.
    ///
    /// Each option carries the same vote anchors a story does, so they're
    /// matched exactly as `voteAuth(forItem:)` matches a story's. An option
    /// missing from the result has no vote link at all — Hacker News removes
    /// them once a poll is archived. Throws if the page couldn't be read.
    func pollVotes(pollID: Int, optionIDs: [Int]) async throws -> [Int: (auth: String, alreadyUpvoted: Bool)] {
        let html = try await fetchHTML(from: Self.itemURL(id: pollID))
        var votes: [Int: (auth: String, alreadyUpvoted: Bool)] = [:]
        for id in optionIDs {
            guard let auth = Self.firstMatch(
                in: html,
                pattern: "id=['\"](?:up|un)_\(id)['\"][^>]*?auth=([0-9a-fA-F]+)"
            ) else { continue }
            votes[id] = (auth, Self.contains(in: html, pattern: "id=['\"]un_\(id)['\"]"))
        }
        if votes.isEmpty, !optionIDs.isEmpty {
            Logger.scraping.info("No vote tokens for any of poll \(pollID, privacy: .public)'s \(optionIDs.count, privacy: .public) options (archived, or markup changed)")
        }
        return votes
    }

    /// Casts (or undoes) a vote on an item. Throws `APIError.voteFailed` on a
    /// non-success response.
    func castVote(id: Int, how: VoteAction, auth: String) async throws {
        var components = URLComponents(string: "\(Self.baseUri)/vote")!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "how", value: how.rawValue),
            URLQueryItem(name: "auth", value: auth),
        ]
        guard let url = components.url else { throw APIError.voteFailed }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            Logger.scraping.error("Vote (\(how.rawValue, privacy: .public)) on item \(id, privacy: .public) refused with status \(response.statusCode, privacy: .public)")
            throw APIError.voteFailed
        }
    }

    // MARK: - Favoriting

    /// Fetches an item's page and extracts the `auth` token needed to favorite it,
    /// along with whether the current user has already favorited it. Returns `nil`
    /// if the page has no token (e.g. not logged in, or markup changed), and
    /// throws if the page couldn't be read.
    func faveAuth(forItem id: Int) async throws -> (auth: String, alreadyFavorited: Bool)? {
        let html = try await fetchHTML(from: Self.itemURL(id: id))
        // The item's favorite link is `fave?id=<ID>&auth=<TOKEN>` (and gains `un=t`
        // once favorited). Scope to this id so we don't pick up a comment's link.
        guard let auth = Self.firstMatch(
            in: html,
            pattern: "fave\\?id=\(id)[^'\"]*?auth=([0-9a-fA-F]+)"
        ) else {
            Logger.scraping.warning("No favorite token for item \(id, privacy: .public) on its page (logged out, or markup changed)")
            return nil
        }
        let alreadyFavorited = Self.contains(in: html, pattern: "fave\\?id=\(id)[^'\"]*?un=t")
        return (auth, alreadyFavorited)
    }

    /// Favorites (or un-favorites, when `un` is true) an item. Throws
    /// `APIError.favoriteFailed` on a non-success response.
    func castFave(id: Int, un: Bool, auth: String) async throws {
        var components = URLComponents(string: "\(Self.baseUri)/fave")!
        var items = [URLQueryItem(name: "id", value: String(id))]
        if un { items.append(URLQueryItem(name: "un", value: "t")) }
        items.append(URLQueryItem(name: "auth", value: auth))
        components.queryItems = items
        guard let url = components.url else { throw APIError.favoriteFailed }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            Logger.scraping.error("Favorite (un: \(un, privacy: .public)) on item \(id, privacy: .public) refused with status \(response.statusCode, privacy: .public)")
            throw APIError.favoriteFailed
        }
    }

    // MARK: - Flagging

    /// Fetches an item's page and extracts the `auth` token needed to flag it,
    /// along with whether the current user has already flagged it. Returns
    /// `nil` if there's no flag link: logged out, an account without the karma
    /// Hacker News requires to flag, the reader's own item, or changed markup.
    /// Throws if the page couldn't be read.
    func flagAuth(forItem id: Int) async throws -> (auth: String, alreadyFlagged: Bool)? {
        let html = try await fetchHTML(from: Self.itemURL(id: id))
        // The item's flag link is `flag?id=<ID>&auth=<TOKEN>` (and gains `un=t`
        // once flagged, when it reads "unflag"). The `&` after the id scopes the
        // match to exactly this item, so a reply's link — or item 1234's, when
        // flagging 123 — isn't picked up instead.
        guard let auth = Self.firstMatch(
            in: html,
            pattern: "flag\\?id=\(id)&[^'\"]*?auth=([0-9a-fA-F]+)"
        ) else {
            Logger.scraping.info("No flag token for item \(id, privacy: .public) on its page (logged out, too little karma, or markup changed)")
            return nil
        }
        let alreadyFlagged = Self.contains(in: html, pattern: "flag\\?id=\(id)&[^'\"]*?un=t")
        return (auth, alreadyFlagged)
    }

    /// Flags an item for Hacker News' moderators. Throws `APIError.flagFailed`
    /// on a non-success response.
    func castFlag(id: Int, auth: String) async throws {
        var components = URLComponents(string: "\(Self.baseUri)/flag")!
        components.queryItems = [
            URLQueryItem(name: "id", value: String(id)),
            URLQueryItem(name: "auth", value: auth),
        ]
        guard let url = components.url else { throw APIError.flagFailed }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (_, response) = try await transport.data(for: request)
        guard (200..<300).contains(response.statusCode) else {
            Logger.scraping.error("Flag on item \(id, privacy: .public) refused with status \(response.statusCode, privacy: .public)")
            throw APIError.flagFailed
        }
    }

    // MARK: - Commenting

    /// The hidden fields Hacker News' comment form carries, in document order,
    /// or `nil` if the form couldn't be found. Throws if Hacker News couldn't
    /// be reached.
    ///
    /// Posting is a two-step exchange for the same reason voting is: the form
    /// carries a per-user, per-parent `hmac` that HN checks as a CSRF token, and
    /// it exists only in the page's HTML. We forward *whatever* hidden inputs the
    /// form declares rather than naming them one by one, so a field renamed or
    /// added upstream keeps working without a code change here.
    ///
    /// `parentId` is the item being answered — a story for a new top-level
    /// comment, a comment for a reply — and `storyId` only decides where HN sends
    /// the browser afterwards, matching what the web form does.
    func commentForm(parentId: Int, storyId: Int) async throws -> [(name: String, value: String)]? {
        // `/reply` is tried first for both cases: it serves the same form for any
        // commentable item and weighs a few hundred bytes, where a popular story's
        // `/item` page is the entire rendered thread. The item page is kept as a
        // fallback in case HN ever stops serving `/reply` for stories themselves.
        let candidates = [
            Self.replyURL(parentId: parentId, storyId: storyId),
            Self.itemURL(id: parentId),
        ]
        for case let url? in candidates {
            // A page that's missing or unreadable may just mean this route
            // isn't served; the next one is worth a try. Not reaching Hacker
            // News at all isn't something the next one would fix.
            let html: String
            do {
                html = try await fetchHTML(from: url)
            } catch APIError.notFound, APIError.unexpectedResponse {
                continue
            }
            let fields = Self.hiddenFields(inFormWithAction: "comment", of: html)
            // Confirm the form we found actually targets the item we mean to
            // answer. A logged-out page (HN serves a login wall instead) or an
            // unexpected form won't carry a matching `parent`, and posting it
            // would put the comment somewhere the user didn't ask for.
            guard fields.contains(where: { $0.name == "parent" && $0.value == String(parentId) }) else {
                continue
            }
            return fields
        }
        Logger.scraping.error("No comment form for parent \(parentId, privacy: .public) (logged out, thread locked, or markup changed)")
        return nil
    }

    /// Posts a comment, sending the scraped form fields back alongside the text.
    /// Throws `APIError.commentFailed` if Hacker News doesn't accept it.
    func postComment(fields: [(name: String, value: String)], text: String) async throws {
        guard let url = URL(string: "\(Self.baseUri)/comment") else { throw APIError.commentFailed }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = FormBody.encoded(fields + [(name: "text", value: text)])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let response = try await sendWrite(request)
        // HN redirects on success and re-renders the form (200) on refusal, so
        // the status code is the whole answer — see `RequestKind.write`.
        guard let http = response as? HTTPURLResponse, http.statusCode == 302 else {
            // A 200 is HN re-rendering the form: posting too fast, a duplicate,
            // a stale `hmac`, or a locked thread.
            Logger.scraping.error("Comment refused with status \(Self.statusCode(of: response), privacy: .public)")
            throw APIError.commentFailed
        }
    }

    // MARK: - Submitting

    /// What Hacker News did with a submission it accepted.
    enum SubmitResponse {
        /// A new post was created; HN doesn't say under which id.
        case posted
        /// The link was already on HN, which upvoted that story instead.
        case repost(storyID: Int)
    }

    /// The hidden fields of Hacker News' submit form, or `nil` if it couldn't be
    /// found — most likely because the session has lapsed and HN served its
    /// login wall, whose forms carry no `action` and so never match.
    ///
    /// The same two-step exchange as commenting: the form carries a one-time
    /// `fnid` that `/r` checks, and it exists only in the page's HTML. Every
    /// hidden input is forwarded rather than naming them, so a field added or
    /// renamed upstream keeps working.
    ///
    /// Throws if the page couldn't be read.
    func submitForm() async throws -> [(name: String, value: String)]? {
        guard let url = URL(string: "\(Self.baseUri)/submit") else { return nil }
        let html = try await fetchHTML(from: url)
        // HN has written form actions both with and without a leading slash.
        let fields = ["r", "/r"]
            .lazy
            .map { Self.hiddenFields(inFormWithAction: $0, of: html) }
            .first { !$0.isEmpty }
        if fields == nil {
            Logger.scraping.error("No submit form on /submit (logged out, or markup changed)")
        }
        return fields
    }

    /// Submits a post, sending the scraped form fields back alongside its
    /// content. `url` and `text` may each be empty; HN decides the kind of post
    /// from which are filled in, as its own form does.
    ///
    /// Throws `APIError.notLoggedIn` if HN bounced the request to its login
    /// page, and `APIError.submitFailed` if it refused the post.
    func submitStory(
        fields: [(name: String, value: String)],
        title: String,
        url: String,
        text: String
    ) async throws -> SubmitResponse {
        guard let endpoint = URL(string: "\(Self.baseUri)/r") else { throw APIError.submitFailed }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = FormBody.encoded(fields + [
            (name: "title", value: title),
            (name: "url", value: url),
            (name: "text", value: text),
        ])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let response = try await sendWrite(request)
        // As with comments, an accepted POST is answered with a redirect and a
        // refused one — a title too long, posting too fast — re-renders the form
        // with a 200. Where the redirect points tells the accepted cases apart:
        // `newest` for a new post, the existing story's page for a repost.
        guard let http = response as? HTTPURLResponse, http.statusCode == 302,
              let location = http.value(forHTTPHeaderField: "Location") else {
            Logger.scraping.error("Submission refused with status \(Self.statusCode(of: response), privacy: .public)")
            throw APIError.submitFailed
        }
        if location.hasSuffix("newest") {
            Logger.scraping.info("Submission accepted as a new post")
            return .posted
        }
        if let id = Self.firstMatch(in: location, pattern: "item\\?id=(\\d+)").flatMap(Int.init) {
            Logger.scraping.info("Submission was a repost of item \(id, privacy: .public)")
            return .repost(storyID: id)
        }
        if location.contains("login") {
            Logger.scraping.warning("Submission bounced to the login page; the session has lapsed")
            throw APIError.notLoggedIn
        }
        // Anywhere else is unexplained. Reporting it as a failure keeps the
        // draft, and a retry of a post that did go through is caught by HN's own
        // duplicate check for links.
        Logger.scraping.error("Submission redirected somewhere unexpected: \(location)")
        throw APIError.submitFailed
    }

    // MARK: - Deleting

    /// The hidden fields of Hacker News' delete confirmation form for one of
    /// the reader's comments, or `nil` if HN didn't offer one.
    ///
    /// The same two-step exchange as posting: `/delete-confirm` carries a
    /// per-user, per-item `hmac` that `/xdelete` checks. HN serves the form only
    /// while the comment can still be deleted — to its author, within the edit
    /// window — so a missing form is the answer "not any more", not a glitch.
    /// Throws if the page couldn't be read.
    func deleteForm(commentId: Int, storyId: Int) async throws -> [(name: String, value: String)]? {
        var components = URLComponents(string: "\(Self.baseUri)/delete-confirm")
        components?.queryItems = [
            URLQueryItem(name: "id", value: String(commentId)),
            URLQueryItem(name: "goto", value: "item?id=\(storyId)"),
        ]
        guard let url = components?.url else { return nil }
        let html = try await fetchHTML(from: url)
        // HN has written the action both with and without a leading slash.
        let fields = ["/xdelete", "xdelete"]
            .lazy
            .map { Self.hiddenFields(inFormWithAction: $0, of: html) }
            .first { !$0.isEmpty } ?? []
        // As with replies, confirm the form names the comment we mean, so a
        // stray form can never delete the wrong one.
        guard fields.contains(where: { $0.name == "id" && $0.value == String(commentId) }) else {
            // Usually the expected answer — past the edit window, or replied to.
            Logger.scraping.info("No delete form for comment \(commentId, privacy: .public)")
            return nil
        }
        return fields
    }

    /// Deletes a comment by sending the scraped confirmation form back with its
    /// "Yes" button. Throws `APIError.deleteFailed` if HN doesn't accept it.
    func deleteComment(fields: [(name: String, value: String)]) async throws {
        guard let url = URL(string: "\(Self.baseUri)/xdelete") else { throw APIError.deleteFailed }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        // `d` is the submit button the reader would have pressed; it isn't a
        // hidden field, so it's added here.
        request.httpBody = FormBody.encoded(fields + [(name: "d", value: "Yes")])
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")

        let response = try await sendWrite(request)
        // Like the comment form, an accepted POST is answered with a redirect.
        guard let http = response as? HTTPURLResponse, http.statusCode == 302 else {
            Logger.scraping.error("Delete refused with status \(Self.statusCode(of: response), privacy: .public)")
            throw APIError.deleteFailed
        }
    }

    /// The reply form's URL. `goto` is where HN sends the browser after a
    /// successful post; we never follow it, but it's part of the form HN expects
    /// back, so it's set to the thread the comment belongs to.
    private static func replyURL(parentId: Int, storyId: Int) -> URL? {
        var components = URLComponents(string: "\(Self.baseUri)/reply")
        components?.queryItems = [
            URLQueryItem(name: "id", value: String(parentId)),
            URLQueryItem(name: "goto", value: "item?id=\(storyId)"),
        ]
        return components?.url
    }

    /// Sends a form POST that writes to Hacker News — the one way any write
    /// leaves the app, so a dry run (see `PostingMode`) covers every one.
    ///
    /// In a dry run nothing is sent. The answer is made up instead, shaped like
    /// Hacker News' own so each caller reads it as it would a real one: a
    /// redirect to `newest` for an accepted write, and a 200 — HN re-rendering
    /// the form — for a refused one. A short pause stands in for the network,
    /// so in-flight states still show.
    private func sendWrite(_ request: URLRequest) async throws -> URLResponse {
        guard PostingMode.isDryRun else {
            return try await transport.data(for: request, kind: .write, endpoint: nil).1
        }

        let accepts = !PostingMode.simulatesFailure
        let path = request.url?.path() ?? "request"
        Logger.scraping.notice("Dry run: not sending \(path, privacy: .public), answering as \(accepts ? "accepted" : "refused", privacy: .public)")
        try await Task.sleep(for: .seconds(1))

        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: accepts ? 302 : 200,
                  httpVersion: nil,
                  headerFields: accepts ? ["Location": "newest"] : nil
              ) else {
            throw APIError.unexpectedResponse
        }
        return response
    }
}
