//
//  StoryActions.swift
//  Huck
//
//  Created by James Asbury on 8/16/26.
//

import SwiftUI

/// Requests an upvote toggle for a story. Injected into the environment by
/// `storyActionsEnabled()` and called from any story view's arrow, so the login
/// gate and the dispatch to `InteractionStore` live in one place, not at each site.
struct UpvoteAction {
    let handler: (StoryModel) -> Void
    func callAsFunction(_ story: StoryModel) { handler(story) }
}

/// Requests an upvote toggle for a comment. Takes an item id rather than a
/// model because the two kinds of comment row hold different types — a thread's
/// `Comment` and a standalone `UserComment` — and the id is all a vote needs.
struct UpvoteCommentAction {
    let handler: (Int) -> Void
    func callAsFunction(id: Int) { handler(id) }
}

/// Requests a favorite toggle for a story. The favorites counterpart to
/// `UpvoteAction`, sharing the same login gate.
struct FavoriteAction {
    let handler: (StoryModel) -> Void
    func callAsFunction(_ story: StoryModel) { handler(story) }
}

/// Requests a favorite toggle for a comment. The favorites counterpart to
/// `UpvoteCommentAction`, taking an id for the same reason.
struct FavoriteCommentAction {
    let handler: (Int) -> Void
    func callAsFunction(id: Int) { handler(id) }
}

/// Presents the collection picker for a story. Collections belong to the
/// device, not an HN account, so there's no login gate. The sheet is owned by
/// `storyActionsEnabled()`
/// rather than the caller because the usual caller is a menu row, and a menu
/// is gone by the time a sheet attached to it would present.
struct AddToCollectionAction {
    let handler: (StoryModel) -> Void
    func callAsFunction(_ story: StoryModel) { handler(story) }
}

/// Opens the new-post page, behind the login gate. Owned by
/// `storyActionsEnabled()` for the same reason as `AddToCollectionAction`:
/// it's offered from menus, which are gone by the time a presentation attached
/// to them would appear — and it keeps the home screen's compose button and the
/// feeds' menus opening the one page.
///
/// `openPost` is handed the id of the post once it's published, so the caller
/// can open it in its own navigation stack.
struct ComposeNewPostAction {
    let handler: (_ openPost: @escaping (Int) -> Void) -> Void
    func callAsFunction(openPost: @escaping (Int) -> Void) { handler(openPost) }
}

/// Runs a closure only when signed in, otherwise presenting the login screen —
/// the same gate as upvote/favorite, exposed for actions that aren't tied to a
/// single story (e.g. voting in a poll). The default runs the closure
/// immediately, so it degrades gracefully outside a `storyActionsEnabled` subtree.
struct RequireLoginAction {
    let handler: (@escaping () -> Void) -> Void
    func callAsFunction(_ action: @escaping () -> Void) { handler(action) }
}

extension EnvironmentValues {
    @Entry var upvote = UpvoteAction { _ in }
    @Entry var upvoteComment = UpvoteCommentAction { _ in }
    @Entry var favorite = FavoriteAction { _ in }
    @Entry var favoriteComment = FavoriteCommentAction { _ in }
    @Entry var addToCollection = AddToCollectionAction { _ in }
    @Entry var composeNewPost = ComposeNewPostAction { _ in }
    @Entry var requireLogin = RequireLoginAction { $0() }
}

