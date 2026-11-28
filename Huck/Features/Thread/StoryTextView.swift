//
//  StoryTextView.swift
//  Huck
//
//  Created by James Asbury on 12/25/25.
//

import SwiftUI
import UIKit

struct CommentCellView: View {
    @State private var commentData: Comment
    /// When true, the row shrinks to just the username and a down chevron; the
    /// timestamp, body, and this comment's replies are hidden.
    let isCollapsed: Bool
    /// The story's submitter, so their own comments can be marked as such.
    let storyAuthor: String
    /// Whether Hacker News marks the author as a new account.
    let isNewUser: Bool
    @Binding var path: NavigationPath

    /// Folds away just this comment's replies.
    let onCollapse: () -> Void
    /// Folds away the whole reply chain this comment sits in.
    let onCollapseThread: () -> Void
    /// Asks to delete this comment. Offered only on the reader's own comments,
    /// while Hacker News still allows it.
    let onDelete: () -> Void

    /// Identifies the signed-in reader, so their own comments stand out.
    @Environment(UserSession.self) private var session

    private var indentationLevel = 0

    init(
        commentData: Comment,
        isCollapsed: Bool,
        storyAuthor: String,
        isNewUser: Bool,
        path: Binding<NavigationPath>,
        onCollapse: @escaping () -> Void,
        onCollapseThread: @escaping () -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.commentData = commentData
        self.isCollapsed = isCollapsed
        self.storyAuthor = storyAuthor
        self.isNewUser = isNewUser
        _path = path
        self.onCollapse = onCollapse
        self.onCollapseThread = onCollapseThread
        self.onDelete = onDelete
        indentationLevel = commentData.nestingLevel
    }

    /// Whether to offer Delete: the reader wrote it, and it's still inside the
    /// window Hacker News allows.
    private var isDeletable: Bool {
        commentData.author == session.username
            && HackerNewsAPI.isWithinDeleteWindow(commentData.timestamp)
    }

    var body: some View {
        HStack(spacing: 12) {
            // Full-height indentation rails. Because the row has no vertical
            // insets (see `.listRowInsets` in StoryTextView), a rail reaches the
            // top and bottom edges of its row, so rails on adjacent same-level
            // comments meet to form one continuous line.
            ForEach(0..<indentationLevel, id: \.self) { _ in
                Rectangle()
                    .fill(Color.gray)
                    .frame(width: 1)
            }

            // The comment itself looks the same here as it does on a profile or
            // in search results — see `CommentContent`. What's particular to a
            // thread is what's handed to it: the collapse behaviour, the options
            // menu, and the rails beside it.
            CommentContent(
                author: commentData.author,
                authorColor: .commentAuthor(
                    commentData.author,
                    reader: session.username,
                    storyAuthor: storyAuthor,
                    isNewUser: isNewUser
                ),
                // A collapsed row shrinks to its header alone.
                text: isCollapsed ? nil : commentData.text,
                path: $path,
                // Guarded rather than a toggle: a collapsed row is expanded by
                // the tap handler on the whole cell, which stays live while
                // these controls are disabled.
                onHeaderTap: { if !isCollapsed { onCollapse() } }
            ) {
                if isCollapsed {
                    // A down chevron signals a collapsed thread that can be
                    // expanded again. The menu is left off a collapsed row:
                    // it's a summary, and the parent disables its controls.
                    // Sized like the controls it stands in for, so collapsing a
                    // comment doesn't shift the trailing edge.
                    Image(systemName: "chevron.down")
                        .font(.footnote)
                        .foregroundStyle(.gray)
                        .frame(
                            width: CommentHeaderMetrics.controlSize,
                            height: CommentHeaderMetrics.controlSize
                        )
                } else {
                    CommentAgeLabel(timestamp: commentData.timestamp)
                    // Only a comment Hacker News has given an id can be voted
                    // on; one just posted gets its arrow when the id arrives.
                    // The reader's own comments can't be voted on, but their
                    // score is shown to them instead.
                    if let itemID = commentData.itemID {
                        if commentData.author == session.username {
                            CommentScoreLabel(id: itemID)
                        } else {
                            CommentUpvoteButton(id: itemID)
                        }
                    }
                    optionsMenu
                }
            }
            // Padding lives inside the text column so the rails stay full-height.
            .padding(.top, 8)
        }
        // A collapsed row is a summary and offers no options; an empty menu
        // leaves the touch and hold to the row's tap, which expands it.
        .commentContextMenu {
            if !isCollapsed {
                optionsMenuItems
            }
        }
    }

    private var optionsMenu: some View {
        CommentOptionsMenu { optionsMenuItems }
    }

