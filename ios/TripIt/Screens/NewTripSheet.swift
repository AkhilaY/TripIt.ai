import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// New trip. From nothing it opens on "drop in your confirmations": screenshots, pasted text or a PDF become a trip to
/// check, with its cities, dates and bookings filled in (part of Plus). Planned yourself, or started from saved places, a
/// list or a city: a name, its cities (any number, or none yet) and dates; then the saved places to take, when there are
/// any; then anything already booked. Every step but the name can be left for later.
struct NewTripSheet: View {
    let placeIds: [String]
    let folderId: String?
    @Environment(Store.self) private var store
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss

    struct Stop: Identifiable, Equatable {
        let id = UUID()
        var city: String
        var days: Int
    }

    @State private var step: Int
    private let firstStep: Int
    private static let opening = 0, check = 4  // the steps around the three you fill in yourself
    @State private var stops: [Stop] = []
    @State private var typed = ""
    @State private var name = ""
    @State private var days = 3
    @State private var startDate: Date?
    @State private var endDate: Date?
    @State private var pickingDates = false
    private var hasStart: Bool { startDate != nil }
    private var start: Date { startDate ?? Date() }
    @State private var picked = Set<String>()
    @State private var touched = false
    @State private var filter = PlaceFilter()
    @State private var busy = false
    @State private var error: String?

    /// A booking that was read, kept unless you untick it.
    struct Found: Identifiable {
        let id = UUID()
        let fields: BookingFields
        var on: Bool
    }

    @State private var found: [Found] = []
    @State private var bringSaved = true
    @State private var reading = false
    @State private var shots: [PhotosPickerItem] = []
    @State private var choosingPhotos = false
    @State private var choosingPDF = false
    @State private var pasting = false
    @State private var paywall: PaywallRequest?

    init(placeIds: [String], folderId: String?) {
        self.placeIds = placeIds
        self.folderId = folderId
        firstStep = placeIds.isEmpty && folderId == nil ? Self.opening : 1
        _step = State(initialValue: firstStep)
    }

