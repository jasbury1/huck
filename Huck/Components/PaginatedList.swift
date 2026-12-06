//
//  PaginatedList.swift
//  Huck
//
//  Created by James Asbury on 8/23/26.
//

import SwiftUI

/// Renders a `PaginatedFeed` as a lazy, infinitely-scrolling list: one caller-
/// supplied row per item, a divider between them, and a trailing spinner that
/// loads the next page as it comes into view. Pairs with `PaginatedFeed` to
/// remove the duplicated list-plumbing that each activity tab used to repeat.
struct PaginatedList<Element: Identifiable, Row: View>: View where Element.ID: Sendable {
    @Environment(\.hackerNews) private var api
    /// The feed to render. Owned (as `@State`) by the parent; read here so
    /// SwiftUI observes its `items`/`hasMore` and refreshes as pages arrive.
    let feed: PaginatedFeed<Element>
    /// Shown above the feed's items: ones that exist but that the feed's
    /// source doesn't have yet, such as a comment just posted.
    let leading: [Element]
    /// Shown once the feed has finished loading with no items.
    let emptyState: EmptyFeedView
    let row: (Element) -> Row

    /// What couldn't load, should the first page fail: "Couldn't Load Comments".
    let failureTitle: LocalizedStringKey

    init(
        feed: PaginatedFeed<Element>,
        leading: [Element] = [],
        emptyState: EmptyFeedView,
        failureTitle: LocalizedStringKey = "Couldn't Load Results",
        @ViewBuilder row: @escaping (Element) -> Row
    ) {
        self.feed = feed
        self.leading = leading
        self.emptyState = emptyState
        self.failureTitle = failureTitle
        self.row = row
    }

    var body: some View {
        if feed.isEmpty, leading.isEmpty {
            emptyState
        } else if feed.items.isEmpty, leading.isEmpty, let error = feed.loadError {
            LoadFailureView(title: failureTitle, error: error) {
                await feed.loadMore(using: api)
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(leading + feed.items) { element in
                    // One view per item, divider included, so each item is a
                    // single scroll target.
                    VStack(spacing: 0) {
                        row(element)
                        Divider()
                    }
                    .reportsListRowFrame(id: element.id)
                }
                PagingFooter(hasMore: feed.hasMore, error: feed.loadError) {
                    await feed.loadMore(using: api)
                }
            }
            // The items are what a scroll position can be restored to.
            .scrollTargetLayout()
        }
    }
}
