import SwiftUI

/// Trip → Places: everything on the trip by kind, the trip's edits, and shortcuts to bookings and packing.
struct TripPlaces: View {
    let trip: TripDetail
    @Binding var librarySheet: LibrarySheet?
    let hero: TripHero
    var top: AnyView?  // the room for the trip's header, as the list's first row
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @State private var person: String?  // showing only what they saved

    /// Everyone who saved a place on this trip, with how many: you last. Empty unless there are at least two.
    private func savers(_ places: [Place]) -> [(who: PersonRef, count: Int)] {
        let groups: [String: [PersonRef]] = Dictionary(grouping: places.compactMap(\.savedBy), by: \.userId)
        guard groups.count > 1 else { return [] }
        var all: [(who: PersonRef, count: Int)] = []
        for group in groups.values { all.append((who: group[0], count: group.count)) }
        all.sort { a, b in
            if a.who.you != b.who.you { return b.who.you }
            return a.count != b.count ? a.count > b.count : a.who.name < b.who.name
        }
        return all
    }

    var body: some View {
        let suggested = trip.places.filter(\.suggested)
        let together = trip.places.filter { !$0.suggested }
        let savers = self.savers(together)
        let person = savers.contains { $0.who.userId == self.person } ? self.person : nil
        let mine = person == nil ? together : together.filter { $0.savedBy?.userId == person }
        List {
            // The trip's header and the Places / Plan / Map switch, which scroll away with the list.
            if let top {
                Section { top.listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden) }
            }
            if !trip.isLocal {
                Section { PeopleRow(trip: trip) }
                Section {
                    shortcut("airplane", Theme.blue, "Bookings",
                             trip.bookings.isEmpty ? "Flights, stays and tables" : Fmt.plural(trip.bookings.count, "booking"),
                             .bookings(tripId: trip.id))
                    shortcut("suitcase.fill", Theme.teal, "Packing list", "Made for the weather and your plans", .packing(tripId: trip.id))
                    if Features.isOn("events") {
                        shortcut("music.mic", Category.event.color, "What's on", "Events while you're there", .events(tripId: trip.id))
                    }
                }
            }
            Section {
                Button { router.addRequest = Router.AddRequest(tripId: trip.id) } label: { Label("Search for a place to add", systemImage: "magnifyingglass") }
                Button { addFromSaved() } label: { Label("Add from saved", systemImage: "plus.circle.fill") }
            }
            if !savers.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            personChip("Everyone", nil, together.count, isOn: person == nil)
                            ForEach(savers, id: \.who.userId) { saver in
                                personChip(saver.who.you ? "You" : saver.who.first, saver.who, saver.count, isOn: person == saver.who.userId)
                            }
                        }
                        .padding(.horizontal, 20).padding(.vertical, 4)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                }
            }
            if trip.places.isEmpty {
                EmptyState(symbol: "mappin.slash", title: "No places on this trip yet",
                           text: "Add places from everything you've saved, or from one of your lists.")
                    .listRowBackground(Color.clear)
            }
            if !suggested.isEmpty {
                Section {
                    ForEach(suggested) { place in
                        HStack {
                            NavigationLink(value: Route.place(id: place.id, tripId: trip.id)) {
                                VStack(alignment: .leading, spacing: 4) {
                                    PlaceRow(place: place, showDay: true)
                                    if let note = place.suggestionNote {
                                        Text(note).font(Theme.text(.footnote)).italic().foregroundStyle(Theme.secondary)
                                    }
                                }
                            }
                        }
                        .swipeActions(edge: .leading) {
                            Button {
                                Task {
                                    await store.tripCall("POST", "/v1/trips/\(trip.id)/places/\(place.id)/keep")
                                    await store.reloadPlaces()
                                    store.show("Kept, and added to your saved places")
                                }
                            } label: { Label("Keep", systemImage: "bookmark.fill") }
                            .tint(Theme.gold)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await store.removeFromTrip(trip.id, place.id); store.show("Suggestion removed") }
                            } label: { Label("Remove", systemImage: "xmark") }
                        }
                    }
                } header: {
                    Text("Suggested for quiet days · \(suggested.count)")
                } footer: {
                    EmptyView()
                }
            }
            ForEach(Category.allCases) { category in
                let list = mine.filter { Category($0.category) == category }
                    .sorted { $0.mustDo != $1.mustDo ? $0.mustDo : $0.mentionCount > $1.mentionCount }
                if !list.isEmpty {
                    Section {
                        ForEach(list) { place in
                            NavigationLink(value: Route.place(id: place.id, tripId: trip.id)) {
                                PlaceRow(place: place, showCategory: false, showDay: true, people: true)
                            }
                            .swipeActions(edge: .leading) {
                                Button { Task { await store.toggleStar(place) } } label: {
                                    Label(place.mustDo ? "Unstar" : "Star", systemImage: place.mustDo ? "star.slash" : "star.fill")
                                }
                                .tint(Theme.gold)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    Task { await store.removeFromTrip(trip.id, place.id); store.show("Removed from the trip. It's still saved.") }
                                } label: { Label("Remove", systemImage: "minus.circle") }
                            }
                        }
                    } header: {
                        HStack(spacing: 8) {
                            CategoryTile(category: category, size: 22)
                            Text(category.label).font(Theme.serif(20)).foregroundStyle(Theme.label).textCase(nil)
                            Text("\(list.count)").foregroundStyle(Theme.secondary)
                        }
                        .stickyListHeader()
                    }
                }
            }
            if !trip.reels.isEmpty {
                Section("Saved from") {
                    ForEach(trip.reels) { reel in
                        Button { Links.open(URL(string: reel.url)) } label: {
                            HStack(spacing: 12) {
                                SymbolTile(symbol: JobRow.symbol(for: reel.url), color: Theme.indigo)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(reel.title).foregroundStyle(Theme.label).lineLimit(2)
                                    Text([reel.creator.map { "@\($0)" }, Fmt.plural(reel.placeCount, "place")].compactMap { $0 }.joined(separator: " · "))
                                        .font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)  // its headers stay at the top while their places scroll
        .scrollContentBackground(.hidden)  // the trip's photo and page are drawn behind the list
        .scrolls(hero)
        .animation(.snappy, value: trip.places.map(\.id))
    }

    private func personChip(_ label: String, _ who: PersonRef?, _ count: Int, isOn: Bool) -> some View {
        Button {
            Haptics.tap()
            withAnimation(.snappy) { person = who?.userId }
        } label: {
            HStack(spacing: 6) {
                if let who { MiniFace(name: who.name, you: who.you && !isOn) }
                Text(who == nil ? label : "\(label) \(count)").font(Theme.text(.subheadline))
            }
            .foregroundStyle(isOn ? Theme.accentInk : Theme.label)
            .padding(.leading, who == nil ? 14 : 9).padding(.trailing, 14).frame(height: 36)
            .background(isOn ? Theme.accent : .clear, in: Capsule())
            .overlay(Capsule().strokeBorder(isOn ? .clear : Theme.chipBorder))
            .contentShape(Capsule())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(who == nil ? "Everyone's places" : "\(Fmt.plural(count, "place")) saved by \(label)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func shortcut(_ symbol: String, _ color: Color, _ title: String, _ subtitle: String, _ route: Route) -> some View {
        Button { router.push(route) } label: {
            HStack(spacing: 12) {
                SymbolTile(symbol: symbol, color: color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.label)
                    Text(subtitle).font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(Theme.text(.footnote)).foregroundStyle(Theme.tertiary)
            }
        }
    }

    private func addFromSaved() {
        let tripId = trip.id
        librarySheet = .pick(title: "Add to \(trip.name)", exclude: Set(trip.places.map(\.id)), confirm: "Add", onDone: { ids in
            await store.addToTrip(tripId, ids)
            store.show("Added \(Fmt.plural(ids.count, "place"))")
        })
    }
}

/// The trip's edits: magazine-style picks mixing your saved places with ones publications recommend.
struct EditsRail: View {
    let trip: TripDetail
    @Environment(Router.self) private var router
    @Environment(Store.self) private var store
    @State private var edits: TripEdits?
    @State private var refreshing = false

    var body: some View {
        Section {
            if let edits, !edits.edits.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(alignment: .top, spacing: 12) {
                        ForEach(edits.edits) { edit in
                            Button { router.push(.edit(tripId: trip.id, editId: edit.id)) } label: { EditCard(edit: edit) }
                                .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.horizontal, 16)
                }
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                .listRowBackground(Color.clear)
            } else if refreshing {
                HStack { ProgressView(); Text("Curating edits for \(trip.city)…").foregroundStyle(Theme.secondary) }
            } else {
                Text(trip.places.count < 3 ? "Save at least three places here for edits." : "No edits yet.")
                    .foregroundStyle(Theme.secondary)
            }
        } header: {
            HStack {
                Text("The edits").font(Theme.serif(20)).foregroundStyle(Theme.label).textCase(nil)
                Spacer()
                if refreshing { ProgressView().controlSize(.small) }
                else if trip.places.count >= 3 {
                    Button("New edits") { Task { await curate() } }.font(Theme.text(.subheadline)).textCase(nil)
                }
            }
        }
        .task(id: trip.id) { await load() }
    }

    private func load() async {
        guard let fresh: TripEdits = try? await API.shared.get("/v1/trips/\(trip.id)/edits") else { return }
        edits = fresh
        refreshing = fresh.refreshing
        if (fresh.edits.isEmpty || fresh.stale) && !fresh.refreshing && trip.places.count >= 3 { await curate(quiet: true) }
        else if fresh.refreshing { await poll() }
    }

    private func curate(quiet: Bool = false) async {
        do {
            let fresh: TripEdits = try await API.shared.post("/v1/trips/\(trip.id)/edits")
            edits = fresh.edits.isEmpty ? edits : fresh
            refreshing = true
            await poll()
            if !quiet { store.show("New edits are ready") }
        } catch {
            refreshing = false
            if !quiet { store.fail(error) }
        }
    }

    private func poll() async {
        refreshing = true
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(4))
            if Task.isCancelled { return }
            guard let fresh: TripEdits = try? await API.shared.get("/v1/trips/\(trip.id)/edits") else { continue }
            if !fresh.refreshing {
                edits = fresh
                break
            }
        }
        refreshing = false
    }
}

/// An edit as a card: its cover photo, then its title and a line about it.
struct EditCard: View {
    let edit: TripEdit

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            EditTile(caption: Fmt.plural(edit.entries.count, "place") + (edit.newCount > 0 ? " · \(edit.newCount) new" : ""),
                     title: edit.title, seed: edit.id, titleSize: 20)
                .frame(width: 220, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(edit.dek).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).lineLimit(2)
        }
        .frame(width: 220, alignment: .leading)
    }
}