    /// The comment's own options, behind its ellipsis and on a touch and hold.
    /// The collapse actions are what a thread adds to the set a lone comment
    /// offers (see `UserCommentRow`).
    @ViewBuilder
    private var optionsMenuItems: some View {
        CopyCommentTextButton(text: commentData.text)
        SelectTextMenuButton(author: commentData.author, text: commentData.text)
        CommentLinkButtons(url: commentData.hackerNewsURL)
        Button {
            onCollapse()
        } label: {
            Label("Collapse", systemImage: "chevron.up")
        }
        // Only a reply has a chain above it to fold; on a top-level comment
        // this would do exactly what Collapse does.
        if commentData.nestingLevel > 0 {
            Button {
                onCollapseThread()
            } label: {
                Label("Collapse Thread", systemImage: "arrow.up.to.line")
            }
        }
        // Someone else's comment can be reported, or its author blocked.
        if let itemID = commentData.itemID, commentData.author != session.username {
            Divider()
            FlagMenuButton(target: .comment(itemID), author: commentData.author)
            BlockUserMenuButton(username: commentData.author)
        }
        if isDeletable {
            Divider()
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("Delete", systemImage: "trash")
            }
            // The menu tints its icons primary, and the role colors only
            // the text, so the icon is tinted red to match.
            .tint(.red)
        }
        Section {
            ShowMetadataMenuButton(metadata: ItemMetadata(comment: commentData))
        }
    }
}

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
    /// Gates commenting and replying, which need an account, behind the same
    /// login sheet the story actions use.
    @Environment(\.requireLogin) private var requireLogin

    /// Names the author of a comment posted from here, so it can be shown in
    /// the thread before the APIs have caught up.
    @Environment(UserSession.self) private var session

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
        storyData = StoryModel(id: storyId)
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
        }
    }

    private func content(scrollProxy: ScrollViewProxy) -> some View {
        ScrollView {
            // A plain LazyVStack (rather than a List) gives us direct control of
            // the layout, so collapsing a comment folds smoothly: the collapsed
            // row shrinks and its replies are removed while the username, sitting
            // at the top of its cell, stays anchored in place.
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                storyDetailSection
                Divider()
                Section {
                    ForEach(commentFetcher.visibleComments, id: \.id) { comment in
                        let collapsed = commentFetcher.isCollapsed(comment)
                        CommentCellView(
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
                        // Leading swipe (swipe right) exposes Upvote and Reply.
                        // Upvote is listed first so a full swipe triggers it. It
                        // goes through the same action as the comment's arrow,
                        // so a second swipe removes the vote.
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
                    commentsStatus
                } header: {
                    // SortableHeader(title: "Comments")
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
        .toolbar {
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
            // Read the target before posting: a successful post closes the
            // composer, which clears it.
            let parent = draft.replyTarget
            // Hacker News treats a top-level comment and a reply as the
            // same thing posted against a different parent: the story
            // itself, or the comment being answered.
            // Replying to a comment the reader posted in this same sitting
            // is the one thing that needs its Hacker News id, so this is
            // where that lookup happens — and the only place it happens.
            // Throwing keeps the draft, so "try again" is real advice.
            let parentId: Int
            if let parent {
                guard let resolved = await commentFetcher.resolveItemID(for: parent, using: api) else {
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
            // Show it immediately rather than re-reading the whole thread,
            // and scroll to it — a reply lands at the end of its parent's
            // replies, which is often off screen.
            let posted = commentFetcher.insertPostedComment(
                text: text,
                author: session.username ?? "",
                replyingTo: parent
            )
            scroll(to: posted.id, using: scrollProxy)
        }
        .confirmsCommentDeletion(of: $deleteTarget, delete: delete)
        // Pull-to-refresh re-reads the thread and the story itself (its score
        // and comment count) past the caches, which would otherwise serve
        // back what's already on screen.
        .refreshable {
            await api.invalidateThread(for: storyId)
            async let story: Void = storyData.reloadData(using: api)
            async let thread: Void = commentFetcher.refreshComments(using: api)
            _ = await (story, thread)
        }
        .task {
            recentlyViewedStore.recordView(storyId)
            // Side by side: the thread doesn't need the story's details, and
            // waiting on them — its thumbnail included — only held it up.
            async let story: Void = storyData.fetchData(using: api)
            async let thread: Void = commentFetcher.fetchComments(using: api)
            _ = await (story, thread)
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
        // Blocking someone from a comment's menu takes their comments out
        // straight away, as unblocking them in Settings brings them back.
        .onChange(of: blockedUsers.usernames, initial: true) { _, usernames in
            withAnimation(.easeInOut) { commentFetcher.blockedAuthors = usernames }
        }
    }

    // MARK: - Deleting

    /// Deletes one of the reader's comments, then takes it out of the thread.
    /// A comment posted in this sitting has no Hacker News id yet, so it's
    /// looked up first — deleting a comment just written is the common case.
    private func delete(_ comment: Comment) async throws {
        // Not found yet means the mirror hasn't caught up; "try again in a
        // moment" is the right advice for that too.
        guard let itemID = await commentFetcher.resolveItemID(for: comment, using: api) else {
            throw APIError.deleteFailed
        }
        try await api.deleteComment(id: itemID, storyId: storyId)
        commentFetcher.removeDeletedComment(comment)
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
        if commentFetcher.isEmpty {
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
    /// author, and the score/comment/time row with the upvote and favorite
    /// controls. Scrolls away above the pinned comments header.
    private var storyDetailSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            storyHeader
            if let text = storyData.text {
                FormattedTextView(text: text)
                    // Links take the tint, which is primary outside content.
                    .tint(.orange)
            }
            if storyData.isPoll {
                PollView(pollID: storyId, optionIDs: storyData.pollOptionIDs)
            }
            // Only the username is tappable, navigating to the author's profile;
            // a plain Button keeps the tap target limited to the name itself.
            HStack(spacing: 4) {
                Text("By")
                    .foregroundStyle(.gray)
                Button {
                    path.append(ItemNavigation.userProfile(user: storyData.by))
                } label: {
                    Text(storyData.by)
                        .foregroundStyle(.gray)
                }
                .buttonStyle(.plain)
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
                            .foregroundColor(isUpvoted ? .orange : .gray)
                        Text("\(displayedScore)")
                            .font(.footnote)
                            .foregroundStyle(isUpvoted ? .orange : .gray)
                    }
                }
                .buttonStyle(.plain)
                Image(systemName: "bubble")
                    .foregroundColor(.gray)
                Text("\(storyData.commentCount)")
                    .font(.footnote)
                    .foregroundStyle(.gray)
                Image(systemName: "clock")
                    .foregroundColor(.gray)
                Text(storyData.timestamp.ageString())
                    .font(.footnote)
                    .foregroundStyle(.gray)
                // Share the post's Hacker News page via the share sheet.
                ShareLink(item: storyData.hackerNewsURL) {
                    Image(systemName: "paperplane")
                        .foregroundColor(.gray)
                }
                .buttonStyle(.plain)
                // Favorite the post. The heart fills red once favorited.
                Button(action: {
                    favorite(storyData)
                }) {
                    Image(systemName: isFavorited ? "heart.fill" : "heart")
                        .foregroundColor(isFavorited ? .red : .gray)
                }
                .buttonStyle(.plain)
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

    /// Section header shown between the post details and the comments. As a
    /// pinned section header in the LazyVStack it sticks to the top once scrolled
    /// past, so it carries an opaque background. Holds the sort and more-options
    /// buttons inline with the title.
    private var commentsHeader: some View {
        HStack {
            Text("Comments")
                .font(.headline)
                .foregroundStyle(.primary)
            Spacer()
            Menu {
                Button("Hot") {}
                Button("Newest") {}
            } label: {
                Image(systemName: "arrow.up.arrow.down")
            }
            Button {
                // TODO: More options
            } label: {
                Image(systemName: "ellipsis")
            }
            .padding(.leading, 12)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        // Opaque background so scrolled comments don't show through when pinned.
        .background(Color(UIColor.systemBackground))
    }
}

#Preview("Comment cells") {
    CommentCellGallery()
        .environment(UserSession())
}

/// Sample comment rows at several depths, covering the author colours, the
/// options menu, and the collapsed row.
///
/// The samples are built in `body` rather than in the `#Preview` closure
/// because `Comment` is main-actor isolated and that closure isn't.
private struct CommentCellGallery: View {
    /// Builds a comment at a given depth. A `published` comment gets an
    /// `itemID`, which is what gives its menu the Copy Link row.
    private func comment(_ text: String, by author: String, level: Int, published: Bool = true) -> Comment {
        let comment = Comment(posted: text, author: author, nestingLevel: level)
        if published { comment.itemID = Int.random(in: 1...99_999_999) }
        return comment
    }

    var body: some View {
        let cells: [(comment: Comment, isCollapsed: Bool)] = [
            (comment("The story's submitter, so this name shows in orange.", by: "op_user", level: 0), false),
            (comment("Someone else, one level in — the name stays in the primary colour.", by: "commenter", level: 1), false),
            (comment("Deeper still. Only a reply offers Collapse Thread in its menu.", by: "third_party", level: 2), false),
            (comment("A brand-new account, so the name takes a faint green.", by: "new_user", level: 1), false),
            (comment("A collapsed row: just the name and a chevron, no menu.", by: "commenter", level: 1), true),
            (comment("Posted seconds ago, so it has no permalink to copy yet.", by: "op_user", level: 0, published: false), false),
        ]

        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                    CommentCellView(
                        commentData: cell.comment,
                        isCollapsed: cell.isCollapsed,
                        storyAuthor: "op_user",
                        isNewUser: cell.comment.author == "new_user",
                        path: .constant(NavigationPath()),
                        onCollapse: {},
                        onCollapseThread: {},
                        onDelete: {}
                    )
                    .padding(.horizontal, 16)
                }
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
}
