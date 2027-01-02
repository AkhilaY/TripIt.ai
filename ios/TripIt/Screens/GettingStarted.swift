import SwiftUI

/// Shown once to a new account with nothing saved yet: how saving from a post works, what a save becomes, how plans
/// hold your bookings, then a sample trip to look around (removable) or a clean start.
struct GettingStartedView: View {
    let store: Store
    let router: Router
    var offerSample = true  // from Profile → Help it ends with "Done" instead
    let onDone: () -> Void
    @State private var page = 0
    @State private var busy = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                if page < 3 { Button("Skip") { withAnimation { page = 3 } }.font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary) }
            }
            .frame(height: 44).padding(.horizontal, 24)
            TabView(selection: $page) {
                slide(0, "See it. Share it.", "From TikTok or Instagram, one tap.", tint: 0xE7DCCB) { shareSteps }
                slide(1, "Every place, found.", "Mapped and filed by city for you.", tint: 0xD6DDD2) { found }
                slide(2, "Days that flow.", "Your bookings and places, in order.", tint: 0xD3DAE0) { plan }
                if offerSample { finish.tag(3) } else { done.tag(3) }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .sensoryFeedback(.selection, trigger: page)
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule().fill(i == page ? Theme.label : Theme.border).frame(width: i == page ? 18 : 6, height: 6)
                }
            }
            .animation(.snappy, value: page)
            .padding(.vertical, 14)
            if page < 3 {
                Button { withAnimation { page += 1 } } label: { Text("Next") }
                    .buttonStyle(PrimaryButtonStyle()).padding(.horizontal, 24).padding(.bottom, 12)
            }
        }
        .background(Theme.background.ignoresSafeArea())
    }

    private func slide<Picture: View>(_ tag: Int, _ title: String, _ text: String, tint: UInt32,
                                      @ViewBuilder picture: () -> Picture) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            picture()
                .padding(20)
                .frame(maxWidth: .infinity, minHeight: 300)
                .background(Color(hex: tint), in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .environment(\.colorScheme, .light)
            Text(title).font(Theme.serif(34)).foregroundStyle(Theme.label).padding(.top, 8)
            Text(text).font(Theme.text(.body)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 24)
        .tag(tag)
    }

    // MARK: Pictures, made from the app's own pieces

    private var shareSteps: some View {
        VStack(alignment: .leading, spacing: 12) {
            step(1, "square.and.arrow.up", "Tap Share on the post")
            step(2, "ellipsis", "Find The Travel Edit in the row of apps")
            step(3, "checkmark.circle", "That's it. The places appear in your Library")
            Text("Don't see it? Scroll the apps to More and turn on The Travel Edit.")
                .font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).padding(.top, 4)
        }
    }

    private func step(_ n: Int, _ symbol: String, _ text: String) -> some View {
        HStack(spacing: 12) {
            Text("\(n)").font(Theme.text(.caption, weight: .medium)).foregroundStyle(Theme.background)
                .frame(width: 24, height: 24).background(Theme.label, in: Circle())
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Theme.label).frame(width: 22)
            Text(text).font(Theme.text(.subheadline)).foregroundStyle(Theme.label)
        }
    }

    private var found: some View {
        VStack(spacing: 8) {
            mockPlace("fork.knife", "Cervejaria Ramiro", "Food · Intendente, Lisbon")
            mockPlace("cup.and.saucer", "Pastéis de Belém", "Dessert · Belém, Lisbon")
            mockPlace("binoculars", "Miradouro da Senhora do Monte", "Viewpoint · Graça, Lisbon")
        }
    }

    private func mockPlace(_ symbol: String, _ name: String, _ detail: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 15)).foregroundStyle(Theme.label)
                .frame(width: 40, height: 40).background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.text(.subheadline, weight: .medium)).foregroundStyle(Theme.label).lineLimit(1)
                Text(detail).font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
    }

    private var plan: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("DAY 1 · FRI").font(Theme.text(.caption2, weight: .medium)).kerning(1.4).foregroundStyle(Theme.secondary)
            mockBooking("airplane.arrival", "LHR → LIS", "Lands 10:40 AM", stay: false)
            mockPlace("fork.knife", "Time Out Market", "Lunch")
            mockBooking("bed.double.fill", "Memmo Alfama", "Check in · 3:00 PM", stay: true)
            mockPlace("binoculars", "Senhora do Monte", "Sunset")
        }
    }

    private func mockBooking(_ symbol: String, _ title: String, _ detail: String, stay: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 14)).frame(width: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.text(.subheadline, weight: .medium))
                Text(detail).font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Theme.label)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(stay ? Theme.dynamic(0xE9EEF6, 0x1E2633) : Theme.dynamic(0xEFE7DD, 0x2B241D), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: Last page

    /// From Help: a simple close instead of the sample trip.
    private var done: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("That's it.").font(Theme.serif(34)).foregroundStyle(Theme.label)
            Text("Share a post any time to start saving.").font(Theme.text(.body)).foregroundStyle(Theme.secondary)
            Spacer()
            Button("Done") { onDone() }.buttonStyle(PrimaryButtonStyle()).padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
    }

    private var finish: some View {
        VStack(alignment: .leading, spacing: 18) {
            Color.clear.frame(height: 220)
                .overlay { CityCover(city: "Lisbon", country: "Portugal") }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SAMPLE TRIP").font(Theme.text(.caption2, weight: .medium)).kerning(1.6)
                        Text("A long weekend in Lisbon").font(Theme.serif(26))
                    }
                    .foregroundStyle(.white).padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(LinearGradient(colors: [.clear, .black.opacity(0.55)], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            Text("Look around a sample trip?").font(Theme.serif(30)).foregroundStyle(Theme.label)
            Text("Nine saved places, a hotel and a three-day plan, so you can see how it all fits together. Remove it whenever you like.")
                .font(Theme.text(.body)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button { Task { await sample() } } label: {
                if busy { ProgressView().tint(Theme.background) } else { Text("Explore the sample trip") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy)
            Button("Start with my own") { onDone() }
                .font(Theme.text(.body)).foregroundStyle(Theme.label).frame(maxWidth: .infinity).padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
    }

    private func sample() async {
        busy = true
        let id = await store.makeSample()
        busy = false
        onDone()
        if let id {
            try? await Task.sleep(for: .milliseconds(400))
            router.push(.trip(id: id))
        }
    }
}

/// On the sample trip: what it is, and a way to remove it.
struct SampleBanner: View {
    let onRemove: () -> Void
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle").foregroundStyle(Theme.label)
            Text("A sample trip to show you around").font(Theme.text(.footnote)).foregroundStyle(Theme.label)
            Spacer(minLength: 6)
            Button("Remove") { confirming = true }.font(Theme.text(.footnote, weight: .medium)).buttonStyle(.borderless)
        }
        .padding(12)
        .background(Theme.fill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .confirmationDialog("Remove the sample trip and its places?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Remove sample", role: .destructive, action: onRemove)
        }
    }
}

/// Opens the walkthrough for a new account, once its library has loaded empty.
struct Onboarding: ViewModifier {
    let store: Store
    let router: Router
    @AppStorage("onboarding.done") private var done = false
    @AppStorage(RootView.pendingJoinKey) private var pendingJoin = ""  // an invite comes first

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: Binding(get: { !done && pendingJoin.isEmpty && store.loaded && store.places.isEmpty && store.realTrips.isEmpty },
                                                  set: { if !$0 && pendingJoin.isEmpty { done = true } })) {
                GettingStartedView(store: store, router: router) { done = true }
                    .environment(store).environment(router)
            }
            .onChange(of: store.loaded) { _, loaded in
                if loaded && (!store.places.isEmpty || !store.realTrips.isEmpty) { done = true }  // not new: never shown
            }
    }
}