/// Wires the story action environment values for its subtree: logged-in taps toggle
/// the upvote/favorite through the shared `InteractionStore`; logged-out taps present
/// the login screen, and a successful login reloads the store for the now-current
/// user. One login gate is shared by both actions.
private struct StoryActionsModifier: ViewModifier {
    @Environment(InteractionStore.self) private var store
    @Environment(UserSession.self) private var session
    @State private var isPresentingLogin = false
    /// The story whose collection picker is showing, if any.
    @State private var collectionStory: StoryModel?
    @State private var isComposingPost = false
    /// A vote or favorite Hacker News didn't accept, for the alert that says so.
    @State private var failure: ActionFailure?
    /// Where the post being composed opens once published, from whoever asked
    /// for it.
    @State private var openPost: (Int) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .environment(\.upvote, UpvoteAction { story in
                let title: LocalizedStringResource = store.interaction(for: story.id).isUpvoted
                    ? "Couldn't Remove Upvote" : "Couldn't Upvote"
                perform(failureTitle: title) { try await store.toggleUpvote(story) }
            })
            .environment(\.upvoteComment, UpvoteCommentAction { id in
                let title: LocalizedStringResource = store.isCommentUpvoted(id)
                    ? "Couldn't Remove Upvote" : "Couldn't Upvote"
                perform(failureTitle: title) { try await store.toggleCommentUpvote(id: id) }
            })
            .environment(\.favorite, FavoriteAction { story in
                let title: LocalizedStringResource = store.interaction(for: story.id).isFavorited
                    ? "Couldn't Unfavorite" : "Couldn't Favorite"
                perform(failureTitle: title) { try await store.toggleFavorite(story) }
            })
            .environment(\.favoriteComment, FavoriteCommentAction { id in
                let title: LocalizedStringResource = store.isCommentFavorited(id)
                    ? "Couldn't Unfavorite" : "Couldn't Favorite"
                perform(failureTitle: title) { try await store.toggleCommentFavorite(id: id) }
            })
            .environment(\.addToCollection, AddToCollectionAction { story in
                collectionStory = story
            })
            .environment(\.composeNewPost, ComposeNewPostAction { open in
                requireLogin {
                    openPost = open
                    isComposingPost = true
                }
            })
            .environment(\.requireLogin, RequireLoginAction(handler: requireLogin))
            .sheet(isPresented: $isPresentingLogin) {
                LoginView()
            }
            .sheet(item: $collectionStory) { story in
                AddToCollectionView(story: story)
            }
            .fullScreenCover(isPresented: $isComposingPost) {
                SubmissionView(onPosted: openPost)
            }
            .alert(failure?.title ?? "", item: $failure) { failure in
                // A lapsed session is the one failure with a fix right here.
                if (failure.error as? APIError) == .notLoggedIn {
                    Button("Sign In") { isPresentingLogin = true }
                    Button("Cancel", role: .cancel) {}
                } else {
                    Button("OK", role: .cancel) {}
                }
            } message: { failure in
                Text(failure.error.readerMessage)
            }
            .sensoryFeedback(.error, trigger: failure?.id) { _, new in new != nil }
            // Signing in is what the sheet was for, so dismiss it once it has.
            // The per-user reload is not this modifier's job — it happens once,
            // at the root, for every way the account can change.
            .onChange(of: session.account) {
                if session.isSignedIn { isPresentingLogin = false }
            }
    }

    /// Runs `action` when signed in, or presents login when signed out.
    private func requireLogin(_ action: @escaping () -> Void) {
        if session.isSignedIn {
            action()
        } else {
            isPresentingLogin = true
        }
    }

    /// Runs a store action when signed in, or routes to login when signed out.
    /// The store has already rolled the change back if it fails; this tells
    /// the reader, under `failureTitle`.
    private func perform(
        failureTitle: LocalizedStringResource,
        _ action: @escaping () async throws -> Void
    ) {
        guard session.isSignedIn else {
            isPresentingLogin = true
            return
        }
        Task {
            do {
                try await action()
            } catch {
                guard !error.isCancellation else { return }
                // A session that lapsed underneath the app: re-read it, so the
                // app stops showing the reader as signed in.
                if (error as? APIError) == .notLoggedIn { session.refresh() }
                failure = ActionFailure(title: failureTitle, error: error)
            }
        }
    }
}

/// An action Hacker News didn't accept: what it was, and why.
private struct ActionFailure: Identifiable {
    let id = UUID()
    /// What failed, as the alert's title: "Couldn't Upvote".
    let title: LocalizedStringResource
    let error: any Error
}

extension View {
    /// Enables `@Environment(\.upvote)`, `@Environment(\.favorite)`, their
    /// comment counterparts,
    /// `@Environment(\.addToCollection)`, `@Environment(\.composeNewPost)`,
    /// `@Environment(\.requireLogin)`, `@Environment(\.flag)`,
    /// `@Environment(\.blockUser)`, `@Environment(\.selectText)`, and (in
    /// debug builds) `@Environment(\.showMetadata)` for
    /// this view's subtree, routing taps through
    /// the interaction store and presenting login when signed out. Apply it once
    /// per navigation stack, above the story views that show these actions.
    func storyActionsEnabled() -> some View {
        // Moderation sits inside, so it reads the login gate set outside it.
        modifier(ModerationModifier())
            .modifier(StoryActionsModifier())
            .commentTextSelectionEnabled()
            .metadataInspectionEnabled()
    }
}
