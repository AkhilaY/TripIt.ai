import SwiftUI

@main
struct TripItApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var session = Session()
    @State private var store = Store()

    init() {
        Monitoring.start()
        Theme.applyAppearance()
        Task.detached(priority: .background) { SceneCache.clearOldBuilds() }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(session)
                .environment(store)
                .tint(Theme.accent)
                .font(Theme.text(.body))
        }
    }
}

/// Light, Dark, or the phone's setting (Profile → Appearance).
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    static let key = "appearance"
    var id: String { rawValue }
    var label: String { self == .system ? "System" : self == .light ? "Light" : "Dark" }
    var scheme: ColorScheme? { self == .light ? .light : self == .dark ? .dark : nil }
}

struct RootView: View {
    @Environment(Session.self) private var session
    @Environment(Store.self) private var store
    @AppStorage(Appearance.key) private var appearance: Appearance = .light
    @AppStorage(RootView.pendingJoinKey) private var pendingJoin = ""
    static let pendingJoinKey = "pendingJoin"

    @State private var launching = true  // the departure-board opening, once per launch
    @State private var arrived = false  // the board is lifting away, so the first screen comes in

    var body: some View {
        ZStack {
        Group {
            switch session.phase {
            case .checking:
                ZStack { Theme.background.ignoresSafeArea(); ProgressView() }
            case .signedOut:
                WelcomeView()
            case .signedIn:
                MainTabs()
            }
        }
            if launching {
                LaunchBoard(onLift: { arrived = true }, onDone: { launching = false })
                    .zIndex(1)
            }
        }
        .environment(\.arrived, arrived)
        // The welcome screen sits on dark scenery, so it (and its sign-in sheet) is always dark.
        .preferredColorScheme(session.phase == .signedOut ? .dark : appearance.scheme)
        // An invite link (https://…/join/… or traveledit://join?token=…). Kept until it's answered, through signing in too;
        // the welcome screen and the tabs each show it.
        .onOpenURL { url in
            if let token = TripInvite.token(in: url) { pendingJoin = token }
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
            if let token = activity.webpageURL.flatMap(TripInvite.token(in:)) { pendingJoin = token }
        }
        .task { await session.restore() }
        .onReceive(NotificationCenter.default.publisher(for: API.signedOut)) { _ in
            session.signOutLocally()
        }
        .onChange(of: session.phase) { _, phase in
            if phase != .signedIn { store.reset() }
        }
    }
}
