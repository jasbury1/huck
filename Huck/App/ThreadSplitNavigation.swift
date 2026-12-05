//
//  ThreadSplitNavigation.swift
//  Huck
//
//  Created by James Asbury on 10/11/26.
//

import SwiftUI

/// Opens a story's thread. Injected by `ThreadSplitNavigation`, which shows
/// threads opened from its leading column in the detail column beside it. The
/// default pushes onto the caller's own stack, so outside a split view — or
/// inside the detail column itself — a thread opens just as any other push.
struct OpenThreadAction {
    fileprivate let handler: (ItemNavigation, Binding<NavigationPath>) -> Void

    func callAsFunction(_ thread: ItemNavigation, from path: Binding<NavigationPath>) {
        handler(thread, path)
    }
}

extension EnvironmentValues {
    @Entry var openThread = OpenThreadAction { thread, path in
        path.wrappedValue.append(thread)
    }

    /// Whether this view is the root of a split view's leading column, where a
    /// `List` takes the sidebar style rather than inset grouped — so the view
    /// can adjust anything styled for the cards. Set only on the column's root:
    /// pages pushed above it don't inherit it.
    @Entry var isSidebarColumnRoot = false

    /// How many times the tab's own tab-bar item has been tapped while the tab
    /// was already showing. Set per tab by `ContentView`; a change is the
    /// signal, the count itself means nothing.
    @Entry var tabReselections = 0

    /// How many times the leading column's page has been asked to scroll back
    /// to its top, by a re-tap of its tab. Set by `ThreadSplitNavigation`; read
    /// through `scrollsToTopOnRequest(_:)`.
    @Entry var scrollToTopRequests = 0

    /// Marks the page as where re-taps of its tab stop going back. Set by
    /// `ThreadSplitNavigation`; does nothing elsewhere.
    @Entry var markTabReselectStop = TabReselectStopAction { _ in }
}

/// Marks a page in a split view's leading column — a story feed — as where
/// re-taps of the tab stop going back, so they never leave it for the tab's
/// first page. Called with the page's depth on the stack as it appears.
struct TabReselectStopAction {
    fileprivate let handler: (Int) -> Void

    func callAsFunction(depth: Int) {
        handler(depth)
    }
}

/// A tab's navigation, adapting to the width it's given.
///
/// Regular — an unfolded iPhone Duo, iPad, or a wide window — `root` and
/// everything pushed from it sit in the leading column, and threads opened
/// there show in a detail column alongside, so the list stays in view while
/// reading. The detail column has its own stack, so profiles and links followed
/// from a thread push there.
///
/// Compact — any iPhone, or a folded Duo — the split view collapses itself into
/// one stack: the thread and its pages sit on top of the leading column's, and
/// Back from the thread returns to the list. It's one split view at every
/// width, rather than a split view swapped for a stack, so folding or unfolding
/// keeps both stacks — and the system's bars — intact.
///
/// `root` brings its own `navigationDestination`s; the detail column handles
/// `ItemNavigation` itself.
///
/// Where the reader was — the leading column's pages and the thread beside
/// them — is kept in scene storage under `restorationID`, so it's still there
/// when the system relaunches an app it ended in the background.
struct ThreadSplitNavigation<Root: View>: View {
    @Binding var path: NavigationPath
    /// Whether links opened from outside the app (`LinkRouter`) open here.
    /// One tab's navigation does it.
    private let opensRoutedLinks: Bool
    private let root: () -> Root

    @SceneStorage private var savedPath: Data?
    @SceneStorage private var savedThread: Data?
    /// Whether the saved navigation has been put back, which happens once.
    @State private var hasRestored = false

    /// Optional, so previews of a tab needn't supply one.
    @Environment(LinkRouter.self) private var linkRouter: LinkRouter?

    init(
        restorationID: String,
        path: Binding<NavigationPath>,
        opensRoutedLinks: Bool = false,
        @ViewBuilder root: @escaping () -> Root
    ) {
        _path = path
        self.opensRoutedLinks = opensRoutedLinks
        self.root = root
        _savedPath = SceneStorage("\(restorationID).path")
        _savedThread = SceneStorage("\(restorationID).thread")
    }

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// The leading column's width range, in points. The minimum is the
    /// narrowest iPhone layout, so its rows never get more cramped than on a
    /// phone; the maximum, half the window, keeps the detail column at least
    /// as wide as the list.
    private static var minimumLeadingWidth: CGFloat { 320 }
    private static var idealLeadingWidth: CGFloat { 400 }

    /// The split view's width, for the leading column's maximum.
    @State private var splitWidth: CGFloat = 0

    /// Half the window, though never below the minimum. Until the window's
    /// been measured, the ideal width.
    private var maximumLeadingWidth: CGFloat {
        guard splitWidth > 0 else { return Self.idealLeadingWidth }
        return max(Self.minimumLeadingWidth, splitWidth / 2)
    }