    /// The trip's length: its dates, else its cities' days added up, else what you set.
    private var totalDays: Int {
        if let s = startDate, let e = endDate { return min(21, max(1, (Calendar.current.dateComponents([.day], from: s, to: e).day ?? 0) + 1)) }
        return stops.isEmpty ? days : min(21, stops.reduce(0) { $0 + $1.days })
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case Self.opening: startPage
                case Self.check: checkPage
                case 1: whereStep
                case 2: placesStep
                default: bookedStep
                }
            }
            .tripBackground()
            .navigationTitle("New trip")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if step != firstStep { Button { back() } label: { Label("Back", systemImage: "chevron.left") } }
                    else { Button("Cancel") { dismiss() } }
                }
                if (1...3).contains(step) {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 5) {
                            ForEach(1...3, id: \.self) { i in
                                Capsule().fill(i <= step ? Theme.accent : Theme.fill).frame(width: 22, height: 4)
                            }
                        }
                        .accessibilityLabel("Step \(step) of 3")
                    }
                }
            }
            .overlay { if busy || reading { busyOverlay } }
            .interactiveDismissDisabled(busy || reading)
            .navigationDestination(isPresented: $pasting) {
                PasteConfirmation { text in
                    pasting = false
                    Task { await read(text: text, images: [], source: "text") }
                }
            }
            .photosPicker(isPresented: $choosingPhotos, selection: $shots, maxSelectionCount: 10, matching: .images)
            .onChange(of: shots) { _, items in
                guard !items.isEmpty else { return }
                shots = []
                Task {
                    reading = true
                    let images = await Confirmations.images(items)
                    reading = false
                    if images.isEmpty { error = "Couldn't open those photos." } else { await read(text: nil, images: images, source: "screenshot") }
                }
            }
            .fileImporter(isPresented: $choosingPDF, allowedContentTypes: [.pdf], allowsMultipleSelection: true) { result in
                guard case .success(let files) = result, !files.isEmpty else { return }
                let parts = files.prefix(5).map { Confirmations.pdf($0, pages: 6) }
                let text = parts.map(\.text).filter { !$0.isEmpty }.joined(separator: "\n\n")
                let images = Array(parts.flatMap(\.images).prefix(10))
                if text.isEmpty && images.isEmpty { error = "Couldn't open that PDF."; return }
                Task { await read(text: text.isEmpty ? nil : text, images: images, source: "text") }
            }
            .sheet(item: $paywall) { PaywallView(request: $0).environment(store) }
            .sheet(isPresented: $pickingDates) {
                DateRangeSheet(start: $startDate, end: $endDate)
                    .presentationDragIndicator(.visible)
            }
        }
        .onAppear(perform: setUp)
    }

    private func setUp() {
        let fromFolder = folderId.map { id in store.places.filter { $0.folderIds.contains(id) }.map(\.id) } ?? []
        picked = Set(placeIds + fromFolder)
        touched = !picked.isEmpty
        let cities = picked.compactMap { store.place($0)?.city }.filter { !$0.isEmpty }
        for city in cities where !stops.contains(where: { PlaceFilter.normalize($0.city) == PlaceFilter.normalize(city) }) {
            stops.append(Stop(city: city, days: 2))
        }
    }

    // MARK: Import

    private enum Source: CaseIterable {
        case screenshots, paste, pdf
        var title: String { switch self { case .screenshots: "Screenshots"; case .paste: "Paste"; case .pdf: "PDF" } }
        var symbol: String { switch self { case .screenshots: "text.viewfinder"; case .paste: "doc.on.clipboard"; case .pdf: "doc.text" } }
    }

    /// Importing is part of Plus; without it, the upgrade screen opens over this one.
    private func open(_ source: Source) {
        error = nil
        Task {
            if store.plan == nil { await store.loadPlan() }
            guard store.plan?.isPlus == true else {
                paywall = PaywallRequest(link: nil, message: "Import a whole trip from screenshots, emails or a PDF with Plus.")
                return
            }
            switch source {
            case .screenshots: choosingPhotos = true
            case .paste: pasting = true
            case .pdf: choosingPDF = true
            }
        }
    }

    private var startPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Where are you going?").font(Theme.serif(28)).foregroundStyle(Theme.label)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 6) {
                    Image(systemName: "doc.on.clipboard").font(.system(size: 26, weight: .light)).padding(.bottom, 6)
                    Text("Drop in your confirmations").font(Theme.serif(19))
                    Text("Flights, hotels, reservations" + (store.plan?.isPlus == true ? "" : " · with Plus"))
                        .font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary)
                    HStack(spacing: 8) {
                        ForEach(Source.allCases, id: \.self) { source in
                            Button { open(source) } label: {
                                VStack(spacing: 9) {
                                    Image(systemName: source.symbol).font(.system(size: 19, weight: .light)).frame(height: 24)
                                    Text(source.title).font(Theme.text(.footnote, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity).frame(height: 78)
                                .background(Theme.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.border))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                    .padding(.top, 16)
                }
                .foregroundStyle(Theme.label)
                .padding(.horizontal, 14).padding(.top, 28).padding(.bottom, 14)
                .frame(maxWidth: .infinity)
                .background(Theme.cell, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(.top, 18)
                if let error {
                    Text(error).font(Theme.text(.footnote)).foregroundStyle(Theme.danger).padding(.top, 12)
                }
                Text("or").font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 18)
                Button { error = nil; withAnimation { step = 1 } } label: {
                    HStack {
                        Text("Plan it yourself").font(Theme.text(.body))
                        Spacer()
                        Image(systemName: "chevron.right").font(Theme.text(.footnote)).foregroundStyle(Theme.tertiary)
                    }
                    .foregroundStyle(Theme.label)
                    .padding(.horizontal, 16).frame(minHeight: 56)
                    .background(Theme.cell, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }
                .buttonStyle(PressStyle())
            }
            .padding(.horizontal, 20).padding(.top, 10).padding(.bottom, 32)
        }
    }

    private func read(text: String?, images: [String], source: String) async {
        guard await AIConsent.shared.ensure() else { return }
        error = nil
        reading = true
        defer { reading = false }
        do {
            let draft: TripDraft = try await API.shared.post("/v1/trips/read", ["text": text.map { String($0.prefix(40000)) }, "images": images])
            guard !draft.bookings.isEmpty || !draft.stops.isEmpty else {
                error = "Couldn't find a trip there. Try another screenshot, or plan it yourself."
                return
            }
            take(draft, source: source)
            Haptics.success()
            withAnimation { step = Self.check }
        } catch let problem as APIError where problem.status == 402 {
            paywall = PaywallRequest(link: nil, message: problem.message)
        } catch { self.error = error.localizedDescription }
    }

    /// Fills the page in. What's there already stays: more cities, dates and bookings are added to it.
    private func take(_ draft: TripDraft, source: String) {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { name = draft.name ?? "" }
        for stop in draft.stops where !stops.contains(where: { PlaceFilter.normalize($0.city) == PlaceFilter.normalize(stop.city) }) {
            stops.append(Stop(city: stop.city, days: stop.days))
        }
        if let s = draft.startDate.flatMap(Fmt.day) {
            let e = Calendar.current.date(byAdding: .day, value: max(0, draft.days - 1), to: s) ?? s
            let first = min(startDate ?? s, s), last = max(endDate ?? startDate ?? e, e)
            if startDate == nil || (Calendar.current.dateComponents([.day], from: first, to: last).day ?? 99) < 21 {
                startDate = first
                endDate = last
            }
        } else if startDate == nil {
            days = draft.days
        }
        for b in draft.bookings where !found.contains(where: { $0.fields.kind.rawValue == b.kind && $0.fields.title == b.title && $0.fields.startAt == b.startAt }) {
            found.append(Found(fields: BookingFields(b, source: source), on: b.warning == nil))  // a quote isn't a booking
        }
    }

    // MARK: Checking what was read

    /// Saved places in the trip's cities, brought along unless you turn that off.
    private var savedThere: [String] {
        let keys = Set(stops.map { PlaceFilter.normalize($0.city) })
        return store.places.filter { !$0.city.isEmpty && keys.contains(PlaceFilter.normalize($0.city)) }.map(\.id)
    }

    private func clash(_ b: Found) -> DateClash? {
        DateClash(kind: b.fields.kind, startAt: b.fields.startAt, endAt: b.fields.endAt, start: startDate.map(Fmt.iso), days: totalDays)
    }

    private var checkPage: some View {
        let saved = savedThere.count
        return Form {
            Section {
                LabeledContent("Name") {
                    TextField(stops.first.map { "\($0.city) trip" } ?? "Name", text: $name)
                        .multilineTextAlignment(.trailing).textInputAutocapitalization(.words)
                }
                cityRows
            }
            Section { dateRow }
            Section {
                ForEach($found) { $item in foundRow($item) }
                    .onDelete { found.remove(atOffsets: $0) }
                Menu {
                    ForEach(Source.allCases, id: \.self) { source in
                        Button { open(source) } label: { Label(source.title, systemImage: source.symbol) }
                    }
                } label: {
                    Label("Add more", systemImage: "plus").foregroundStyle(Theme.label)
                }
            } header: {
                Text(found.isEmpty ? "No bookings found" : "Found \(Fmt.plural(found.count, "booking"))")
            }
            if saved > 0 {
                Section { Toggle("Bring your \(Fmt.plural(saved, "saved place"))", isOn: $bringSaved) }
            }
            Section {
                if let error { Text(error).font(Theme.text(.footnote)).foregroundStyle(Theme.danger) }
                Button("Create trip") { create(then: nil) }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func foundRow(_ item: Binding<Found>) -> some View {
        let b = item.wrappedValue.fields, on = item.wrappedValue.on
        let off = on ? clash(item.wrappedValue) : nil
        return Button { Haptics.tap(); item.wrappedValue.on.toggle() } label: {
            HStack(spacing: 12) {
                SymbolTile(symbol: b.kind.symbol, color: Theme.label, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(b.kind == .flight && !b.origin.isEmpty && !b.destination.isEmpty ? "\(b.origin) → \(b.destination)" : b.title)
                        .font(Theme.text(.body)).foregroundStyle(Theme.label).lineLimit(1)
                    Text(whenLine(b)).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).lineLimit(1)
                    if let note = b.warning ?? off?.title {
                        Text(note).font(Theme.text(.footnote)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 20, weight: .light))
                    .foregroundStyle(on ? Theme.accent : Theme.tertiary)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// "Fri, Apr 9 · 7:30 PM · AF 007"; "Apr 10–13 · 3 nights" for a stay.
    private func whenLine(_ b: BookingFields) -> String {
        guard let startAt = b.startAt else { return "No date" }
        let day = String(startAt.prefix(10))
        if b.kind == .hotel, let end = b.endAt.map({ String($0.prefix(10)) }), end > day {
            return DateClash.range(day, end) + " · " + Fmt.plural(BookingTime.days(from: day, to: end), "night")
        }
        let time = startAt.count > 10 ? Fmt.clock(String(startAt.suffix(5))) : nil
        return [Fmt.shortDay(day), time, b.kind == .flight ? b.title : nil].compactMap { $0 }.joined(separator: " · ")
    }

    // MARK: Step 1

    private func toggle(_ city: String) {
        let key = PlaceFilter.normalize(city)
        if let i = stops.firstIndex(where: { PlaceFilter.normalize($0.city) == key }) {
            stops.remove(at: i)
        } else {
            stops.append(Stop(city: city, days: 2))
        }
    }

    private func addTyped() {
        let city = typed.trimmingCharacters(in: .whitespaces)
        guard !city.isEmpty else { return }
        if !stops.contains(where: { PlaceFilter.normalize($0.city) == PlaceFilter.normalize(city) }) {
            stops.append(Stop(city: city, days: 2))
        }
        typed = ""
    }

    /// The trip's cities in order with their days, and a field for another.
    @ViewBuilder private var cityRows: some View {
        ForEach($stops) { $stop in
            Stepper(value: $stop.days, in: 1...21) {
                HStack {
                    Text(stop.city).font(Theme.text(.body))
                    Spacer()
                    Text(Fmt.plural(stop.days, "day")).foregroundStyle(Theme.secondary)
                }
            }
        }
        .onDelete { stops.remove(atOffsets: $0) }
        .onMove { stops.move(fromOffsets: $0, toOffset: $1) }
        HStack {
            TextField(stops.isEmpty ? "A city, e.g. Lisbon" : "Add another city", text: $typed)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .onSubmit(addTyped)
            if !typed.isEmpty {
                Button("Add", action: addTyped).font(Theme.text(.subheadline, weight: .medium))
            }
        }
    }

    private var dateRow: some View {
        Button { pickingDates = true } label: {
            HStack {
                Text("Dates").foregroundStyle(Theme.label)
                Spacer()
                Text(startDate.map { s in Fmt.range(s, endDate ?? s) } ?? "No dates yet")
                    .foregroundStyle(startDate == nil ? Theme.secondary : Theme.label)
                Image(systemName: "calendar").foregroundStyle(Theme.secondary)
            }
        }
    }

    private var whereStep: some View {
        let cities = Dictionary(grouping: store.places.filter { !$0.city.isEmpty }, by: \.city).mapValues(\.count)
            .sorted { $0.value > $1.value }.prefix(10)
        return Form {
            Section("Name") {
                TextField(stops.first.map { "\($0.city) trip" } ?? "e.g. Swiss Germany trip", text: $name)
                    .textInputAutocapitalization(.words)
            }
            Section {
                cityRows
                if !cities.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(Array(cities), id: \.key) { item in
                                FilterChip(label: item.key, count: item.value,
                                           isOn: stops.contains { PlaceFilter.normalize($0.city) == PlaceFilter.normalize(item.key) }) {
                                    toggle(item.key)
                                }
                            }
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } header: {
                Text("Cities, in order (optional)")
            }
            .sensoryFeedback(.selection, trigger: stops.count)
            Section {
                dateRow
                if startDate == nil && stops.isEmpty {
                    Stepper(value: $days, in: 1...21) {
                        HStack { Text("Days"); Spacer(); Text("\(days)").fontWeight(.semibold) }
                    }
                } else {
                    HStack { Text("Days"); Spacer(); Text("\(totalDays)").fontWeight(.semibold) }
                }
            }
            Section {
                Button("Next") { next() }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }
        }
    }

    private func next() {
        addTyped()
        if !touched {  // start with everything saved in those cities ticked
            let keys = Set(stops.map { PlaceFilter.normalize($0.city) })
            for place in store.places where keys.contains(PlaceFilter.normalize(place.city)) { picked.insert(place.id) }
            touched = true
        }
        withAnimation { step = choosable ? 2 : 3 }
    }

    private func back() {
        error = nil
        withAnimation {
            switch step {
            case 3: step = choosable ? 2 : 1
            case 2: step = 1
            default: step = firstStep
            }
        }
    }

    /// Whether there are saved places worth offering: ones already picked, or saved in the trip's cities.
    private var choosable: Bool {
        if !picked.isEmpty { return true }
        let keys = Set(stops.map { PlaceFilter.normalize($0.city) })
        return !keys.isEmpty && store.places.contains { keys.contains(PlaceFilter.normalize($0.city)) }
    }

    // MARK: Step 2

    private var placesStep: some View {
        List {
            PlaceChecklist(places: store.places, picked: $picked, filter: $filter)
        }
        .searchable(text: $filter.query, prompt: "Search your saved places")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 6) {
                if let error { Text(error).font(Theme.text(.footnote)).foregroundStyle(Theme.danger) }
                Button { withAnimation { step = 3 } } label: {
                    Text(picked.isEmpty ? "Next" : "Next · \(Fmt.plural(picked.count, "place"))")
                }
                .buttonStyle(PrimaryButtonStyle())
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
        }
    }

    // MARK: Step 3

    private var bookedStep: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Already booked anything?").font(Theme.serif(26)).foregroundStyle(Theme.label)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 4))
            }
            Section {
                bookedRow("airplane", "Add a flight", "Every leg") { create(then: .flight) }
                bookedRow("bed.double.fill", "Add a stay", "Hotel or rental") { create(then: .hotel) }
                bookedRow("doc.text.viewfinder", "From a screenshot", "We read it for you") { create(then: .other) }
            }
            Section {
                if let error { Text(error).font(Theme.text(.footnote)).foregroundStyle(Theme.danger) }
                Button { create(then: nil) } label: {
                    Text("Create trip" + (picked.isEmpty ? "" : " · \(Fmt.plural(picked.count, "place"))"))
                }
                .buttonStyle(PrimaryButtonStyle())
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
        }
    }

    private func bookedRow(_ symbol: String, _ title: String, _ detail: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                SymbolTile(symbol: symbol, color: Theme.blue)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Theme.label)
                    Text(detail).font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(Theme.text(.caption)).foregroundStyle(Theme.tertiary)
            }
        }
    }

    private var busyOverlay: some View {
        ZStack {
            Color.black.opacity(0.25).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(reading ? "Reading your trip…" : "Creating your trip…").font(Theme.text(.headline))
            }
            .padding(28)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    /// Makes the trip and opens it; with a kind, the booking form opens on it next.
    private func create(then booking: BookingKind?) {
        error = nil
        busy = true
        let imported = step == Self.check
        addTyped()
        Task {
            let places = imported ? (bringSaved ? savedThere : []) : Array(picked)
            var body: [String: Any?] = [
                "name": name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name,
                "days": totalDays, "start_date": hasStart ? Fmt.iso(start) : nil, "place_ids": places, "plan": "manual",
            ]
            if !stops.isEmpty {
                body["stops"] = stops.map { ["city": $0.city, "days": $0.days] as [String: Any] }
            }
            if imported {
                body["bookings"] = found.filter(\.on).prefix(20).map { $0.fields.body(creating: true).compactMapValues { $0 } }
            }
            do {
                let trip: TripDetail = try await API.shared.post("/v1/trips", body)
                store.apply(trip)
                await store.reloadTrips()
                await store.reloadPlaces()
                if imported { await store.reloadBookings() }
                store.show(booking == nil ? "Your trip is ready" : "Trip made. Now your booking")
                Haptics.success()
                dismiss()
                router.push(.trip(id: trip.id))
                // A trip with dates is the moment reminders make sense: ask once.
                if hasStart, await Push.shared.status() == .notDetermined { _ = await Push.shared.enable(); store.scheduleReminders() }
                if let booking {
                    try? await Task.sleep(for: .milliseconds(600))  // let this sheet finish closing first
                    var fields = BookingFields()
                    fields.kind = booking
                    router.bookingRequest = .init(tripId: trip.id, fields: booking == .other ? nil : fields)
                }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
