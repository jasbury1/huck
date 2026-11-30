//
//  ContentView.swift
//  Huck
//
//  Created by James Asbury on 12/22/25.
//

import OSLog
import SwiftUI

struct ContentView: View {
    /// The Hacker News the app talks to, chosen at launch by `HuckApp`.
    private let api: any HackerNewsService

    /// Who is signed in — the root of the per-user object graph, since the
    /// interaction and recently-viewed stores below key their state off it.
    @State private var session: UserSession

    /// App-wide source of truth for per-story interaction state (upvotes, and
    /// later saved/hidden), observed by story views via the environment.
    @State private var interactionStore: InteractionStore

    /// Reconciles that state against the server — at launch, on returning to the
    /// foreground, on sign-in, and on pull-to-refresh. Throttled and coalesced
    /// internally, so call sites can ask freely.
    @State private var interactionSync: InteractionSync

    /// App-wide, per-user record of recently-viewed stories, observed by story
    /// views to grey seen titles and to build the account's "Recently viewed" list.
    @State private var recentlyViewedStore: RecentlyViewedStore

    /// App-wide store of the "Your Collections" lists — kept per device and
    /// synced through iCloud, independent of the HN account — observed by the
    /// home feed's collections section and the story options menu's picker.
    @State private var collectionsStore: CollectionsStore

    /// App-wide store of the users the reader has blocked — kept per device,
    /// independent of the HN account — observed by the feeds and threads that
    /// leave their posts out, and by Settings, where they're unblocked.
    @State private var blockedUsersStore = BlockedUsersStore()

    /// The query driving the search tab. Held here, at the tab view, so the
    /// search tab can adopt the system's separated search-button appearance.
    @State private var searchText = ""

    @Environment(\.scenePhase) private var scenePhase

    /// The tab on screen, kept in scene storage so the app reopens where it
    /// was left.
    @SceneStorage("selectedTab") private var selectedTab = AppTab.feed

    /// Links opened from outside the app, which the Feed tab opens.
    @State private var linkRouter = LinkRouter.shared

    /// The window's size, measured here above the tab view and its columns, to
    /// choose the story row layout once for the whole app.
    @State private var windowSize = CGSize.zero

    /// The light/dark override, chosen in Settings. Applied here at the root of
    /// the window's content so it reaches every tab, and every sheet and popover
    /// presented from them — those follow the window's scheme, not the view they
    /// were presented from.
    @AppStorage(AppAppearance.storageKey) private var appearance: AppAppearance = .system

    /// Which side story thumbnails sit on, chosen in Settings. Automatic
    /// decides from `windowSize`.
    @AppStorage(ThumbnailPosition.storageKey) private var thumbnailPosition: ThumbnailPosition = .automatic

    /// Debug mode, switched on in Settings. Re-checked against the build, so a
    /// setting left on while developing never shows the tab in a release build.
    @AppStorage(DebugMode.enabledKey) private var isDebugModeEnabled = false
    private var showsDebugTab: Bool {
        isDebugModeEnabled && DebugMode.isAvailable
    }

    /// Whether Settings gets a tab of its own, rather than living behind the
    /// Account tab's gear. Only where the tab bar has room to spare: an iPhone
    /// Duo, folded or not and however it's held, puts its tabs in a column down
    /// the trailing edge, and an iPad lays them along the top. SwiftUI reports
    /// the Duo's column as a bottom bar, so it's recognised by the window's
    /// shape instead. Every iPhone is too narrow a shape to qualify, so its
    /// bottom bar keeps three tabs.
    private var showsSettingsTab: Bool {
        windowSize.isSquarerThanPhone
    }

