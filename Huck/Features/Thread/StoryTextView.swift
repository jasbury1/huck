//
//  StoryTextView.swift
//  Huck
//
//  Created by James Asbury on 12/25/25.
//

import SwiftUI
import UIKit

struct StoryTextView: View {
    @Environment(\.hackerNews) private var api
    let storyId: Int

    @State private var storyData: StoryModel
    @State private var commentFetcher: CommentFetcher
    @Binding var path: NavigationPath

    /// Opens the linked page in the standardized in-app Safari browser.
    @Environment(\.openInAppBrowser) private var openInAppBrowser

    /// Shared interaction state (drives the upvote arrow's color) and the upvote
    /// action (handles the login gate and the vote toggle).
    @Environment(InteractionStore.self) private var interactionStore
    @Environment(\.upvote) private var upvote
    @Environment(\.favorite) private var favorite
    @Environment(\.upvoteComment) private var upvoteComment
    @Environment(\.favoriteComment) private var favoriteComment
    /// Gates commenting and replying, which need an account, behind the same
    /// login sheet the story actions use.
    @Environment(\.requireLogin) private var requireLogin

    /// Names the author of a comment posted from here.
    @Environment(UserSession.self) private var session

    /// The comments the reader has posted, which the thread shows until the
    /// APIs have caught up with them.
    @Environment(PostedCommentStore.self) private var postedComments

    /// The users the reader has blocked, whose comments the thread leaves out.
    @Environment(BlockedUsersStore.self) private var blockedUsers

    /// Records this story as recently viewed when its comments are opened — the
    /// single choke point for every route into a story's comments/text.
    @Environment(RecentlyViewedStore.self) private var recentlyViewedStore

    /// Whether new accounts' names are tinted. Off, their page isn't read.
    @AppStorage(ReadingSettings.highlightsNewUsersKey) private var highlightsNewUsers = true

    private var isUpvoted: Bool { interactionStore.interaction(for: storyId).isUpvoted }
    private var isFavorited: Bool { interactionStore.interaction(for: storyId).isFavorited }

    /// The fetched score plus any optimistic vote adjustment from the shared store,
    /// so this view stays in sync with the story's feed row.
    private var displayedScore: Int { storyData.score + interactionStore.scoreDelta(for: storyId) }

    /// Height of the large in-content title and how far the list has scrolled,
    /// used to fade the small nav-bar title in as the large one scrolls off.
    @State private var titleHeight: CGFloat = 0
    @State private var scrollOffset: CGFloat = 0

    /// The comment being written here. The Reply swipe action sets what it
    /// answers, and the toolbar's compose button opens it.
    @State private var draft = CommentDraft()

    /// The edge the system puts toolbar items on when it gathers them into a
    /// vertical bar — an iPhone Duo — or `nil` where it doesn't.
    @Environment(\.toolbarVerticalEdge) private var toolbarVerticalEdge

    /// Whether the compose button floats over the thread. Where there's a
    /// vertical bar it joins the thread's other buttons there instead, as a
    /// toolbar item, rather than floating as a second set of controls.
    private var floatsComposeButton: Bool { toolbarVerticalEdge == nil }

    /// The reader's comment awaiting confirmation of its deletion.
    @State private var deleteTarget: Comment?

    /// A pull-to-refresh that didn't go through, reported over the thread.
    @State private var banner: StatusBannerItem?

    /// A comment to bring into view as soon as the thread contains it.
    ///
    /// Comments stream in, so a request to scroll to one routinely arrives
    /// before the comment does — opening a story straight onto a comment is
    /// exactly that case. The request waits here until it can be honoured.
    @State private var pendingScrollTarget: Int?

    /// 0 while the large title is fully visible, 1 once it has scrolled off.
    private var titleCollapseProgress: CGFloat {
        titleHeight > 0 ? min(max(scrollOffset / titleHeight, 0), 1) : 0
    }

    /// `scrollTo` names a comment to open the story onto, brought into view once
    /// the thread carrying it has loaded.
    init(storyId: Int, path: Binding<NavigationPath>, scrollTo commentID: Int? = nil) {
        self.storyId = storyId
        storyData = StoryModel.model(for: storyId)
        commentFetcher = CommentFetcher(id: storyId)
        _path = path
        _pendingScrollTarget = State(initialValue: commentID)
    }

