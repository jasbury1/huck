//
//  StoryFeedView.swift
//  Huck
//
//  Created by James Asbury on 12/24/25.
//

import LinkPresentation
import SwiftUI
import UniformTypeIdentifiers

struct StoryFeedView: View {
    @Environment(\.hackerNews) private var api
    @State private var feedKind: FeedKind
    @State private var feed: StoryFeed

    /// Whether the first page has been loaded. Guards the load `.task`, which
    /// SwiftUI also re-runs when the view reappears after navigating back — a
    /// reappear must leave the feed (and its scroll position) untouched. Filter
    /// changes are handled separately by `.onChange`, which doesn't fire on reappear.
    @State private var hasLoaded = false

    /// Backing text for the search field revealed by pulling the feed down.
    @State private var searchText = ""

    @Environment(\.composeNewPost) private var composeNewPost
    @Environment(\.openThread) private var openThread
    @Environment(\.markTabReselectStop) private var markTabReselectStop

    /// The filters turned on from the options menu, shared by every feed.
    @AppStorage(FeedSettings.filtersKey) private var filters = FeedFilters()

    /// Per-user recently-viewed record. "Mark Read" records a story here so its
    /// title greys in the feed, the same treatment an opened story gets.
    @Environment(RecentlyViewedStore.self) private var recentlyViewedStore

    /// Reconciles upvote/favorite state on pull-to-refresh.
    @Environment(InteractionSync.self) private var interactionSync

    /// Keeps the reader's hidden stories, which the feed's filters leave out.
    /// Hiding is kept on the device, so it needs no account.
    @Environment(InteractionStore.self) private var interactionStore

    /// The users the reader has blocked, whose stories the feed leaves out.
    @Environment(BlockedUsersStore.self) private var blockedUsers

    /// What the banner over the bottom of the feed is reporting: a story just
    /// hidden, offered back for a few seconds — hiding is a swipe away, and
    /// there's nowhere else to undo it — or a refresh that didn't go through.
    @State private var banner: StatusBannerItem?

    @Binding var path: NavigationPath

    init(feedKind: FeedKind, path: Binding<NavigationPath>) {
        _feedKind = State(initialValue: feedKind)
        _path = path
        _feed = State(initialValue: .topStories(kind: feedKind))
    }

