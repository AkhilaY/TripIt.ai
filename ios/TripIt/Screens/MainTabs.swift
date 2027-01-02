import SwiftUI

struct MainTabs: View {
    @State private var router = Router()
    @Environment(Store.self) private var store
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(RootView.pendingJoinKey) private var pendingJoin = ""

    @State private var pager = Pager()
    @State private var opened: Set<AppTab> = [.home]  // tabs are built the first time they're opened, then kept
    @State private var keyboardUp = false
    @State private var searching = false
    @State private var adding = false  // the + menu

    private var tabs: [BottomBar.Item] {
        var items: [BottomBar.Item] = [
            .init(tab: .home, title: "Home", symbol: "house"),
            .init(tab: .edits, title: "Edits", symbol: "book.pages"),
            .init(tab: .library, title: "Library", symbol: "bookmark"),
            .init(tab: .calendar, title: "Plans", symbol: "calendar"),  // Calendar and Bookings in one
        ]
        if !store.featuresOff.contains("concierge") { items.append(.init(tab: .concierge, title: "Concierge", symbol: "bubble.left.and.bubble.right")) }
        return items
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                tabStack(.home) { NavigationStack(path: $router.home) { HomeView().withRoutes() } }
                tabStack(.edits) { NavigationStack(path: $router.edits) { EditsTabView().withRoutes() } }
                tabStack(.library) { NavigationStack(path: $router.library) { LibraryView().withRoutes() } }
                tabStack(.calendar) { NavigationStack(path: $router.calendar) { PlansView().withRoutes() } }
                tabStack(.bookings) { NavigationStack(path: $router.bookings) { BookingsView().withRoutes() } }
                if !store.featuresOff.contains("concierge") {
                    tabStack(.concierge) { NavigationStack(path: $router.concierge) { ConciergeView().withRoutes() } }
                }
            }
            .tint(Theme.accent)
            .background(PagerSwipe(pager: pager, enabled: { router.atRoot && !keyboardUp }) { tab in
                Haptics.tap()
                router.tab = tab
            })
            .background(Theme.background.ignoresSafeArea(edges: .top))
            // The page sits on the black bar like a card: square at the top, rounded where it meets the bar.
            // The corners are drawn over the page: cutting the page itself would mean redrawing all of it on every frame.
            .overlay(alignment: .bottom) {
                BarCorners(radius: keyboardUp ? 0 : 28).fill(.black, style: FillStyle(eoFill: true))
                    .frame(height: 60).allowsHitTesting(false).accessibilityHidden(true)
            }
            .modifier(ToastOverlay())
            if !keyboardUp {
                BottomBar(items: tabs, selected: router.tab, pager: pager, onSelect: select, onSearch: { searching = true },
                          onAdd: { adding = true })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .background(Color.black.ignoresSafeArea())
        .animation(.easeOut(duration: 0.2), value: keyboardUp)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in keyboardUp = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in keyboardUp = false }
        .onChange(of: router.tab) { _, tab in
            opened.insert(tab)
            pager.show(tab)
        }
        .onChange(of: tabs.map(\.tab), initial: true) { _, order in pager.order = order }
        // Build the other tabs one by one while nothing moves, so the first swipe to each starts smoothly.
        .task(id: store.loaded) {
            guard store.loaded else { return }
            try? await Task.sleep(for: .seconds(1))
            for tab in pager.order where !opened.contains(tab) {
                while pager.moving, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                if Task.isCancelled { return }
                opened.insert(tab)
                try? await Task.sleep(for: .milliseconds(350))
            }
        }
        .onChange(of: (pager.near == .edits && router.edits.isEmpty) || router.onDarkTrip, initial: true) { _, cover in ClockStyle.set(light: cover) }
        .onDisappear { ClockStyle.set(light: false) }
        .sheet(isPresented: $searching) {
            SearchSheet { route in router.push(route) }
                .environment(store)
                .tint(Theme.accent)
        }
        .environment(router)
        .sheet(isPresented: $router.showProfile) {
            NavigationStack(path: $router.profilePath) { ProfileView().withRoutes() }
                .environment(router).environment(store).environment(session)
                .modifier(ToastOverlay())
                .tint(Theme.accent)
        }
        .sheet(item: $router.addRequest) { request in
            AddPlaceSheet(request: request)
                .environment(router).environment(store)
                .tint(Theme.accent)
        }
        .modifier(AddMenu(adding: $adding, store: store, router: router))
        .modifier(Onboarding(store: store, router: router))
        .sheet(item: $router.bookingRequest) { request in
            BookingSheet(request: request)
                .environment(router).environment(store)
                .modifier(ToastOverlay())
                .tint(Theme.accent)
        }
        .sheet(item: Binding(get: { store.reviewJob }, set: { store.reviewJob = $0 })) { job in
            SaveReviewSheet(job: job)
                .environment(router).environment(store)
                .modifier(ToastOverlay())
                .tint(Theme.accent)
        }
        .sheet(item: Binding(get: { store.paywall }, set: { store.paywall = $0 })) { request in
            PaywallView(request: request)
                .environment(router).environment(store)
                .tint(Theme.accent)
        }
        .modifier(InviteCue(before: {
            searching = false
            adding = false
            router.showProfile = false
            router.addRequest = nil
            router.bookingRequest = nil
            store.reviewJob = nil
            store.paywall = nil
        }, sheet: { invite, close in
            InviteSheet(token: invite.token, signedIn: true, onClose: close, onJoined: { trip in
                router.home = [.trip(id: trip.id)]
                router.tab = .home
                store.show("You're planning \(trip.name) together")
            })
            .environment(store)
            .tint(Theme.accent)
        }))
        .task {
            Purchases.shared.start(store: store)
            await store.refresh()  // the saved copy shows meanwhile
            await Push.shared.registerIfAllowed()
            await Purchases.shared.refresh(store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            // Not while Apple's payment sheet is up: it takes the focus and gives it back mid-purchase.
            if phase == .active, store.loaded, !Purchases.shared.busy { Task { await store.refresh() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: Push.opened)) { note in
            guard let url = note.object as? String else { return }
            // A finished import: review its places rather than just listing them.
            if let reel = URLComponents(string: url.replacingOccurrences(of: "#/saved", with: "saved"))?.queryItems?.first(where: { $0.name == "reel" })?.value {
                Task {
                    await store.refresh()
                    if let job = store.jobs.first(where: { $0.reelId == reel }) { store.reviewJob = job } else { router.open(url) }
                }
            } else {
                router.open(url)
            }
        }
        .onOpenURL { url in
            if let token = TripInvite.token(in: url) { pendingJoin = token; return }
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            if url.host == "upgrade" {
                // From the share sheet when the month's free video saves are used up
                let link = query.first(where: { $0.name == "url" })?.value
                if let link { PendingLink.keep(link) }
                store.paywall = PaywallRequest(link: link, message: nil)
            } else if url.host == "review", let id = query.first(where: { $0.name == "job" })?.value {
                // "Review places" in the share sheet once an import is done
                Task {
                    await store.refresh()
                    if let job = store.jobs.first(where: { $0.id == id }) { store.reviewJob = job }
                }
            } else if let link = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value {
                router.addRequest = Router.AddRequest(text: link)
            } else if let fragment = url.fragment {
                router.open("#" + fragment)
            }
        }
    }

    /// One tab's screens, kept alive (with their scroll position and pushed pages) while another tab is open.
    @ViewBuilder private func tabStack<Content: View>(_ tab: AppTab, @ViewBuilder content: () -> Content) -> some View {
        if opened.contains(tab) || router.tab == tab || pager.to == tab {
            content()
                .modifier(PageSlot(tab: tab, pager: pager))
                .allowsHitTesting(router.tab == tab)
                .accessibilityHidden(router.tab != tab)
        }
    }

    /// Tapping the open tab again goes back to its first page.
    private func select(_ tab: AppTab) {
        Haptics.tap()
        if router.tab == tab {
            withAnimation {
                switch tab {
                case .home: router.home = []
                case .edits: router.edits = []
                case .library: router.library = []
                case .calendar: router.calendar = []
                case .bookings: router.bookings = []
                case .concierge: router.concierge = []
                }
            }
        } else {
            router.tab = tab
        }
    }
}

/// What's left of a strip at the page's bottom outside its rounded corners.
private struct BarCorners: Shape {
    var radius: CGFloat
    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(UnevenRoundedRectangle(bottomLeadingRadius: radius, bottomTrailingRadius: radius, style: .continuous).path(in: rect))
        return path
    }
}

