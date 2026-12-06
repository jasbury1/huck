//
//  ContentView.swift
//  Huck
//
//  Created by James Asbury on 12/22/25.
//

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

    /// The comments the reader has posted from the app, held until the APIs
    /// have them — observed by the thread and the profile, which show them
    /// in the meantime.
    @State private var postedCommentStore: PostedCommentStore

    /// The query driving the search tab. Held here, at the tab view, so the
    /// search tab can adopt the system's separated search-button appearance.
    @State private var searchText = ""

    @Environment(\.scenePhase) private var scenePhase

    /// The tab on screen, kept in scene storage so the app reopens where it
    /// was left.
    @SceneStorage("selectedTab") private var selectedTab = AppTab.feed

    /// Taps on each tab's item made while it was already selected, handed to
    /// the tab as `tabReselections`.
    @State private var reselections: [AppTab: Int] = [:]

    /// The tab view's selection. The tab view sets it again when the selected
    /// tab's item is tapped, which is how a re-tap is told from a switch.
    private var tabSelection: Binding<AppTab> {
        Binding {
            selectedTab
        } set: { tab in
            if tab == selectedTab {
                reselections[tab, default: 0] += 1
            }
            selectedTab = tab
        }
    }

    /// Links opened from outside the app, which the Feed tab opens.
    @State private var linkRouter = LinkRouter.shared

    /// The theme, chosen in Settings. Applied here at the root of the window's
    /// content so it reaches every tab, and every sheet and popover presented
    /// from them — those follow the window's scheme, not the view they were
    /// presented from.
    @AppStorage(AppTheme.storageKey) private var appTheme = AppTheme.default

    /// Which side story thumbnails sit on, and how large they are, chosen in
    /// Settings.
    @AppStorage(ThumbnailPosition.storageKey) private var thumbnailPosition: ThumbnailPosition = .left
    @AppStorage(ThumbnailSize.storageKey) private var thumbnailSize: ThumbnailSize = .large

    /// Debug mode, switched on in Settings. Re-checked against the build, so a
    /// setting left on while developing never shows the tab in a release build.
    @AppStorage(DebugMode.enabledKey) private var isDebugModeEnabled = false
    private var showsDebugTab: Bool {
        isDebugModeEnabled && DebugMode.isAvailable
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
        _postedCommentStore = State(initialValue: PostedCommentStore(api: api))
    }

    var body: some View {
        TabView(selection: tabSelection) {
            // These two are split views, which the system doesn't take back
            // to their first page on a re-tap, as it does a navigation stack.
            // They're told of the re-tap and do it themselves.
            Tab("Feed", systemImage: "newspaper.fill", value: .feed) {
                FeedView()
                    .tint(.primary)
                    .environment(\.tabReselections, reselections[.feed, default: 0])
            }
            Tab("Account", systemImage: "person.circle", value: .account) {
                AccountView()
                    .tint(.primary)
                    .environment(\.tabReselections, reselections[.account, default: 0])
            }
            Tab("Settings", systemImage: "gearshape", value: .settings) {
                SettingsView()
                    .tint(.primary)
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
        // The theme's accent is the tab bar's selection color. Each tab's
        // content is tinted primary instead, because that's what its
        // navigation chrome follows: toolbar buttons, and the buttons of any
        // alert shown inside it. Alerts read the tint at their navigation
        // stack, not where they're declared, so this is the only level a
        // neutral Cancel can be set from — and it matches iOS's monochrome
        // Liquid Glass bars. Content that should take the accent (links,
        // toggles) is tinted where it's drawn.
        .themeTint()
        .preferredColorScheme(appTheme.theme.colorScheme)
        .environment(\.theme, appTheme.theme)
        // Read once here rather than in every story row, and applied at the
        // root, as split view columns take their environment from above the
        // split view rather than from their stacks.
        .environment(\.thumbnailPosition, thumbnailPosition)
        .environment(\.thumbnailSize, thumbnailSize)
        .environment(\.hackerNews, api)
        .environment(session)
        .environment(interactionStore)
        .environment(interactionSync)
        .environment(recentlyViewedStore)
        .environment(collectionsStore)
        .environment(blockedUsersStore)
        .environment(postedCommentStore)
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
        // The Debug tab going away once it's switched off leaves the reader
        // on the feed.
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
            await api.warmLaunchFeeds(includingThumbnails: thumbnailSize != .hidden)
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
        // Collections re-merge too, in case iCloud changed them while suspended.
        // `onChange` doesn't fire for the initial phase, so this doesn't double
        // up with `.task` or the stores' launch work.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .active else { return }
            session.refresh()
            Task { await interactionSync.refresh() }
            collectionsStore.syncWithCloud()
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
