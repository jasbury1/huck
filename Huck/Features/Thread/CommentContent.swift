//
//  CommentContent.swift
//  Huck
//
//  Created by James Asbury on 9/26/26.
//

import SwiftUI

private extension Color {
    /// Marks a new account, as Hacker News does with its green names.
    ///
    /// Deliberately muted. HN's own green is a bright `#3c963c`, which here
    /// would shout louder than the reader and submitter markers that matter
    /// more. Instead this sits nearer `.primary` — a deep green in light
    /// mode, a near-white green in dark — so it's noticeable when looked for
    /// without pulling the eye down the thread. The light shade is about 6:1
    /// against white: clear of WCAG AA, yet far enough from black's 21:1 to
    /// read as green rather than as plain text.
    static let newUser = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.74, green: 0.90, blue: 0.74, alpha: 1)
            : UIColor(red: 0.10, green: 0.45, blue: 0.16, alpha: 1)
    })
}

extension Color {
    /// Marks who is speaking within a thread: red for the reader's own
    /// comments, orange for the story's submitter (the convention other clients
    /// use for OP). When the reader *is* the submitter, red wins — "this is
    /// you" is the more useful of the two, since they already know they posted
    /// the story. Anyone else on a new account gets a faint green, after
    /// Hacker News' own marking — the least important of the three, so it
    /// yields to both.
    ///
    /// Only a thread calls this. A name is coloured to place it *among others* —
    /// which is you, which is the person everyone is replying to. Read on a
    /// profile or in search results there's no conversation to place it in, so
    /// those rows leave the name plain.
    static func commentAuthor(
        _ author: String,
        reader: String?,
        storyAuthor: String,
        isNewUser: Bool = false
    ) -> Color {
        if let reader, author == reader {
            .red
        } else if author == storyAuthor {
            // The story's submitter, in the app's orange.
            .orange
        } else if isNewUser {
            .newUser
        } else {
            .secondary
        }
    }
}

/// How a comment looks: the author line with a trailing accessory, the
/// comment's text, and the hairline below it.
///
/// Shared by the thread view's `CommentCellView` and the standalone rows on
/// profiles and in search results, so a comment reads the same wherever it's
/// found. What genuinely differs between those places is passed in rather than
/// branched on here — the thread hands over a timestamp *and* its options menu
/// as the accessory and wraps this in indentation rails, while a standalone row
/// hands over only a timestamp and puts the story's title above it.
struct CommentContent<Accessory: View>: View {
    let author: String

    /// Plain by default, since that's how a name reads everywhere except inside
    /// a thread — and secondary rather than primary, so the name steps back
    /// from the text it introduces and each comment's start stands out from
    /// the one before. A thread passes its own colouring — see
    /// `Color.commentAuthor(_:reader:storyAuthor:)`, which only it can compute,
    /// being the only place that knows whose story this is.
    var authorColor: Color = .secondary

    /// The comment's text, or `nil` for a collapsed thread row, which shows
    /// its header alone.
    let text: String?

    /// Maximum lines of body text, or `nil` for all of it. Standalone rows
    /// clamp so one long comment can't own the list; in a thread the whole
    /// comment is the point.
    var lineLimit: Int?

    /// Whether to draw the separating hairline. On in a thread, where it has to
    /// sit inside the text column so it doesn't cut across the rails; off in
    /// the lists that already draw their own between rows.
    var showsDivider = true

    @Binding var path: NavigationPath

    /// Tapping the header's empty space — the gap after the name, and the
    /// timestamp. The thread collapses the comment with it. `nil` leaves that
    /// space inert so an enclosing row's tap handler sees it instead.
    var onHeaderTap: (() -> Void)?

    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if let text {
                commentText(text)
            }
            if showsDivider {
                // More room below the text than the stack's spacing alone,
                // to balance the header's tap targets above it, whose height
                // reads as space over the name.
                Divider()
                    .padding(.top, 4)
            }
        }
        // Fill the trailing edge instead of a Spacer so an enclosing HStack's
        // spacing only sits between the rails and the text, not to the right.
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // Not selectable in place: rows swipe, and a selection handle dragged
    // sideways would be taken for a swipe. Part of a comment is selected from
    // its own sheet instead — see `SelectTextMenuButton`.
    private func commentText(_ text: String) -> some View {
        FormattedTextView(text: text, lineLimit: lineLimit)
            .font(.callout)
            // Links take the theme's link color: the accent, unless it
            // wouldn't stand out from the text.
            .themeLinkTint()
    }

    @ViewBuilder
    private var header: some View {
        // No spacing of its own: the trailing controls carry their tap targets
        // as padding, so stack spacing on top of that would land *between* the
        // targets and read as a gap twice the size. See `CommentHeaderMetrics`.
        let row = HStack(spacing: 0) {
            // A Button (not a NavigationLink) keeps only the username tappable;
            // a NavigationLink in a List row makes the whole row the tap target.
            Button {
                path.append(ItemNavigation.userProfile(user: author))
            } label: {
                Text(author)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .foregroundStyle(authorColor)
            }
            .buttonStyle(.plain)
            Spacer(minLength: CommentHeaderMetrics.iconInset)
            accessory()
        }

        // Only claim the header's empty space when there's something to do with
        // it. Installing the gesture regardless would swallow the tap, leaving
        // a standalone row's timestamp dead rather than opening the thread.
        if let onHeaderTap {
            row
                .contentShape(Rectangle())
                .onTapGesture(perform: onHeaderTap)
        } else {
            row
        }
    }
}