    /// The thread at the root of the detail column, if one's been opened.
    @State private var selectedThread: ItemNavigation?
    /// Pages pushed within the detail column, above `selectedThread`.
    @State private var detailPath = NavigationPath()
    /// Which column is on top once collapsed: the detail column while a thread
    /// is open, the leading one after Back. The split view sets it back to
    /// `.sidebar` itself when the thread is popped.
    @State private var preferredCompactColumn = NavigationSplitViewColumn.sidebar

    @Environment(\.tabReselections) private var tabReselections
    /// Passed to the leading column's pages, which scroll to their top when it
    /// changes.
    @State private var scrollToTopRequests = 0
    /// The depth on `path` of the page re-taps stop at, if one's open.
    @State private var reselectStop: Int?

    // Pages pushed within a split view's columns take their environment from
    // the split view, not from modifiers around the column's stack. So the
    // leading column's actions are set outside the split view, and the detail
    // column's are applied to each of its pages directly, overriding them.
    var body: some View {
        Group {
            // Built only once the saved navigation is back, so the split view
            // starts out with it. Collapsed, a split view doesn't follow pages
            // and a compact column set after it's first laid out: it went on
            // showing the tab's first page, then the thread alone on the next
            // visit, with Back skipping the pages under it and re-taps of the
            // tab doing nothing.
            if hasRestored {
                splitView
            } else {
                Color.clear
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { splitWidth = $0 }
        // Over both columns, so a thread's composer centers over the keyboard
        // — which spans the window — rather than over the thread's column.
        .hostsCommentComposer()
        .inAppBrowser(path: $path)
        // Outside `inAppBrowser`, so links to threads followed in the leading
        // column open beside it as well.
        .environment(\.openThread, OpenThreadAction { thread, _ in
            open(thread)
        })
        // Out here, like the actions above, to reach pages pushed in the
        // leading column. The detail column's pages are given their own.
        .environment(\.scrollToTopRequests, scrollToTopRequests)
        .environment(\.markTabReselectStop, TabReselectStopAction { depth in
            reselectStop = depth
        })
        // Before the split view is first built, which waits on it.
        .onAppear { restore() }
        .onChange(of: path) {
            savedPath = Self.encoded(path)
            // Backed out past it, so it no longer stops anything.
            if let reselectStop, path.count < reselectStop {
                self.reselectStop = nil
            }
        }
        .onChange(of: selectedThread) { savedThread = selectedThread.flatMap { try? JSONEncoder().encode($0) } }
        .onChange(of: linkRouter?.pending, initial: true) {
            guard opensRoutedLinks, let link = linkRouter?.pending else { return }
            linkRouter?.pending = nil
            open(link)
        }
        .onChange(of: tabReselections) { returnToStart() }
    }

    private var splitView: some View {
        NavigationSplitView(preferredCompactColumn: $preferredCompactColumn) {
            NavigationStack(path: $path) {
                root()
                    // Only beside a detail column: collapsed, the leading
                    // column is the whole screen and keeps the phone's styling.
                    .environment(\.isSidebarColumnRoot, horizontalSizeClass == .regular)
            }
            // Never narrower than an iPhone's screen, which story rows and the
            // profile's header and tab pills are laid out for; the system may
            // still narrow it where the window can't fit both columns.
            .navigationSplitViewColumnWidth(
                min: Self.minimumLeadingWidth,
                ideal: min(Self.idealLeadingWidth, maximumLeadingWidth),
                max: maximumLeadingWidth
            )
        } detail: {
            NavigationStack(path: $detailPath) {
                Group {
                    if let selectedThread {
                        StoryDetailsView(from: selectedThread, path: $detailPath)
                            // A fresh view per thread, so one thread's loaded
                            // state and scroll position don't carry into the next.
                            .id(selectedThread)
                    } else {
                        ContentUnavailableView(
                            "No Story Selected",
                            systemImage: "text.bubble",
                            description: Text("Choose a story's comments to read them here.")
                        )
                    }
                }
                .detailColumnActions(path: $detailPath)
                .navigationDestination(for: ItemNavigation.self) { navigation in
                    StoryDetailsView(from: navigation, path: $detailPath)
                        .detailColumnActions(path: $detailPath)
                }
            }
        }
    }

    /// Answers a tap on the tab's own tab-bar item, going back a step at a
    /// time: first out of the thread, then back down the leading column to
    /// the story feed — or the tab's first page, without one — then up to the
    /// top of that page. Further taps do nothing. The system does none of this
    /// for a tab whose root is a split view rather than a navigation stack.
    ///
    /// Beside a detail column, the thread open there stays, as the detail
    /// column's root; only the pages pushed above it go.
    private func returnToStart() {
        // Collapsed, the thread sits over the list as the detail column; the
        // split view sets this back to `.sidebar` itself when it's popped.
        let isThreadOverList = horizontalSizeClass == .compact && preferredCompactColumn == .detail
        if isThreadOverList || !detailPath.isEmpty {
            detailPath = NavigationPath()
            preferredCompactColumn = .sidebar
            return
        }
        let stop = min(reselectStop ?? 0, path.count)
        if path.count > stop {
            path.removeLast(path.count - stop)
        } else {
            scrollToTopRequests += 1
        }
    }

    /// Shows a thread, or another page, in the detail column.
    private func open(_ thread: ItemNavigation) {
        selectedThread = thread
        detailPath = NavigationPath()
        // Collapsed, this is what pushes the thread over the list.
        preferredCompactColumn = .detail
    }

    /// Puts back the pages and thread saved by an earlier launch. A page that
    /// no longer decodes — saved by an older version — is simply left out.
    private func restore() {
        guard !hasRestored else { return }
        hasRestored = true
        if let data = savedPath,
           let representation = try? JSONDecoder().decode(NavigationPath.CodableRepresentation.self, from: data) {
            path = NavigationPath(representation)
        }
        // A link opened from outside the app wins over where it was left.
        if selectedThread == nil, let data = savedThread,
           let thread = try? JSONDecoder().decode(ItemNavigation.self, from: data) {
            open(thread)
        }
    }

    /// The path, as scene storage keeps it; `nil` if a page on it can't be saved.
    private static func encoded(_ path: NavigationPath) -> Data? {
        path.codable.flatMap { try? JSONEncoder().encode($0) }
    }
}

extension View {
    /// Sets a `List` on the grouped background when it's the root of a split
    /// view's leading column, so the sidebar reads as its own pane beside the
    /// white content. Elsewhere the list keeps its own background.
    func sidebarColumnBackground() -> some View {
        modifier(SidebarColumnBackgroundModifier())
    }

    /// Scrolls this list back to the row identified by `topID` when its tab is
    /// tapped again with the list showing. By row rather than by offset, as a
    /// `List` doesn't follow a `ScrollPosition`; a `ScrollView` page that keeps
    /// a `ScrollPosition` of its own reads `scrollToTopRequests` itself.
    func scrollsToTopOnRequest(_ topID: (some Hashable)?) -> some View {
        modifier(ScrollToTopModifier(topID: topID))
    }
}

private struct ScrollToTopModifier<ID: Hashable>: ViewModifier {
    let topID: ID?
    @Environment(\.scrollToTopRequests) private var scrollToTopRequests

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: scrollToTopRequests) {
                    guard let topID else { return }
                    withAnimation { proxy.scrollTo(topID, anchor: .top) }
                }
        }
    }
}

