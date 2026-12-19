//
//  StoryCellView.swift
//  Huck
//
//  Created by James Asbury on 12/28/25.
//

import SwiftUI

struct StoryCellView: View {
    @Environment(\.hackerNews) private var api
    /// The story's shared model, retained by its feed (`StoryFeed`). Reading its
    /// `@Observable` properties in the body keeps the row in sync — with the
    /// story's thread too, which shares it — and because the same instance
    /// survives recycling the row never resets to a placeholder.
    let storyData: StoryModel

    @Binding var path: NavigationPath

    /// Opens link posts in the standardized in-app Safari browser.
    @Environment(\.openInAppBrowser) private var openInAppBrowser
    @Environment(\.openThread) private var openThread

    /// Which side the thumbnail sits on, and how large it is; set from the
    /// Thumbnail Position and Thumbnail Size settings.
    @Environment(\.thumbnailPosition) private var thumbnailPosition
    @Environment(\.thumbnailSize) private var thumbnailSize
    private var showsThumbnail: Bool { thumbnailSize.side != nil }

    /// Read so a row on screen when the app returns to the foreground checks
    /// its details, which may have gone stale while it was away.
    @Environment(\.scenePhase) private var scenePhase

    /// What the row's load depends on. It runs as the row appears, and again
    /// when either changes: thumbnails turned back on load the ones skipped
    /// while they were hidden, and a return to the foreground re-reads
    /// details that have gone stale — each only if there's anything to do.
    private struct LoadTrigger: Hashable {
        let showsThumbnail: Bool
        let isActive: Bool
    }

    /// Shared interaction state (drives the upvote arrow's color) and the upvote
    /// action (handles the login gate and the vote toggle).
    @Environment(InteractionStore.self) private var interactionStore
    @Environment(\.upvote) private var upvote
    @Environment(\.favorite) private var favorite

    /// Per-user recently-viewed record: read to grey a seen title, written when
    /// the story is opened.
    @Environment(RecentlyViewedStore.self) private var recentlyViewedStore

    /// Whether to show the link's domain after the title; set in Settings.
    @AppStorage(FeedSettings.displayStoryDomainKey) private var displayStoryDomain = true

    private var storyId: Int { storyData.id }

    private var isUpvoted: Bool { interactionStore.interaction(for: storyId).isUpvoted }
    private var isFavorited: Bool { interactionStore.interaction(for: storyId).isFavorited }

    /// Whether the current user has already opened this story — its title is greyed.
    private var isViewed: Bool { recentlyViewedStore.hasViewed(storyId) }

    /// The fetched score plus any optimistic vote adjustment from the shared store,
    /// so this row stays in sync with the story's other views.
    private var displayedScore: Int { storyData.score + interactionStore.scoreDelta(for: storyId) }

    /// The gaps around the byline at the reader's text size: a little tighter
    /// below it, so it reads as part of the action row rather than the title.
    @ScaledMetric(relativeTo: .body) private var titleSpacing: CGFloat = 12
    @ScaledMetric(relativeTo: .body) private var actionsSpacing: CGFloat = 8