    var body: some View {
        // The reader wraps the whole view rather than just the scroll view, so
        // that the composer overlay and each comment's own menu can all reach
        // the same proxy.
        ScrollViewReader { proxy in
            content(scrollProxy: proxy)
                .themedScreenBackground()
        }
    }

    private func content(scrollProxy: ScrollViewProxy) -> some View {
        ScrollView {
            // A plain LazyVStack (rather than a List) gives us direct control of
            // the layout, so collapsing a comment folds smoothly: the collapsed
            // row shrinks and its replies are removed while the username, sitting
            // at the top of its cell, stays anchored in place.
            LazyVStack(alignment: .leading, spacing: 0) {
                storyDetailSection
                Divider()
                Section {
                    ForEach(commentFetcher.visibleComments, id: \.id) { comment in
                        commentRow(comment, scrollProxy: scrollProxy)
                    }
                    commentsStatus
                }
            }
            // The scroll view stays full width, so it scrolls from anywhere;
            // only the thread inside it is held to a readable column.
            .readableContentWidth()
        }
        // Enables the row `swipeActions` above outside of a List (iOS 27+).
        .swipeActionsContainer()
        // Leaves room for the floating composer, so the last comment can scroll
        // clear of it instead of coming to rest underneath, close enough to read
        // but with its own controls unreachable. Nothing floats at rest when
        // the compose button is in the toolbar.
        .contentMargins(.bottom, floatsComposeButton ? CommentComposer.reservedHeight : 0)
        .navigationBarTitleDisplayMode(.inline)
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        } action: { _, offset in
            scrollOffset = offset
        }
        .toolbar { threadToolbar }
        // The same options as a feed row's long-press menu, in the system's
        // own overflow menu, so toolbar items the system overflows when space
        // runs short join them there rather than under a second ellipsis.
        .toolbarOverflowMenu {
            StoryOptions(story: storyData)
                // Icons match their text, not the app's orange tint.
                .tint(.primary)
        }
        // Liquid Glass compose control: the floating compose button in the
        // bottom-trailing corner at rest, where it floats, and the text box
        // once writing — across the whole split view when there is one.
        .commentComposer(
            draft: draft,
            storyTitle: storyData.title,
            floatsComposeButton: floatsComposeButton
        ) { text in
            try await post(text, scrollProxy: scrollProxy)
        }
        .confirmsCommentDeletion(of: $deleteTarget, delete: delete)
        // Pull-to-refresh re-reads the thread and the story itself (its score
        // and comment count) past the caches, which would otherwise serve
        // back what's already on screen.
        .refreshableToCompletion { await refresh() }
        .statusBanner($banner)
        // With nothing of the story to show, the failure takes the whole page.
        .overlay { failureOverlay }
        .task {
            recentlyViewedStore.recordView(storyId)
            ReviewPrompt.recordThreadRead()
            await load()
        }
        // Runs alongside the thread rather than after it, so the names tint in
        // as soon as the page is read without ever delaying the comments.
        // Re-runs when the setting or the account changes — HN only marks new
        // users for a signed-in reader, so signing in mid-thread fetches then.
        .task(id: highlightsNewUsers ? session.username : nil) {
            guard highlightsNewUsers else { return }
            await commentFetcher.fetchNewUsers(using: api)
        }
        // The thread streams in, so a comment we were asked to scroll to may
        // only just have arrived. Retry on every snapshot until it has.
        .onChange(of: commentFetcher.comments.count) {
            scrollToPendingTarget(using: scrollProxy)
        }
        // The reader's own comments, from the moment they're posted until the
        // thread's loads include them.
        .onChange(of: postedComments.comments(inStory: storyId), initial: true) { _, posted in
            commentFetcher.postedComments = posted
        }
        // Blocking someone from a comment's menu takes their comments out
        // straight away, as unblocking them in Settings brings them back.
        .onChange(of: blockedUsers.usernames, initial: true) { _, usernames in
            withAnimation(.easeInOut) { commentFetcher.blockedAuthors = usernames }
        }
    }
}

// MARK: - Loading

extension StoryTextView {
    /// Loads the story and its thread. Side by side: the thread doesn't need
    /// the story's details, and waiting on them — its thumbnail included —
    /// only held it up.
    private func load() async {
        async let story: Void = storyData.fetchData(using: api)
        async let thread: Void = commentFetcher.fetchComments(using: api)
        _ = await (story, thread)
    }