private struct SidebarColumnBackgroundModifier: ViewModifier {
    @Environment(\.isSidebarColumnRoot) private var isSidebarColumnRoot

    func body(content: Content) -> some View {
        if isSidebarColumnRoot {
            content
                .scrollContentBackground(.hidden)
                .background(.themeGroupedBackground)
        } else {
            content
        }
    }
}

private extension View {
    /// The detail column's own navigation: threads opened within it push onto
    /// its stack, as do links to Hacker News, and other links open the browser
    /// from it.
    func detailColumnActions(path: Binding<NavigationPath>) -> some View {
        inAppBrowser(path: path)
            // Re-taps of the tab scroll only the leading column.
            .environment(\.scrollToTopRequests, 0)
            .environment(\.markTabReselectStop, TabReselectStopAction { _ in })
            .environment(\.openThread, OpenThreadAction { thread, path in
                path.wrappedValue.append(thread)
            })
            .columnDivider()
    }

    /// The line between the columns, which the system doesn't draw here — and
    /// both are white once a story list is pushed in the leading one.
    ///
    /// Drawn by each detail page, because those are the pages this view builds:
    /// the leading column's are declared by its root, and a page pushed there
    /// sits outside any overlay on the column's stack. The detail column runs
    /// underneath the sidebar, with the sidebar's width as its leading safe
    /// area, so the line keeps to that inset to land on the boundary. Vertically
    /// it runs the full height.
    func columnDivider() -> some View {
        overlay(alignment: .leading) {
            ColumnDivider()
                .ignoresSafeArea(edges: .vertical)
        }
    }
}

/// A vertical separator heavier than a `Divider`'s one-pixel hairline, so the
/// boundary between the columns reads more clearly than the separators within
/// them.
private struct ColumnDivider: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    var body: some View {
        // Collapsed, the detail page is the whole screen, with no column
        // beside it to divide from.
        if horizontalSizeClass == .regular {
            Rectangle()
                .fill(Color(.separator))
                .frame(width: 2.5)
        }
    }
}
