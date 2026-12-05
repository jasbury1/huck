//
//  LikedView.swift
//  Huck
//
//  Created by James Asbury on 8/30/26.
//

import SwiftUI

/// The logged-in user's liked (upvoted) stories. HN exposes the `/upvoted` list
/// only to its owner, so — unlike `FavoritesView` — this takes no username and is
/// always the current user's own likes.
struct LikedView: View {
    @Binding var path: NavigationPath

    @Environment(InteractionStore.self) private var interactionStore
    @Environment(UserSession.self) private var session

    /// The current user's liked stories, paged in and prefetched by `StoryFeed`.
    /// Built on appear rather than in `init` because the feed reconciles through
    /// `InteractionStore`, which is only reachable from the environment once the
    /// view is on screen. Kept as a single instance thereafter.
    @State private var liked: StoryFeed?

    /// The same user's upvoted comments, built alongside `liked` and for the
    /// same reason — it reconciles through `InteractionStore` too.
    @State private var likedComments: PaginatedFeed<UserComment>?

    var body: some View {
        Group {
            if let liked, let likedComments {
                TabableContentView(
                    title: "Your likes",
                    postsFeed: liked,
                    postsEmptyState: EmptyFeedView(
                        title: "No Liked Posts",
                        systemImage: "arrow.up",
                        description: "Stories you like will show up here."
                    ),
                    commentsFeed: likedComments,
                    commentsEmptyState: EmptyFeedView(
                        title: "No Liked Comments",
                        systemImage: "bubble.left.and.bubble.right",
                        description: "Comments you like will show up here."
                    ),
                    path: $path
                )
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task {
            // Signed out there is no `/upvoted` list to show, so the feed stays
            // unbuilt and the spinner holds — this screen is only reachable from
            // the signed-in profile.
            guard let username = session.username else { return }
            liked = liked ?? .liked(username: username, in: interactionStore)
            likedComments = likedComments ?? .likedComments(username: username, in: interactionStore)
        }
    }
}

#Preview {
    let session = UserSession()
    NavigationStack {
        LikedView(path: .constant(NavigationPath()))
    }
    .environment(session)
    .environment(InteractionStore(session: session))
    .environment(BlockedUsersStore())
    .environment(RecentlyViewedStore(session: session))
}
