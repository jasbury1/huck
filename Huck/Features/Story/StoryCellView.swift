//
//  StoryCellView.swift
//  Huck
//
//  Created by James Asbury on 12/28/25.
//

import SwiftUI

struct StoryCellView: View {
    @Environment(\.hackerNews) private var api
    /// The story's model, owned and retained by its feed (`StoryFeed`). Reading its
    /// `@Observable` properties in the body keeps the row in sync, and because
    /// the same instance survives recycling the row never resets to a placeholder.
    let storyData: StoryModel

    @Binding var path: NavigationPath

    /// Opens link posts in the standardized in-app Safari browser.
    @Environment(\.openInAppBrowser) private var openInAppBrowser
    @Environment(\.openThread) private var openThread

    /// Which side the thumbnail sits on; set from the Thumbnail Position setting.
    @Environment(\.storyRowLayout) private var layout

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

    /// The gap between the title and the byline: about a blank line at the
    /// reader's text size.
    @ScaledMetric(relativeTo: .body) private var titleSpacing: CGFloat = 30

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
                    await storyData.fetchData(using: api)
                }
            } else {
                storyRow
            }
        }
        .task {
            await storyData.fetchData(using: api)
        }
    }

    private var storyRow: some View {
        HStack {
            if layout == .wide {
                thumbnailButton
                    // More room than the stack's spacing alone, so the image
                    // doesn't crowd the title beside it.
                    .padding(.trailing, 8)
            }
            VStack(alignment: .leading) {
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
                .padding(.bottom, titleSpacing)
                // Clicking the username takes you to that user's page
                VStack(alignment: .leading) {
                    Button(action: {
                        path.append(ItemNavigation.userProfile(user: storyData.by))
                    }) {
                        Text(verbatim: storyData.by)
                            .font(.footnote)
                            .foregroundStyle(.gray)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Posted by \(storyData.by)"))
                    .accessibilityHint(Text("Shows their profile"))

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
                                    .foregroundColor(isUpvoted ? .orange : .gray)
                                Text(displayedScore, format: .compactCount)
                                    .font(.footnote)
                                    .foregroundStyle(isUpvoted ? .orange : .gray)
                                    .fixedSize()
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
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Comments"))
                        .accessibilityValue(Text(storyData.commentCount, format: .number))
                        .accessibilityIdentifier("story.comments")

                        // Timestamp
                        HStack {
                            Image(systemName: "clock")
                                .foregroundColor(.gray)
                            Text(storyData.timestamp.ageString())
                                .font(.footnote)
                                .foregroundStyle(.gray)
                                .fixedSize()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Posted \(storyData.timestamp, format: .relative(presentation: .named))"))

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
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isFavorited ? Text("Unfavorite") : Text("Favorite"))
                    }
                }
            }
            Spacer()
            if layout == .standard {
                thumbnailButton
            }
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
    @ViewBuilder
    private var thumbnailButton: some View {
        switch storyData.storyType {
        case .unknown:
            thumbnail
        case .link, .text:
            Button(action: openStory) {
                thumbnail
            }
            .buttonStyle(.plain)
        }
    }

    /// The image thumbnail (or its placeholder while loading / for text posts).
    private var thumbnail: some View {
        StoryThumbnailView(status: storyData.thumbnailStatus)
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
            .tint(.orange)
            .disabled(isRetrying)
            .accessibilityLabel(Text("Try Again"))
        }
        .padding(.vertical, 8)
    }
}

/// How a story row arranges its parts. `standard` is the iPhone row, with the
/// thumbnail trailing. `wide` moves the thumbnail to the leading edge — by
/// choice in Settings, or automatically for a window shaped wider than an
/// iPhone's, such as an iPhone Duo, open or closed. Either way the author and
/// actions sit under the title.
enum StoryRowLayout {
    case standard
    case wide

    /// The automatic choice for a window of `windowSize`: wide wherever the
    /// window is squarer than an iPhone's, in either orientation, so a sideways
    /// iPhone stays standard.
    init(windowSize: CGSize) {
        self = windowSize.isSquarerThanPhone ? .wide : .standard
    }
}

extension EnvironmentValues {
    @Entry var storyRowLayout = StoryRowLayout.standard
}
