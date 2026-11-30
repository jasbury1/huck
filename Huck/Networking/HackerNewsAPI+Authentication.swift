//
//  HackerNewsAPI+Authentication.swift
//  Huck
//
//  Created by James Asbury on 12/26/25.
//

import Foundation
import OSLog

/// Signing in and out of Hacker News, and whether there's a session to act with.
extension HackerNewsAPI {
    // MARK: - Authentication

    func login(username: String, password: String) async throws {
        var loginError: Error?
        try await requestLoginCookie(username: username, password: password) { result in
            switch result {
            case let .success(token):
                Logger.auth.notice("Signed in; session expires \(token.expiresDate?.formatted() ?? "never", privacy: .public)")
                HTTPCookieStorage.shared.setCookies(
                    [token],
                    for: Self.baseUri,
                    mainDocumentURL: nil
                )
            case let .failure(error):
                loginError = error
            }
        }
        if let loginError {
            throw loginError
        }
    }

    /// Whether a credential exists to send at all. This layer asks the cookie jar
    /// directly rather than `UserSession`: the cookie *is* the credential, and
    /// keeping the check here means the API stays usable from any isolation
    /// context. Who is signed in — as opposed to whether anyone is — is the
    /// session's business, and reaches this layer as a `username` parameter.
    static var hasAuthCookie: Bool {
        readCookie(forURL: baseUri).contains { $0.name == "user" }
    }

    /// Throws `APIError.notLoggedIn` unless there's a credential to send. Every
    /// write starts here, so this is where a session that lapsed underneath the
    /// app — the UI still showing someone signed in — becomes visible in the log.
    static func requireAuthCookie(function: StaticString = #function) throws {
        guard hasAuthCookie else {
            Logger.auth.warning("\(function, privacy: .public) attempted without a session cookie")
            throw APIError.notLoggedIn
        }
    }

    func logout(username: String) {
        let cookies = readCookie(forURL: Self.baseUri)
            .filter { $0.name == "user" && $0.value.contains(username) }
        Logger.auth.notice("Signed out; removing \(cookies.count, privacy: .public) session cookie(s)")
        for cookie in cookies {
            HTTPCookieStorage.shared.deleteCookie(cookie)
        }
    }

    /// Hacker News only evaluates credentials that arrive in a form POST body —
    /// a GET with `?acct=…&pw=…` is ignored and simply re-renders the login
    /// form, which reads as a rejected password. `FormBody` handles the strict
    /// percent-encoding a password demands.
    private static func loginFormBody(username: String, password: String) -> Data {
        FormBody.encoded([
            (name: "acct", value: username),
            (name: "pw", value: password),
            (name: "goto", value: "news"),
        ])
    }

    /// Hacker News serves its reCAPTCHA challenge instead of checking the
    /// password when the login POST doesn't look like it came from a browser —
    /// the app's own descriptive User-Agent is enough to trigger it. This is
    /// only sent on the login request; the scraping requests in `NewsYCService`
    /// keep identifying themselves as Huck.
    private static let loginUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private func requestLoginCookie(username: String, password: String, cookieHandler: @escaping CookieHandler) async throws {
        var request = URLRequest(url: URL(string: "login", relativeTo: Self.baseUri)!)
        request.httpMethod = "POST"
        request.httpBody = Self.loginFormBody(username: username, password: password)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue(Self.loginUserAgent, forHTTPHeaderField: "User-Agent")

        // The redirect must stay blocked: a successful login is a 302 carrying
        // the `user` cookie, and following it would drop the `Set-Cookie` header
        // we're here for (the session deliberately doesn't store cookies itself).
        let (data, response) = try await transport.data(for: request, kind: .login, endpoint: nil)
        let headerFields = response.allHeaderFields.reduce(into: [String: String]()) { fields, entry in
            if let name = entry.key as? String, let value = entry.value as? String {
                fields[name] = value
            }
        }
        let cookies = HTTPCookie.cookies(withResponseHeaderFields: headerFields, for: Self.baseUri)
        if let token = cookies.first(where: { $0.name == "user" }) {
            cookieHandler(.success(token))
        } else {
            // No cookie means a rejected password ("Bad login"), the captcha
            // wall, or Hacker News not serving us at all (an outage, or its rate
            // limiter). Each needs different advice, so tell them apart — above
            // all, never blame the password for a server error.
            let body = String(data: data, encoding: .utf8) ?? ""
            let error: APIError = if body.contains("Validation required") {
                .loginValidationRequired
            } else if !(200..<400).contains(response.statusCode)
                || body.contains("not able to serve your requests") {
                .serviceUnavailable
            } else {
                .loginFailed
            }
            Logger.auth.error("Sign-in failed: \(String(describing: error), privacy: .public) (status \(response.statusCode, privacy: .public))")
            cookieHandler(.failure(error))
        }
    }
}