/// The metrics the trailing controls in a comment's header share.
///
/// They have to agree on one number, because each control's tap target is
/// padding around a small glyph: what the eye measures is the distance between
/// glyphs, which is the sum of the padding on either side of the gap. Left to
/// choose their own, the arrow and the ellipsis produced gaps of 16pt and 31pt
/// in a row that should read as one evenly-spaced group.
enum CommentHeaderMetrics {
    /// Padding around an icon inside its tap target. Half of a gap between two
    /// adjacent icons, and the whole gap between the timestamp and the first
    /// icon — which is why the timestamp carries it too.
    static let iconInset: CGFloat = 8

    /// The icons' font: the story row's, so a comment's arrow and heart are
    /// the same size as a story's.
    static let iconFont: Font = .body

    /// An icon's own size, before its inset. About the width of these symbols
    /// at `iconFont`.
    static let iconSize: CGFloat = 20

    /// The tap target around one icon: comfortable to hit, and identical for
    /// every control so the gaps either side of the middle one match.
    static var controlSize: CGFloat { iconSize + iconInset * 2 }
}

/// The timestamp as both views show it, in the accessory position.
struct CommentAgeLabel: View {
    let timestamp: Date

    var body: some View {
        Text(timestamp.ageString())
            .font(.footnote)
            .foregroundStyle(.gray)
            // Matches an icon's inset, so the gap from the timestamp to the
            // arrow equals the gap from the arrow to the ellipsis. Text has no
            // tap target of its own to supply it.
            .padding(.trailing, CommentHeaderMetrics.iconInset)
    }
}

/// A comment's upvote arrow, orange once upvoted, as it is on a story cell.
///
/// Takes the comment's item id rather than a model, since the two kinds of
/// comment row hold different types and a vote needs only the id. Sits between
/// the timestamp and the options menu wherever a comment is shown.
///
/// No score beside it, unlike a story's arrow: Hacker News shows a comment's
/// points only to its author, so there's no number to show or to move. (The
/// author sees `CommentScoreLabel` in its place.)
struct CommentUpvoteButton: View {
    let id: Int

    /// Drives the arrow's colour. Shared app-wide, so voting here colours the
    /// same comment everywhere it appears — a thread, a profile, search.
    @Environment(InteractionStore.self) private var interactionStore
    /// Handles the login gate and the toggle; see `storyActionsEnabled()`.
    @Environment(\.upvoteComment) private var upvoteComment

    private var isUpvoted: Bool { interactionStore.isCommentUpvoted(id) }

    var body: some View {
        Button {
            upvoteComment(id: id)
        } label: {
            Image(systemName: "arrow.up")
                .font(CommentHeaderMetrics.iconFont)
                .fontWeight(isUpvoted ? .bold : .regular)
                .foregroundStyle(isUpvoted ? .orange : .gray)
                // Bounces as the vote lands, as in the story row.
                .symbolEffect(.bounce.up, value: isUpvoted)
                .frame(
                    width: CommentHeaderMetrics.controlSize,
                    height: CommentHeaderMetrics.controlSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isUpvoted ? "Remove upvote" : "Upvote")
    }
}

/// A comment's favorite heart, filled red once favorited, as it is on a story
/// cell. Sits beside the upvote arrow — or the score, on the reader's own
/// comments, which can be favorited but not voted on.
struct CommentFavoriteButton: View {
    let id: Int

    /// Drives the heart's fill. Shared app-wide, as for the arrow.
    @Environment(InteractionStore.self) private var interactionStore
    /// Handles the login gate and the toggle; see `storyActionsEnabled()`.
    @Environment(\.favoriteComment) private var favoriteComment

    private var isFavorited: Bool { interactionStore.isCommentFavorited(id) }

