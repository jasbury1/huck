//
//  LoginView.swift
//  Huck
//
//  Created by James Asbury on 12/29/25.
//

import SwiftUI

/// Signs in to Hacker News, presented as a sheet wherever an action needs an
/// account. Laid out like the system's own sign-in sheets: a grouped form,
/// Cancel and Sign In in the navigation bar, and the reason for a failure
/// beneath the fields it concerns.
struct LoginView: View {
    private enum Field {
        case username
        case password
    }

    @State private var username = ""
    @State private var password = ""
    /// Whether a sign-in request is in flight. Swaps Sign In for a spinner and
    /// locks the form, so a second tap can't send a second request.
    @State private var isSigningIn = false
    /// Why the last attempt failed, or `nil` if there hasn't been one. Taken
    /// from the error rather than assumed, since a rejected password and Hacker
    /// News' captcha wall call for different advice.
    @State private var failureMessage: String?
    /// Bumped on each failure, so the failure haptic fires even when the
    /// message repeats.
    @State private var failureCount = 0

    @FocusState private var focus: Field?

    /// Signing in updates the shared session, which is observable — so every view
    /// that reads it re-evaluates on its own, and the presenter dismisses this
    /// sheet when it sees an account. There is no completion to report.
    @Environment(UserSession.self) private var session
    @Environment(\.dismiss) private var dismiss

    /// Hacker News usernames can't contain spaces, so stray whitespace — easy to
    /// pick up from autofill or a paste — is never meant.
    private var trimmedUsername: String {
        username.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSignIn: Bool {
        !trimmedUsername.isEmpty && !password.isEmpty && !isSigningIn
    }

    var body: some View {
        NavigationStack {
            Form {
                // Every section takes the theme's row color.
                Group {
                    Section {
                        TextField("Username", text: $username)
                            .textContentType(.username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .submitLabel(.next)
                            .focused($focus, equals: .username)
                            .onSubmit { focus = .password }
                        SecureField("Password", text: $password)
                            .textContentType(.password)
                            .submitLabel(.go)
                            .focused($focus, equals: .password)
                            .onSubmit(signIn)
                    } header: {
                        Text("Hacker News Account")
                    } footer: {
                        if let failureMessage {
                            Label(failureMessage, systemImage: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                                .transition(.opacity)
                        } else {
                            Text("Sign in to vote, comment, and post. Your password goes only to Hacker News; Huck never keeps it.")
                        }
                    }
                    .disabled(isSigningIn)

                    Section {
                        Link("Forgot Password?", destination: HackerNewsLinks.forgotPassword)
                        Link("Create an Account", destination: HackerNewsLinks.createAccount)
                    } footer: {
                        Text("These open news.ycombinator.com in Safari.")
                    }
                    // Links are content, so they take the theme's accent.
                    .themeTint()
                    .disabled(isSigningIn)
                }
                .themedRowBackground()
            }
            .themedScreenBackground(grouped: true)
            .navigationTitle("Sign In")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                        .disabled(isSigningIn)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSigningIn {
                        ProgressView()
                            .accessibilityLabel("Signing In")
                    } else {
                        Button("Sign In", action: signIn)
                            .disabled(!canSignIn)
                    }
                }
            }
            .animation(.default, value: failureMessage)
            .sensoryFeedback(.error, trigger: failureCount)
            .onAppear { focus = .username }
        }
        // Dismissing mid-request would hide whether it worked.
        .interactiveDismissDisabled(isSigningIn)
    }

    private func signIn() {
        guard canSignIn else { return }
        isSigningIn = true
        failureMessage = nil
        focus = nil
        Task {
            defer { isSigningIn = false }
            do {
                // Success needs no handling here: the session updates, and the
                // presenter dismisses this sheet when it sees an account.
                try await session.signIn(username: trimmedUsername, password: password)
            } catch {
                guard !error.isCancellation else { return }
                failureMessage = error.readerMessage
                failureCount += 1
                // Only a rejected password means the password is the problem;
                // otherwise keep it, so retrying is one tap.
                if (error as? APIError) == .loginFailed {
                    password = ""
                    focus = .password
                }
            }
        }
    }
}

/// Pages on Hacker News for what only the site itself can do.
private enum HackerNewsLinks {
    static let createAccount = URL(string: "https://news.ycombinator.com/login?goto=news")!
    static let forgotPassword = URL(string: "https://news.ycombinator.com/forgot")!
}

#Preview {
    LoginView()
        .environment(UserSession())
}