    var body: some View {
        List {
            // Rows leave the theme's background showing through.
            Group {
                ForEach(feed.visibleStories) { story in
                    FeedStoryRow(story: story, path: $path) {
                        hide(story)
                    } onAppear: {
                        // As each row appears, warm the details and thumbnails of the
                        // rows just below it so they are ready before they scroll in.
                        Task { await feed.prefetchAhead(after: story.id, using: api) }
                    } onAuthorKnown: { author in
                        feed.noteAuthor(author, of: story.id)
                    }
                }
            }
            .themedRowBackground(grouped: false)
        }
        .listStyle(.plain)
        .themedScreenBackground()
        // Re-taps of the tab come back to this feed, never past it, and then
        // scroll it to its first story.
        .scrollsToTopOnRequest(feed.visibleStories.first?.id)
        .onAppear { markTabReselectStop(depth: path.count) }
        // The reader's filters have hidden everything loaded. Said plainly, with
        // the way back, rather than left as a blank screen.
        .overlay {
            if let error = feed.firstPageError {
                LoadFailureView(title: "Couldn't Load Stories", error: error) {
                    await feed.reload(using: api)
                    applyFilters()
                }
            } else if feed.isLoadingFirstPage {
                ProgressView()
            } else if feed.isFilteredEmpty {
                VStack(spacing: 16) {
                    EmptyFeedView(
                        title: "All Caught Up",
                        systemImage: "checkmark.circle",
                        description: "Your filters are hiding every story here."
                    )
                    Button("Show All Stories") {
                        filters = FeedFilters()
                    }
                    .themeTint()
                }
                .frame(maxHeight: .infinity, alignment: .top)
            } else if feed.isSearchEmpty {
                ContentUnavailableView.search(text: feed.searchText)
            } else if feed.isSearching, feed.visibleStories.isEmpty {
                // First search of this feed, while its titles are gathered.
                ProgressView()
            }
        }
        .statusBanner($banner)
        // Coming back to a feed between threads is the natural pause to ask.
        .requestsReviewWhenDue()
        // The one route by which hiding reaches the list — a swipe, an undo, or
        // switching accounts — so they can't disagree.
        .onChange(of: interactionStore.hiddenIDs) { _, hiddenIDs in
            withAnimation { feed.updateHiddenIDs(hiddenIDs) }
        }
        // Likewise for blocking, from a story's menu or Settings.
        .onChange(of: blockedUsers.usernames) { _, usernames in
            withAnimation { feed.updateBlockedUsernames(usernames) }
        }
        // A small pull-down reveals the search field (it stays hidden while
        // scrolled, per the drawer's automatic display mode); pulling further
        // triggers the refresh below.
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .automatic),
            prompt: "Search \(feedKind.searchName)"
        )
        // Matches titles among the feed's own stories — a quick filter, not
        // the Search tab's query of all of Hacker News. Re-run per keystroke;
        // after the first, matching is local and instant.
        .task(id: searchText) {
            await feed.search(searchText, using: api)
        }
        // Pull-to-refresh re-fetches the current feed kind's story ids, and takes the
        // opportunity to reconcile upvote/favorite state so the arrows and hearts
        // on the refreshed rows reflect anything done outside the app.
        .refreshableToCompletion {
            async let reload: Void = refreshFeed()
            async let interactions: Void = interactionSync.refresh()
            _ = await (reload, interactions)
        }
        .task {
            // First-page load only. `.task` also re-runs when the view reappears
            // after navigating back, so the guard keeps that from reloading — the
            // feed and its scroll position survive the round trip.
            guard !hasLoaded else { return }
            hasLoaded = true
            applyFilters()
            await feed.loadMore(using: api)
        }
        .onChange(of: feedKind) {
            // A real kind change swaps in a fresh feed (a different id source)
            // and pages it in. Unlike `.task`, `.onChange` never fires on reappear.
            feed = .topStories(kind: feedKind)
            applyFilters()
            // Carries an in-progress search over to the new kind's stories.
            Task {
                await feed.search(searchText, using: api)
                await feed.loadMore(using: api)
            }
        }
        .onChange(of: filters) {
            withAnimation { applyFilters() }
        }
        .toolbarOverflowMenu {
            Group {
                Button("New Post", systemImage: "square.and.pencil") {
                    composeNewPost { openThread(.textStory(id: $0), from: $path) }
                }
                Section {
                    ForEach(FeedFilter.toggleable) { filter in
                        Toggle(isOn: isOn(filter)) {
                            Label(filter.title, systemImage: filter.systemImage)
                        }
                    }
                }
            }
            // Icons match their text, not the app's orange tint.
            .tint(.primary)
        }
        .navigationTitle(feedKind.displayName())
        // Says when filters are narrowing the feed, so missing stories are
        // never a mystery.
        .navigationSubtitle(filters.activeDescription.map { Text($0) } ?? Text(verbatim: ""))
        .navigationBarTitleDisplayMode(.inline)
        .toolbarTitleMenu {
            Group {
                Button("Top", systemImage: "arrow.up") {
                    feedKind = .topStories
                }
                Button("Best", systemImage: "trophy") {
                    feedKind = .bestStories
                }
                Button("New", systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90") {
                    feedKind = .newStories
                }
                Divider()
                Button("Ask Hacker News", systemImage: "questionmark.bubble") {
                    feedKind = .askStories
                }
                Button("Show Hacker News", systemImage: "eye") {
                    feedKind = .showStories
                }
                Button("Job Listings", systemImage: "briefcase") {
                    feedKind = .jobStories
                }
            }
            // Icons match their text, not the app's orange tint.
            .tint(.primary)
        }
    }

    /// Pull-to-refresh. The feed's id list is cached for a couple of minutes
    /// so opening it is instant; a pull is an explicit ask for the current
    /// ranking, so it fetches a fresh list first, which the reload then reads.
    private func refreshFeed() async {
        // With stories on screen they stay, and the banner says they weren't
        // refreshed. With none, the feed's own read below fails too, and the
        // feed shows the failure in their place.
        do {
            _ = try await api.refreshStoryIds(kind: feedKind)
            try await feed.refresh(using: api)
        } catch {
            if feed.stories.isEmpty {
                await feed.reload(using: api)
            } else if !error.isCancellation {
                banner = .refreshFailed(error)
            }
        }
        // A refresh is when stories read since the last one drop out.
        withAnimation { applyFilters() }
    }

    /// Hands the feed the reader's filters, with a fresh snapshot of which
    /// stories they've read and hidden, and whom they've blocked.
    private func applyFilters() {
        feed.applyFilters(
            filters,
            context: FeedFilterContext(
                recentlyViewed: recentlyViewedStore,
                interactions: interactionStore,
                blockedUsers: blockedUsers
            )
        )
    }

    /// Hides a story from the reader's feeds, offering it back for a moment.
    private func hide(_ story: StoryModel) {
        interactionStore.setHidden(true, for: story.id)
        banner = StatusBannerItem(
            title: String(localized: "Story Hidden"),
            systemImage: "eye.slash",
            actionTitle: "Undo"
        ) {
            interactionStore.setHidden(false, for: story.id)
        }
    }

    /// A menu toggle's binding for one filter.
    private func isOn(_ filter: FeedFilter) -> Binding<Bool> {
        Binding {
            filters.contains(filter)
        } set: { isOn in
            filters.set(filter, isOn: isOn)
        }
    }
}

