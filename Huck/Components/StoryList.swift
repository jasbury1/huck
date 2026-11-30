//
//  StoryList.swift
//  Huck
//
//  Created by James Asbury on 8/23/26.
//

import SwiftUI

/// Renders a `StoryFeed` as a lazy, infinitely-scrolling column of story cells.
/// As each row appears it warms the details of the rows just below it, and a
/// trailing spinner pages in more as it scrolls into view. A failed load shows
/// in place of the list, or at its foot, with a way to try again. A `LazyVStack` (not
/// a `List`) so it drops into custom scroll containers such as `UserView`'s
/// collapsing-header pager.
struct StoryList: View {
    @Environment(\.hackerNews) private var api
    /// The feed to render. Owned (as `@State`) by the parent; read here so
    /// SwiftUI observes its `stories`/`hasMore` and refreshes as pages arrive.
    let feed: StoryFeed
    @Binding var path: NavigationPath
    /// Shown once the feed has finished loading with no stories.
    let emptyState: EmptyFeedView
    /// What couldn't load, should the first page fail.
    var failureTitle: LocalizedStringKey = "Couldn't Load Stories"

    var body: some View {
        if feed.isEmpty {
            emptyState
        } else if let error = feed.firstPageError {
            LoadFailureView(title: failureTitle, error: error) {
                await feed.loadMore(using: api)
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(feed.stories) { story in
                    // One view per story, divider included, so each story is a
                    // single scroll target.
                    VStack(spacing: 0) {
                        StoryCellView(model: story, path: $path)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            // Warm the window of stories below this row before they scroll in.
                            .onAppear {
                                Task { await feed.prefetchAhead(after: story.id, using: api) }
                            }
                        Divider()
                    }
                    .reportsListRowFrame(id: story.id)
                }
                PagingFooter(hasMore: feed.hasMore, error: feed.loadError) {
                    await feed.loadMore(using: api)
                }
            }
            // The stories are what a scroll position can be restored to.
            .scrollTargetLayout()
        }
    }
}