/// The black bar under every tab, as in the design: a search field for your saved places, a round white + to save
/// a link or a place, then the tabs in white (open) and grey.
struct BottomBar: View {
    struct Item: Identifiable {
        let tab: AppTab
        let title: String
        let symbol: String
        var id: AppTab { tab }
    }

    let items: [Item]
    let selected: AppTab
    let pager: Pager
    let onSelect: (AppTab) -> Void
    let onSearch: () -> Void
    let onAdd: () -> Void

    private static let grey = Color(red: 0.557, green: 0.541, blue: 0.525)  // #8E8A86

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 10) {
                Button(action: onSearch) {
                    HStack(spacing: 10) {
                        Image(systemName: "magnifyingglass").font(.system(size: 15, weight: .light))
                        Text("Search your places").font(Theme.text(.subheadline))
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(Color(red: 0.604, green: 0.584, blue: 0.565))  // #9A9590
                    .padding(.horizontal, 16)
                    .frame(height: 40)
                    .background(Color(red: 0.118, green: 0.118, blue: 0.118), in: Capsule())  // #1E1E1E
                    .contentShape(Capsule())
                }
                .buttonStyle(PressStyle())
                Button(action: onAdd) {
                    Image(systemName: "plus").font(.system(size: 18, weight: .light))
                        .foregroundStyle(Color(red: 0.098, green: 0.067, blue: 0.043))
                        .frame(width: 40, height: 40)
                        .background(Color.white, in: Circle())
                        .shadow(color: .white.opacity(0.2), radius: 7)
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("Save a link or a place")
            }
            HStack(spacing: 0) {
                ForEach(items) { item in
                    let on = item.tab == selected
                    Button { onSelect(item.tab) } label: {
                        VStack(spacing: 3) {
                            Image(systemName: item.symbol).font(.system(size: 17, weight: .light))
                            Text(item.title).font(Theme.text(.caption, weight: on ? .medium : .regular)).kerning(0.5)
                        }
                        .foregroundStyle(on ? Color.white : Self.grey)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(PressStyle())
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            .animation(.easeOut(duration: 0.2), value: selected)
            .background { TabHighlight(pager: pager, count: items.count) }
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, -6)  // the tabs sit a little into the home-indicator area, as system tab bars do
        .background(Color.black)
        .environment(\.colorScheme, .dark)
    }
}

/// The soft grey shape behind the open tab, which slides along with the pages.
private struct TabHighlight: View {
    let pager: Pager
    let count: Int

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width / CGFloat(max(1, count))
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.white.opacity(0.14))
                .padding(.horizontal, 7)
                .frame(width: width, height: geo.size.height + 4)
                .offset(x: width * min(pager.position, CGFloat(count - 1)), y: -2)
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Lets this stack push any of the app's screens.
    func withRoutes() -> some View {
        navigationDestination(for: Route.self) { route in
            RouteView(route: route)
        }
    }

    /// The calendar on the left and your profile on the right, like the web app's main screens.
    func rootToolbar(add: Bool = false) -> some View {
        modifier(RootToolbar(add: add))
    }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .place(let id, let tripId): PlaceView(placeId: id, tripId: tripId)
        case .trip(let id): TripView(tripId: id)
        case .folder(let id): FolderView(folderId: id)
        case .city(let name): CityView(city: name)
        case .cities: AllCitiesView()
        case .map: MapTab()
        case .backIssue(let issue): BackIssueView(issue: issue)
        case .imports: ImportsView()
        case .reel(let id): ReelPlacesView(reelId: id)
        case .menu(let placeId): MenuView(placeId: placeId)
        case .editPlace(let tripId, let editId, let entryId): EditPlaceView(tripId: tripId, editId: editId, entryId: entryId)
        case .bookings(let tripId): BookingsView(tripId: tripId)
        case .edit(let tripId, let editId): EditView(tripId: tripId, editId: editId)
        case .savedEdit(let edit): SavedEditView(edit: edit)
        case .today(let tripId, let day): TodayView(tripId: tripId, day: day)
        case .packing(let tripId): PackingView(tripId: tripId)
        case .events(let tripId): EventsView(tripId: tripId)
        case .calendar: CalendarView()
        case .taste: TasteView()
        case .people: PeopleAdminView()
        case .usage: UsageView()
        }
    }
}