    /// Pull-to-refresh re-reads the thread and the story itself (its score
    /// and comment count) past the caches, which would otherwise serve back
    /// what's already on screen. A failure keeps the thread on screen, and
    /// the banner says it wasn't refreshed.
    private func refresh() async {
        await api.invalidateThread(for: storyId)
        async let story: Void = storyData.reloadData(using: api)
        do {
            try await commentFetcher.refreshComments(using: api)
        } catch {
            if !error.isCancellation { banner = .refreshFailed(error) }
        }
        await story
    }

    /// The page's failure, over everything, when there's nothing of the story
    /// to show: gone for good, or not loaded.
    @ViewBuilder
    private var failureOverlay: some View {
        if storyData.isUnavailable {
            ContentUnavailableView(
                "Story Unavailable",
                systemImage: "eye.slash",
                description: Text(APIError.notFound.readerMessage)
            )
            .background(.themeBackground)
        } else if !storyData.hasContent, commentFetcher.comments.isEmpty,
                  let error = storyData.loadError {
            LoadFailureView(title: "Couldn't Load Story", error: error) {
                await load()
            }
            .background(.themeBackground)
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var threadToolbar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            // The small nav-bar title fades in as the large one scrolls off,
            // matching the username on the user page. Sizing to the nav bar's
            // central region (rather than forcing full width) lets a long
            // title tail-truncate before it reaches the trailing buttons.
            Text(storyData.title)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.tail)
                .opacity(titleCollapseProgress)
        }
        // Where the compose button doesn't float — an iPhone Duo, whose
        // toolbar runs down the side — it sits with the thread's other
        // buttons, behind the same login gate as the floating one. Kept
        // out of the overflow for as long as there's room, as the thread's
        // most frequent action.
        if !floatsComposeButton {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    requireLogin { draft.isOpen = true }
                } label: {
                    Label("Add a Comment", systemImage: "bubble.and.pencil")
                }
            }
            .visibilityPriority(.high)
        }
    }

    // MARK: - Posting

    /// Posts the composer's comment, then shows it in the thread.
    private func post(_ text: String, scrollProxy: ScrollViewProxy) async throws {
        // Read the target before posting: a successful post closes the
        // composer, which clears it.
        let parent = draft.replyTarget
        // Hacker News treats a top-level comment and a reply as the
        // same thing posted against a different parent: the story
        // itself, or the comment being answered.
        // A comment the reader posted moments ago may still be having its
        // Hacker News id looked up. Throwing keeps the draft, so "try
        // again" is real advice.
        let parentId: Int
        if let parent {
            guard let resolved = await itemID(of: parent) else {
                throw APIError.unknownReplyTarget
            }
            parentId = resolved
        } else {
            parentId = storyId
        }
        try await api.postComment(
            parentId: parentId,
            storyId: storyId,
            text: text
        )
        // Recorded rather than re-reading the thread: the store hands it to
        // the thread, which shows it at once where the server will put it,
        // and to the profile. Then scroll to it — a reply lands at the end of
        // its parent's replies, which is often off screen, or folded away.
        let posted = postedComments.record(
            text: text,
            author: session.username ?? "",
            storyID: storyId,
            parentID: parentId,
            storyTitle: storyData.title
        )
        if let parent {
            commentFetcher.expand(parent)
        }
        scroll(to: posted.id, using: scrollProxy)
    }

    // MARK: - Comment rows

    /// One comment in the thread, with its swipe actions: upvote, favorite
    /// and reply leading, collapse trailing. Collapsed, its controls are off and a tap
    /// anywhere on it opens the thread again.
    private func commentRow(_ comment: Comment, scrollProxy: ScrollViewProxy) -> some View {
        let collapsed = commentFetcher.isCollapsed(comment)
        return CommentCellView(
            commentData: comment,
            isCollapsed: collapsed,
            storyAuthor: storyData.by,
            isNewUser: highlightsNewUsers && commentFetcher.isNewUser(comment.author),
            path: $path,
            onCollapse: {
                withAnimation(.easeInOut) {
                    commentFetcher.toggleCollapsed(comment)
                }
            },
            onCollapseThread: {
                // Folding at the root can swallow everything
                // between here and it, so follow the fold up to
                // the stub rather than leaving the reader
                // stranded somewhere they didn't choose.
                let root = withAnimation(.easeInOut) {
                    commentFetcher.collapseThread(containing: comment)
                }
                if let root {
                    scroll(to: root.id, using: scrollProxy)
                }
            },
            onDelete: { deleteTarget = comment }
        )
        .padding(.horizontal, 16)
        // Leading swipe (swipe right) exposes Upvote, Favorite and
        // Reply, matching a story row's Upvote and Favorite. Upvote
        // is listed first so a full swipe triggers it. Both go
        // through the same actions as the comment's arrow and
        // heart, so a second swipe takes them back.
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            let isUpvoted = interactionStore.isCommentUpvoted(comment.id)
            Button {
                upvoteComment(id: comment.id)
            } label: {
                Label(
                    isUpvoted ? "Remove Upvote" : "Upvote",
                    systemImage: isUpvoted ? "arrow.uturn.down" : "arrow.up"
                )
            }
            .tint(.orange)
            // Only once Hacker News has given the comment an id, as
            // for its heart.
            if let itemID = comment.itemID {
                let isFavorited = interactionStore.isCommentFavorited(itemID)
                Button {
                    favoriteComment(id: itemID)
                } label: {
                    Label(
                        isFavorited ? "Unfavorite" : "Favorite",
                        systemImage: isFavorited ? "heart.slash" : "heart"
                    )
                }
                .tint(.red)
            }
            Button {
                // Opens the composer with this comment as
                // its target, behind the same login gate as
                // the compose button. Offered for every
                // comment, including one just posted — its
                // id is looked up on send, if it's needed.
                requireLogin { draft.replyTarget = comment }
            } label: {
                Label("Reply", systemImage: "arrowshape.turn.up.left")
            }
            .tint(.blue)
        }
        // Trailing swipe (swipe left) folds the thread closed:
        // the replies are removed and the row shrinks to just
        // the username. A full swipe triggers it.
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                withAnimation(.easeInOut) {
                    commentFetcher.toggleCollapsed(comment)
                }
            } label: {
                Label("Collapse", systemImage: "chevron.up")
            }
            .tint(.gray)
        }
        // A collapsed comment disables its swipe actions (the
        // swipeActions modifiers stay attached so the fold still
        // animates); tapping anywhere on it expands the thread
        // again. The tap gesture sits outside `disabled` so it
        // keeps working while the row's own controls are off.
        .disabled(collapsed)
        .contentShape(Rectangle())
        .onTapGesture {
            if collapsed {
                withAnimation(.easeInOut) {
                    commentFetcher.toggleCollapsed(comment)
                }
            }
        }
        // New rows fade in as the thread streams; combined with the
        // append-only snapshots this avoids any visible reflow.
        .transition(.opacity)
    }

    // MARK: - Deleting

    /// Deletes one of the reader's comments, then takes it out of the thread.
    /// Deleting a comment just written is the common case, so its id may
    /// still need looking up first.
    private func delete(_ comment: Comment) async throws {
        // Not found yet means the mirror hasn't caught up; "try again in a
        // moment" is the right advice for that too.
        guard let itemID = await itemID(of: comment) else {
            throw APIError.deleteFailed
        }
        try await api.deleteComment(id: itemID, storyId: storyId)
        postedComments.forget(itemID)
        commentFetcher.removeDeletedComment(comment)
    }

    /// A comment's Hacker News id, looked up first if it's one the reader
    /// has just posted and it isn't known yet. `nil` if that couldn't be
    /// confirmed.
    private func itemID(of comment: Comment) async -> Int? {
        if let itemID = comment.itemID { return itemID }
        return await postedComments.itemID(for: comment.id)
    }

    // MARK: - Scrolling

    /// Brings a comment to the top of the view.
    ///
    /// When it isn't on screen to scroll to — still streaming in, or tucked
    /// inside a collapsed thread — the request is held rather than quietly
    /// dropped, and retried as the thread changes.
    private func scroll(to commentID: Int, using proxy: ScrollViewProxy) {
        guard commentFetcher.visibleComments.contains(where: { $0.id == commentID }) else {
            pendingScrollTarget = commentID
            return
        }
        pendingScrollTarget = nil
        withAnimation(.easeInOut) {
            proxy.scrollTo(commentID, anchor: .top)
        }
    }

    /// Retries a held scroll request now that the thread has changed.
    private func scrollToPendingTarget(using proxy: ScrollViewProxy) {
        guard let pendingScrollTarget else { return }
        scroll(to: pendingScrollTarget, using: proxy)
    }

    /// The loading indicator that trails the comment list. While loading it's a
    /// spinner — centred on its own before any comments arrive, then a footer as a
    /// streamed Firebase thread fills in below. Only once loading has finished with
    /// no comments does it become a short empty-state note.
    @ViewBuilder
    private var commentsStatus: some View {
        if let error = commentFetcher.loadError, commentFetcher.comments.isEmpty {
            VStack(spacing: 4) {
                Text("Couldn't Load Comments")
                    .font(.headline)
                    .padding(.top, 12)
                LoadMoreFailureView(error: error) {
                    await commentFetcher.fetchComments(using: api)
                }
            }
        } else if commentFetcher.isEmpty {
            Text("No comments yet.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else if !commentFetcher.hasLoaded || commentFetcher.isLoading {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    /// The post's details shown above the comments: headline, optional body,
    /// byline, and the score/comment row with the upvote and favorite
    /// controls. Scrolls away above the pinned comments header.
    private var storyDetailSection: some View {
        // The byline sits nearer the title and body above it than they sit
        // to each other, and nearer still to the actions below, as in the
        // story row.
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 20) {
                storyHeader
                if let text = storyData.text {
                    FormattedTextView(text: text)
                        // Links take the theme's link color: the accent, unless it
                        // wouldn't stand out from the text.
                        .themeLinkTint()
                }
                if storyData.isPoll {
                    PollView(pollID: storyId, optionIDs: storyData.pollOptionIDs)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                StoryByline(author: storyData.by, timestamp: storyData.timestamp) {
                    path.append(ItemNavigation.userProfile(user: storyData.by))
                }
                .font(.callout)
                HStack {
                    // Upvote button: arrow turns orange once upvoted; the action
                    // handles login and the toggle.
                    Button(action: {
                        upvote(storyData)
                    }) {
                        HStack {
                            Image(systemName: "arrow.up")
                                .fontWeight(isUpvoted ? .bold : .regular)
                                .foregroundColor(isUpvoted ? .orange : .gray)
                                // Bounces as the vote lands, as in the story row.
                                .symbolEffect(.bounce.up, value: isUpvoted)
                            Text("\(displayedScore)")
                                .font(.footnote)
                                .foregroundStyle(isUpvoted ? .orange : .gray)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isUpvoted ? Text("Remove Upvote") : Text("Upvote"))
                    .accessibilityValue(Text("^[\(displayedScore) point](inflect: true)"))
                    HStack {
                        Image(systemName: "bubble")
                            .foregroundColor(.gray)
                        Text("\(storyData.commentCount)")
                            .font(.footnote)
                            .foregroundStyle(.gray)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("^[\(storyData.commentCount) comment](inflect: true)"))
                    // Share the post's Hacker News page via the share sheet.
                    ShareLink(item: storyData.hackerNewsURL) {
                        Image(systemName: "paperplane")
                            .foregroundColor(.gray)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Share"))
                    // Favorite the post. The heart fills red once favorited.
                    Button(action: {
                        favorite(storyData)
                    }) {
                        Image(systemName: isFavorited ? "heart.fill" : "heart")
                            .foregroundColor(isFavorited ? .red : .gray)
                            // Fills in place and bounces, as in the story row.
                            .contentTransition(.symbolEffect(.replace))
                            .symbolEffect(.bounce, value: isFavorited)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isFavorited ? Text("Unfavorite") : Text("Favorite"))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
    }

    /// The story's headline. For a link post reached via its comments, the
    /// thumbnail is shown to the left of the title and the whole header is
    /// tappable, navigating to the linked page — mirroring the story cell's
    /// behavior.
    @ViewBuilder
    private var storyHeader: some View {
        if storyData.storyType == .link, let url = storyData.url {
            Button {
                openInAppBrowser(url)
            } label: {
                HStack(spacing: 12) {
                    StoryThumbnailView(status: storyData.thumbnailStatus)
                    titleView
                }
            }
            .buttonStyle(.plain)
        } else {
            titleView
        }
    }

    /// The large in-content title, with the link's domain beneath it in small
    /// secondary text, matching the feed's "(domain)" styling. The title's
    /// measured height drives the fade-in of the small nav-bar title as it
    /// scrolls off.
    private var titleView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(storyData.title)
                .font(.title2)
                .fontWeight(.heavy)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { titleHeight = $0 }
            if let domain = storyData.displayDomain {
                Text("(\(domain))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    let session = UserSession()
    StoryTextView(storyId: 46_391_572, path: .constant(NavigationPath()))
        .environment(session)
        .environment(InteractionStore(session: session))
        .environment(BlockedUsersStore())
        .environment(RecentlyViewedStore(session: session))
        .environment(PostedCommentStore())
}