/// One story in a feed, with its swipe actions and long-press menu.
///
/// Always exactly one row: a row that could be nothing makes the list evaluate
/// every row, on screen or not, to count them. So a blocked author's story is
/// left out by the feed instead. The row reports the author once the story's
/// details arrive (`onAuthorKnown`), and the feed changes only if they're
/// blocked. A story loading therefore redraws its own row, not the feed.
private struct FeedStoryRow: View {
    let story: StoryModel
    @Binding var path: NavigationPath
    let hide: () -> Void
    let onAppear: () -> Void
    let onAuthorKnown: (String) -> Void

    @Environment(\.upvote) private var upvote
    @Environment(\.favorite) private var favorite
    @Environment(RecentlyViewedStore.self) private var recentlyViewedStore

    var body: some View {
        StoryCellView(model: story, path: $path)
            .onAppear(perform: onAppear)
            // An author not yet known can't be blocked; the row shows until
            // they arrive.
            .onChange(of: story.by, initial: true) { _, author in
                if !author.isEmpty { onAuthorKnown(author) }
            }
            // Trailing swipe hides or marks the story read; a full swipe
            // hides it. Hide is listed first so it's the full-swipe
            // action.
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                Button(action: hide) {
                    Label("Hide", systemImage: "eye.slash")
                }
                .tint(.gray)
                Button {
                    // Toggle read state: recording greys the title (as an
                    // opened story does); removing it marks the story unread.
                    if recentlyViewedStore.hasViewed(story.id) {
                        recentlyViewedStore.removeView(story.id)
                    } else {
                        recentlyViewedStore.recordView(story.id)
                    }
                } label: {
                    let isRead = recentlyViewedStore.hasViewed(story.id)
                    Label(
                        isRead ? "Mark Unread" : "Mark Read",
                        systemImage: isRead ? "circle" : "checkmark.circle"
                    )
                }
                .tint(.indigo)
            }
            // Leading swipe exposes Upvote and Favorite, matching the
            // comment rows' leading Upvote. Upvote is listed first so a
            // full swipe triggers it.
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                Button {
                    upvote(story)
                } label: {
                    Label("Upvote", systemImage: "arrow.up")
                }
                .tint(.orange)
                Button {
                    favorite(story)
                } label: {
                    Label("Favorite", systemImage: "heart")
                }
                .tint(.red)
            }
            // Long-press shows the same options as the story's toolbar
            // ellipsis, plus Hide — the swipe's action, for anyone who
            // reaches for the menu instead. Hide is the feed's own, so
            // it's added here rather than to the shared options.
            .contextMenu {
                Group {
                    StoryOptions(story: story)
                    Section {
                        Button("Hide", systemImage: "eye.slash", action: hide)
                    }
                }
                // Icons match their text, not the app's orange tint.
                .tint(.primary)
            }
    }
}