private struct RootToolbar: ViewModifier {
    let add: Bool
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if add {
                    Button { router.addRequest = Router.AddRequest() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("Add a place")
                }
                Button { router.showProfile = true } label: { Image(systemName: "person.crop.circle") }
                    .accessibilityLabel("Profile and settings")
            }
        }
    }
}


/// The + button's menu: add a place, start a trip, or make a list.
private struct AddMenu: ViewModifier {
    @Binding var adding: Bool
    // Passed in, not read from the environment: this sits outside the views that are given them.
    let store: Store
    let router: Router
    @State private var newTrip = false
    @State private var newList = false
    @State private var listName = ""

    func body(content: Content) -> some View {
        content
            .confirmationDialog("Add", isPresented: $adding) {
                Button("Add a place") { router.addRequest = Router.AddRequest() }
                Button("New trip") { newTrip = true }
                Button("New list") { listName = ""; newList = true }
            }
            .sheet(isPresented: $newTrip) { NewTripSheet(placeIds: [], folderId: nil).environment(store).environment(router) }
            .alert("New list", isPresented: $newList) {
                TextField("e.g. Date night", text: $listName)
                Button("Cancel", role: .cancel) {}
                Button("Create") { create() }
            }
    }

    private func create() {
        let name = listName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        Task {
            if let folder = await store.createFolder(name) {
                router.tab = .library
                router.push(.folder(id: folder.id))
            }
        }
    }
}