    /// The margins around a story row, set here rather than by each list so
    /// the row's tap highlight can reach exactly to its edges. Lists take them
    /// as row insets; `StoryList`, a stack, pads its rows by them.
    static let rowInsets = EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16)

    init(model: StoryModel, path: Binding<NavigationPath>) {
        storyData = model
        _path = path
    }

    var body: some View {
        Group {
            if storyData.isUnavailable {
                UnavailableStoryRow()
            } else if let error = storyData.loadError {
                FailedStoryRow(error: error) {
                    await storyData.fetchData(using: api, loadsThumbnail: showsThumbnail)
                }
            } else {
                storyRow
            }
        }
        .listRowInsets(Self.rowInsets)
        .task(id: LoadTrigger(showsThumbnail: showsThumbnail, isActive: scenePhase == .active)) {
            // Nothing to read for while the app is going to the background.
            guard scenePhase == .active else { return }
            await storyData.fetchData(using: api, loadsThumbnail: showsThumbnail)
        }
    }

    private var storyRow: some View {
        HStack {
            if showsThumbnail, thumbnailPosition == .left {
                thumbnailButton
                    // More room than the stack's spacing alone, so the image
                    // doesn't crowd the title beside it.
                    .padding(.trailing, 8)
            }
            VStack(alignment: .leading, spacing: titleSpacing) {
                Group {
                    switch storyData.storyType {
                    case .unknown:
                        titleText
                    case .link, .text:
                        Button(action: openStory) {
                            titleText
                        }
                        .buttonStyle(.plain)
                    }
                }
                VStack(alignment: .leading, spacing: actionsSpacing) {
                    StoryByline(author: storyData.by, timestamp: storyData.timestamp) {
                        path.append(ItemNavigation.userProfile(user: storyData.by))
                    }
                    .font(.subheadline)

                    // Counts are abbreviated ("1.9K") and each label is held to
                    // one line, so a narrow column — the feed beside a thread on
                    // an iPhone Duo — can't break a number across lines.
                    HStack {
                        // Button to upvote the post. The arrow turns orange once
                        // upvoted; the action handles login and the toggle.
                        Button(action: {
                            upvote(storyData)
                        }) {
                            HStack {
                                Image(systemName: "arrow.up")
                                    .fontWeight(isUpvoted ? .bold : .regular)
                                    .foregroundColor(isUpvoted ? .orange : .gray)
                                    // Bounces as the vote lands — not on the tap
                                    // itself, which may only ask for a login.
                                    .symbolEffect(.bounce.up, value: isUpvoted)
                                Text(displayedScore, format: .compactCount)
                                    .font(.footnote)
                                    .foregroundStyle(isUpvoted ? .orange : .gray)
                                    .fixedSize()
                                    // Rolls to the new number when a re-read
                                    // brings one, as does the comment count.
                                    .contentTransition(.numericText(value: Double(displayedScore)))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isUpvoted ? Text("Remove Upvote") : Text("Upvote"))
                        // A plain number: grammar agreement (`inflect:`) costs too
                        // much to redo for every row on every redraw.
                        .accessibilityValue(Text(displayedScore, format: .number))

                        // Button to view the comments
                        Button(action: {
                            openThread(.textStory(id: storyId), from: $path)
                        }) {
                            HStack {
                                Image(systemName: "bubble")
                                    .foregroundColor(.gray)
                                Text(storyData.commentCount, format: .compactCount)
                                    .font(.footnote)
                                    .foregroundStyle(.gray)
                                    .fixedSize()
                                    .contentTransition(.numericText(value: Double(storyData.commentCount)))
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Comments"))
                        .accessibilityValue(Text(storyData.commentCount, format: .number))
                        .accessibilityIdentifier("story.comments")

                        // Share the post's Hacker News page via the share sheet.
                        ShareLink(item: storyData.hackerNewsURL) {
                            Image(systemName: "paperplane")
                                .foregroundColor(.gray)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Share"))

                        // Favorite the post. The heart fills red once favorited;
                        // the action handles login and the toggle.
                        Button(action: {
                            favorite(storyData)
                        }) {
                            Image(systemName: isFavorited ? "heart.fill" : "heart")
                                .foregroundColor(isFavorited ? .red : .gray)
                                // Fills in place and bounces as the favorite lands.
                                .contentTransition(.symbolEffect(.replace))
                                .symbolEffect(.bounce, value: isFavorited)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isFavorited ? Text("Unfavorite") : Text("Favorite"))
                    }
                    // A near-miss between two of the buttons does nothing,
                    // rather than falling through to the row and opening the
                    // comments. Only as wide as the buttons, so the space to
                    // their right still opens them.
                    .contentShape(.rect)
                    .onTapGesture {}
                }
            }
            Spacer()
            if showsThumbnail, thumbnailPosition == .right {
                thumbnailButton
            }
        }
        // A tap anywhere in the row that isn't one of its buttons — the space
        // around the text, beside the thumbnail, past the actions — opens the
        // comments, with the row highlighting while pressed. It sits behind
        // the content, so the buttons in front keep their own taps, and
        // reaches out over the row's insets to its edges. Hidden from
        // VoiceOver, which already has the Comments button.
        .background {
            Button {
                openThread(.textStory(id: storyId), from: $path)
            } label: {
                Color.clear
            }
            .buttonStyle(RowHighlightButtonStyle())
            .padding(EdgeInsets(
                top: -Self.rowInsets.top,
                leading: -Self.rowInsets.leading,
                bottom: -Self.rowInsets.bottom,
                trailing: -Self.rowInsets.trailing
            ))
            .accessibilityHidden(true)
        }
    }

    /// The title with the link's domain appended in smaller, secondary text when
    /// the setting is on. Built as a single `Text` so the domain flows right after
    /// the title and wraps onto the next line when it doesn't fit.
    private var titleText: Text {
        let title = Text(storyData.title)
            .foregroundStyle(isViewed ? Color.secondary : Color.primary)

        guard displayStoryDomain, let domain = storyData.displayDomain else {
            return title
        }

        let domainText = Text("(\(domain))")
            .font(.footnote)
            .foregroundStyle(Color.secondary)
        return Text("\(title)  \(domainText)")
    }

    /// The thumbnail, navigating to the story just like the title does.
    /// Nothing when thumbnails are hidden.
    @ViewBuilder
    private var thumbnailButton: some View {
        if let side = thumbnailSize.side {
            switch storyData.storyType {
            case .unknown:
                thumbnail(side: side)
            case .link, .text:
                Button(action: openStory) {
                    thumbnail(side: side)
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// The image thumbnail (or its placeholder while loading / for text posts).
    private func thumbnail(side: CGFloat) -> some View {
        StoryThumbnailView(status: storyData.thumbnailStatus, size: side)
    }

    /// Navigates to the story: the linked page opens in the in-app Safari
    /// browser, a text post pushes the comments view. Shared by the title and
    /// the thumbnail. Either counts as viewing the story, so it's recorded here;
    /// opening the comments separately is recorded by `StoryTextView`.
    private func openStory() {
        switch storyData.storyType {
        case .link:
            if let url = storyData.url {
                recentlyViewedStore.recordView(storyId)
                openInAppBrowser(url)
            }
        case .text:
            recentlyViewedStore.recordView(storyId)
            openThread(.textStory(id: storyId), from: $path)
        case .unknown:
            break
        }
    }
}

/// Draws a story row's pressed state the way a system list row highlights
/// when tapped.
private struct RowHighlightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(configuration.isPressed ? Color(.systemGray4) : .clear)
    }
}

/// The row for a story that's been deleted or killed. Hacker News keeps the
/// id, so it can linger in a collection or a favorites list, but there's
/// nothing left of it to show.
private struct UnavailableStoryRow: View {
    var body: some View {
        Label("This story is no longer available.", systemImage: "eye.slash")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
    }
}

/// The row for a story that couldn't be loaded, with a way to try again. The
/// row also retries by itself each time it scrolls back into view.
private struct FailedStoryRow: View {
    let error: any Error
    let retry: () async -> Void

    @State private var isRetrying = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Couldn't Load Story")
                    .font(.subheadline.weight(.medium))
                Text(error.readerMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                Task {
                    isRetrying = true
                    await retry()
                    isRetrying = false
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.circle)
            .themeTint()
            .disabled(isRetrying)
            .accessibilityLabel(Text("Try Again"))
        }
        .padding(.vertical, 8)
    }
}
