//
//  CommentCellView.swift
//  Huck
//
//  Created by James Asbury on 12/25/25.
//

import SwiftUI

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
                    // on or favorited; one just posted gets its arrow and
                    // heart when the id arrives.
                    // The reader's own comments can't be voted on, but their
                    // score is shown to them instead.
                    if let itemID = commentData.itemID {
                        if commentData.author == session.username {
                            CommentScoreLabel(id: itemID)
                        } else {
                            CommentUpvoteButton(id: itemID)
                        }
                        CommentFavoriteButton(id: itemID)
                    }
                    optionsMenu
                }
            }
            // No top padding: the header's tap targets are taller than the
            // name, and the space they leave above it is padding enough.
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
        let posted = PostedComment(
            id: Int.random(in: Int.min..<0),
            itemID: published ? Int.random(in: 1...99_999_999) : nil,
            author: author,
            text: text,
            storyID: 0,
            parentID: 0,
            storyTitle: nil,
            timestamp: .now
        )
        return Comment(posted: posted, nestingLevel: level)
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