    var body: some View {
        Button {
            favoriteComment(id: id)
        } label: {
            Image(systemName: isFavorited ? "heart.fill" : "heart")
                .font(CommentHeaderMetrics.iconFont)
                .foregroundStyle(isFavorited ? .red : .gray)
                .symbolEffect(.bounce, value: isFavorited)
                .frame(
                    width: CommentHeaderMetrics.controlSize,
                    height: CommentHeaderMetrics.controlSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isFavorited ? "Unfavorite" : "Favorite")
    }
}

/// The score on one of the reader's own comments, in place of the upvote
/// arrow — Hacker News doesn't let anyone vote on their own comment, but does
/// show its author the points it has earned, and no one else.
///
/// The score is scraped — a page of the reader's comments at a time, see
/// `CommentScoreCache` — so it's asked for only once the row is on screen, and
/// the arrow is drawn straight away so the header doesn't shift when the
/// number lands. If it can't be read, the arrow stands alone.
struct CommentScoreLabel: View {
    @Environment(\.hackerNews) private var api
    let id: Int

    /// The reader, whose comment this is.
    @Environment(UserSession.self) private var session
    @State private var score: Int?

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.up")
                .font(CommentHeaderMetrics.iconFont)
            if let score {
                Text(score, format: .number)
                    .font(.footnote)
                    .monospacedDigit()
                    .transition(.opacity)
            }
        }
        .foregroundStyle(.gray)
        // The same inset as the other controls, so the arrow alone occupies
        // exactly the upvote button's footprint and the gaps stay even.
        .padding(.horizontal, CommentHeaderMetrics.iconInset)
        .frame(height: CommentHeaderMetrics.controlSize)
        .animation(.default, value: score)
        .task(id: id) {
            guard let username = session.username else { return }
            score = await api.ownCommentScore(id: id, username: username)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(score.map { "\($0) points" } ?? "Your comment")
    }
}

/// Copies a comment's whole text, as it reads — see `FormattedText.plainText`.
/// The first item in every comment's options menu.
struct CopyCommentTextButton: View {
    let text: String

    var body: some View {
        Button {
            UIPasteboard.general.string = FormattedText.cached(text).plainText
        } label: {
            Label("Copy Text", systemImage: "doc.on.doc")
        }
    }
}

/// Copies or shares a comment's permalink. Shows nothing for a comment the
/// reader posted seconds ago, which has no id — so no permalink — until it
/// has one.
struct CommentLinkButtons: View {
    let url: URL?

    var body: some View {
        if let url {
            Button {
                UIPasteboard.general.url = url
            } label: {
                Label("Copy Link", systemImage: "link")
            }
            ShareLink(item: url) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }
}

/// The ellipsis a comment's options hang from — a plain dropdown anchored to
/// the trailing edge of the header, which is the conventional affordance for a
/// per-row control. The same options are offered on a touch and hold of the
/// whole comment, as a story's are in the feed — see `commentContextMenu(_:)`.
///
/// Shared so the affordance is identical wherever a comment appears; only the
/// contents differ, since a thread comment can be collapsed and a standalone
/// one can't.
struct CommentOptionsMenu<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
                // Icons match their text, not the app's orange tint.
                .tint(.primary)
        } label: {
            Image(systemName: "ellipsis")
                .font(CommentHeaderMetrics.iconFont)
                .foregroundStyle(.gray)
                // The same target as the upvote arrow. It used to be wider,
                // which put half again as much space before it as the arrow had
                // before it.
                .frame(
                    width: CommentHeaderMetrics.controlSize,
                    height: CommentHeaderMetrics.controlSize
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Comment Options")
    }
}

extension View {
    /// Offers a comment's options on a touch and hold of the whole comment —
    /// the same items as its `CommentOptionsMenu`, styled the same way.
    /// Leaving `items` empty leaves the menu off.
    func commentContextMenu(@ViewBuilder _ items: () -> some View) -> some View {
        contextMenu {
            items()
                // Icons match their text, not the app's orange tint.
                .tint(.primary)
        }
    }
}

/// Asks the reader to confirm deleting one of their comments, runs the
/// deletion, and reports a failure — the same exchange wherever a comment can
/// be deleted, whether from its thread or from the reader's profile.
private struct CommentDeletionModifier<Item>: ViewModifier {
    @Binding var target: Item?
    let delete: (Item) async throws -> Void

    @State private var error: (any Error)?

    func body(content: Content) -> some View {
        content
            .alert("Delete Comment?", item: $target) { item in
                Button("Delete", role: .destructive) {
                    Task {
                        do {
                            try await delete(item)
                        } catch {
                            guard !error.isCancellation else { return }
                            self.error = error
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("It will be removed from Hacker News. This can't be undone.")
            }
            .alert("Couldn't Delete Comment", item: $error) { _ in
                Button("OK", role: .cancel) {}
            } message: { error in
                Text(error.readerMessage)
            }
    }
}

extension View {
    /// Confirms and performs a comment deletion whenever `target` is set.
    /// `delete` throws to report a failure, which is shown in an alert.
    func confirmsCommentDeletion<Item>(
        of target: Binding<Item?>,
        delete: @escaping (Item) async throws -> Void
    ) -> some View {
        modifier(CommentDeletionModifier(target: target, delete: delete))
    }
}