    init(api: any HackerNewsService) {
        self.api = api
        // Built here as one graph rather than defaulting independently: each of
        // these depends on the session, and the sync also writes into the store.
        let session = UserSession(api: api)
        let interactionStore = InteractionStore(session: session, api: api)
        _session = State(initialValue: session)
        _interactionStore = State(initialValue: interactionStore)
        _interactionSync = State(initialValue: InteractionSync(store: interactionStore, session: session))
        _recentlyViewedStore = State(initialValue: RecentlyViewedStore(session: session))
        _collectionsStore = State(initialValue: CollectionsStore())
    }

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Feed", systemImage: "newspaper.fill", value: .feed) {
                FeedView()
                    .tint(.primary)
            }
            // Settings is usually reached from the gear in the Account tab's
            // toolbar; it only becomes a tab where there's room for one.
            Tab("Account", systemImage: "person.circle", value: .account) {
                AccountView()
                    .tint(.primary)
            }
            if showsSettingsTab {
                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    // Already a tab, so there's no sheet for Done to close.
                    SettingsView(showsDoneButton: false)
                        .tint(.primary)
                }
            }
            if showsDebugTab {
                Tab("Debug", systemImage: "ladybug", value: .debug) {
                    DebugView()
                        .tint(.primary)
                }
            }
            // The search field is declared inside this tab, not on the tab view:
            // a `searchable` outside the `TabView` propagates into every tab and
            // puts a search bar in each one's navigation bar. `SearchView`
            // brings its own navigation stack, since opening a result has to
            // push within search rather than into another tab's stack.
            Tab(value: .search, role: .search) {
                SearchView(searchText: $searchText)
                    .tint(.primary)
            }
        }
        // A bottom tab bar on iPhone; at regular widths (iPad, an unfolded
        // iPhone Duo) a top tab bar that can expand into a sidebar.
        .tabViewStyle(.sidebarAdaptable)
        .tabViewSearchActivation(.searchTabSelection)
        // Orange is the tab bar's selection color. Each tab's content is tinted
        // primary instead, because that's what its navigation chrome follows:
        // toolbar buttons, and the buttons of any alert shown inside it. Alerts
        // read the tint at their navigation stack, not where they're declared,
        // so this is the only level a neutral Cancel can be set from — and it
        // matches iOS's monochrome Liquid Glass bars. Content that should be
        // orange (links, toggles) is tinted where it's drawn.
        .tint(.orange)
        .preferredColorScheme(appearance.colorScheme)
        // Measured on a background that ignores the safe area, so it's the
        // whole window and the keyboard rising shouldn't change the answer.
        .background {
            Color.clear
                .ignoresSafeArea()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { newSize in
                    // A window that only got shorter at the same width is the
                    // keyboard, not a new window shape — on a phone it would
                    // push the proportions past the Duo threshold and flip the
                    // thumbnails to the other side while a filter is typed. A
                    // real change of shape (rotating, folding) changes the width.
                    let isKeyboardResize = newSize.width == windowSize.width
                        && newSize.height < windowSize.height
                        && windowSize != .zero
                    Logger.layout.debug("Window \(windowSize.debugDescription, privacy: .public) -> \(newSize.debugDescription, privacy: .public)\(isKeyboardResize ? " (keyboard, ignored)" : "", privacy: .public)")
                    if !isKeyboardResize { windowSize = newSize }
                }
        }
        // Chosen at the root, as split view columns take their environment from
        // above the split view rather than from their stacks.
        .environment(\.storyRowLayout, thumbnailPosition.storyRowLayout(windowSize: windowSize))
        .environment(\.showsSettingsTab, showsSettingsTab)
        .environment(\.hackerNews, api)
        .environment(session)
        .environment(interactionStore)
        .environment(interactionSync)
        .environment(recentlyViewedStore)
        .environment(collectionsStore)
        .environment(blockedUsersStore)
        .environment(linkRouter)
        // `huck://` links. Any that isn't a Hacker News page is ignored, as
        // there's nothing in Huck to show for it.
        .onOpenURL { url in
            linkRouter.open(url)
        }
        // A link from outside opens in the Feed tab's navigation, which takes
        // it from the router.
        .onChange(of: linkRouter.pending) { _, pending in
            if pending != nil { selectedTab = .feed }
        }
        // A tab that's gone — Settings once the window narrows, Debug once
        // it's switched off — leaves the reader on the feed.
        .onChange(of: showsSettingsTab) { _, shows in
            if !shows, selectedTab == .settings { selectedTab = .feed }
        }
        .onChange(of: showsDebugTab) { _, shows in
            if !shows, selectedTab == .debug { selectedTab = .feed }
        }
        // Launch.
        .task {
            await interactionSync.refresh()
        }
        // Warm the main feeds, so the first visit to each is already
        // populated instead of loading on appear.
        .task(priority: .medium) {
            await api.warmLaunchFeeds()
        }
        // Collections changed on the user's other devices, for the app's lifetime.
        .task {
            await collectionsStore.observeCloudChanges()
        }
        // MetricKit's crash and performance reports, for the app's lifetime.
        .task {
            await DiagnosticsStore.shared.observe()
        }
        // Returning to the foreground, where the drift most likely happened —
        // the user may have been on the HN site in between. Re-derive the session
        // first, since the auth cookie may have expired or changed while away.
        // `onChange` doesn't fire for the initial phase, so this doesn't double
        // up with `.task`.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            session.refresh()
            Task { await interactionSync.refresh() }
        }
        // The single reaction to the account changing, however it changed — the
        // gate's login sheet, the Account tab, an expiry noticed on foreground.
        // Every per-user store is re-pointed here, so no login path can leave one
        // behind. Order matters: the stores key their persistence off the session,
        // so reconciling before they reload would write the new account's state
        // into the old account's file.
        .onChange(of: session.account) {
            interactionStore.loadForCurrentUser()
            recentlyViewedStore.adoptGuestHistory()
            Task { await interactionSync.refresh() }
        }
    }
}

#Preview {
    ContentView(api: HackerNewsAPI.live)
}

/// The app's tabs. Stored by name in scene storage, so don't rename them.
enum AppTab: String {
    case feed
    case account
    case settings
    case debug
    case search
}
