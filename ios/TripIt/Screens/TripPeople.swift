import SwiftUI
import UIKit

/// Planning a trip together: who's on it, an invite link to share, and leaving or removing people.
enum TripInvite {
    /// Gets the trip's invite link and opens the share sheet with it.
    @MainActor static func share(_ trip: TripDetail, store: Store) async {
        do {
            let link: InviteLink = try await API.shared.post("/v1/trips/\(trip.id)/invite")
            guard let url = API.shared.url(link.path) else { return }
            let activity = UIActivityViewController(activityItems: ["Plan \(trip.name) with me on The Travel Edit", url], applicationActivities: nil)
            Links.topViewController()?.present(activity, animated: true)
        } catch { store.fail(error) }
    }

    /// The invite in a link: https://<the server>/join/<token>, or traveledit://join?token=<token> from its web page.
    static func token(in url: URL) -> String? {
        var found: String?
        if url.scheme == "traveledit", url.host == "join" {
            found = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "token" }?.value
        } else if url.scheme == "https", url.host == AppConfig.baseURL.host, url.pathComponents.count == 3, url.pathComponents[1] == "join" {
            found = url.pathComponents[2]
        }
        guard let token = found, token.wholeMatch(of: #/[A-Za-z0-9_-]{8,100}/#) != nil else { return nil }
        return token
    }
}

struct TripInvitation: Identifiable, Equatable {
    let token: String
    var id: String { token }
}

/// Shows the invite that was opened, once the opening animation is over and no other sheet is in the way. It stays
/// pending until it's joined or turned down.
struct InviteCue<Sheet: View>: ViewModifier {
    let before: () -> Void  // closes what this screen has open
    var after: () -> Void = {}
    @ViewBuilder let sheet: (TripInvitation, _ close: @escaping (_ answered: Bool) -> Void) -> Sheet
    @AppStorage(RootView.pendingJoinKey) private var pendingJoin = ""
    @Environment(\.arrived) private var arrived
    @State private var shown: TripInvitation?
    @State private var keep: String?  // still pending after its sheet closes: signing in comes first

    func body(content: Content) -> some View {
        content
            .task(id: arrived ? pendingJoin : "") {
                guard arrived, !pendingJoin.isEmpty, shown?.token != pendingJoin else { return }
                let invitation = TripInvitation(token: pendingJoin)
                shown = nil
                before()
                try? await Task.sleep(for: .milliseconds(150))
                while !Links.nothingPresented, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
                if Task.isCancelled { return }  // another invite was opened meanwhile
                keep = nil
                shown = invitation
            }
            .sheet(item: $shown, onDismiss: after) { invitation in
                sheet(invitation) { answered in
                    if !answered { keep = invitation.token }
                    shown = nil
                }
                .onDisappear {
                    // Closed, or swiped away. A newer invite that took its place stays.
                    if keep != invitation.token, pendingJoin == invitation.token { pendingJoin = "" }
                }
            }
    }
}

/// "Maya invited you": the trip's pass, and Join. Before signing in, it leads there and comes back after.
struct InviteSheet: View {
    let token: String
    let signedIn: Bool
    let onClose: (_ answered: Bool) -> Void
    var onSignIn: (_ joining: Bool) -> Void = { _ in }
    let onJoined: (Trip) -> Void
    @Environment(Store.self) private var store
    @State private var preview: JoinPreview?
    @State private var problem: String?
    @State private var joining = false

    var body: some View {
        VStack(spacing: 0) {
            if let preview {
                invite(preview)
            } else if let problem {
                Spacer()
                Text("This invite didn't open").font(Theme.serif(24)).foregroundStyle(Theme.label)
                Text(problem).font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center).padding(.top, 8)
                Spacer()
                Button("Try again") { Task { await load() } }.buttonStyle(PrimaryButtonStyle())
                Button("Close") { onClose(true) }.font(Theme.text(.body, weight: .medium)).foregroundStyle(Theme.label).frame(height: 52)
            } else {
                Spacer()
                ProgressView()
                Spacer()
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 36)
        .padding(.bottom, 8)
        .frame(maxWidth: 480)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background)
        .presentationDetents([.height(570), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(joining)
        .task { await load() }
    }

    @ViewBuilder private func invite(_ preview: JoinPreview) -> some View {
        let info = TicketInfo(name: preview.tripName, city: preview.city, country: preview.country ?? "", startDate: preview.startDate,
                              dayCount: preview.dayCount, stops: nil, bookings: [])
        let places = preview.placeCount ?? 0
        Text("\(preview.ownerName) invited you").font(Theme.serif(28)).foregroundStyle(Theme.label)
            .lineLimit(1).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
        Text("Plan \(preview.tripName) together").font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary)
            .lineLimit(2).multilineTextAlignment(.center).padding(.top, 4)
        BoardingPass(info: info, tone: PassTone.tones(for: [preview.tripName]).first ?? PassTone.all[0],
                     invite: places > 0 ? "\(Fmt.plural(places, "place")) saved" : "Just getting started") {}
            .allowsHitTesting(false)
            .padding(.top, 26)
        Spacer(minLength: 20)
        if let problem {
            Text(problem).font(Theme.text(.footnote)).foregroundStyle(.red).multilineTextAlignment(.center).padding(.bottom, 10)
        }
        if signedIn {
            Button { Task { await join() } } label: {
                if joining { ProgressView().tint(Theme.accentInk) } else { Text("Join the trip") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(joining)
            Button("Not now") { onClose(true) }
                .font(Theme.text(.body, weight: .medium)).foregroundStyle(Theme.label).frame(height: 52).disabled(joining)
        } else {
            Button("Create an account to join") { onSignIn(true); onClose(false) }.buttonStyle(PrimaryButtonStyle())
            Button("I have an account") { onSignIn(false); onClose(false) }
                .font(Theme.text(.body, weight: .medium)).foregroundStyle(Theme.label).frame(height: 52)
        }
    }

    private func load() async {
        problem = nil
        do {
            let found: JoinPreview = try await API.shared.get("/v1/join/\(token)")
            if let photo = found.photo { CityPhotoBook.shared.keep(photo, for: found.city) }
            preview = found
        } catch is CancellationError {
            // The sheet closed.
        } catch {
            problem = error.localizedDescription
        }
    }

    private func join() async {
        joining = true
        problem = nil
        defer { joining = false }
        do {
            let trip: Trip = try await API.shared.post("/v1/join/\(token)")
            await store.reloadTrips()
            _ = try? await store.loadTrip(trip.id)  // so the trip opens filled in
            await store.reloadBookings()
            Haptics.success()
            onClose(true)
            onJoined(trip)
        } catch {
            problem = error is CancellationError ? "That didn't go through. Try again." : error.localizedDescription
        }
    }
}

/// The faces of everyone on a trip, with Invite. Shown at the top of the trip's places.
struct PeopleRow: View {
    let trip: TripDetail
    @State private var showPeople = false
    @Environment(Store.self) private var store

    var body: some View {
        let people = trip.members ?? []
        HStack(spacing: 12) {
            if people.count > 1 {
                Button { showPeople = true } label: {
                    HStack(spacing: 10) {
                        HStack(spacing: -6) {
                            ForEach(people.prefix(4)) { Face(member: $0) }
                        }
                        Text(names(people)).font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                }
                .buttonStyle(PressStyle())
                .accessibilityLabel("People on this trip: \(names(people))")
            } else {
                Label("Plan it together", systemImage: "person.2").font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary)
            }
            Spacer(minLength: 8)
            Button { Task { await TripInvite.share(trip, store: store) } } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 12, weight: .light))
                    Text("Invite").font(Theme.text(.subheadline))
                }
                .foregroundStyle(Theme.label)
                .padding(.horizontal, 14).frame(height: 36)
                .overlay(Capsule().strokeBorder(Theme.chipBorder))
                .contentShape(Capsule())
            }
            .buttonStyle(.borderless)
        }
        .sheet(isPresented: $showPeople) { PeopleSheet(trip: trip).environment(store) }
    }

    private func names(_ people: [TripMember]) -> String {
        let names = people.map { $0.you ? "You" : String($0.name.split(separator: " ").first ?? "") }
        return names.count > 3 ? "\(names.prefix(2).joined(separator: ", ")) and \(names.count - 2) more" : names.joined(separator: names.count == 2 ? " and " : ", ")
    }
}

struct Face: View {
    let member: TripMember
    var body: some View {
        Text(member.initials)
            .font(Theme.serif(13)).foregroundStyle(member.you ? Theme.accentInk : Theme.gold)
            .frame(width: 28, height: 28)
            .background(member.you ? Theme.accent : Theme.cell, in: Circle())
            .overlay(Circle().strokeBorder(Theme.background, lineWidth: 2))
    }
}

/// Everyone planning the trip. The owner can remove people or turn the invite link off; others can leave.
struct PeopleSheet: View {
    let trip: TripDetail
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var confirmLeave = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(trip.members ?? []) { m in
                        HStack(spacing: 12) {
                            Face(member: m)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.you ? "\(m.name) (you)" : m.name).foregroundStyle(Theme.label)
                                Text(m.role == "owner" ? "Made the trip" : "Planning with you").font(Theme.text(.caption)).foregroundStyle(Theme.secondary)
                            }
                        }
                        .swipeActions {
                            if trip.isOwner, !m.you {
                                Button(role: .destructive) { Task { await remove(m) } } label: { Label("Remove", systemImage: "person.badge.minus") }
                            }
                        }
                    }
                } footer: {
                    EmptyView()
                }
                Section {
                    Button { Task { await TripInvite.share(trip, store: store) } } label: { Label("Invite someone", systemImage: "person.badge.plus") }
                    if trip.isOwner {
                        Button(role: .destructive) { Task { await turnOffLink() } } label: { Label("Turn off the invite link", systemImage: "link.badge.plus") }
                    } else {
                        Button(role: .destructive) { confirmLeave = true } label: { Label("Leave trip", systemImage: "rectangle.portrait.and.arrow.right") }
                    }
                }
            }
            .tripBackground()
            .navigationTitle("People")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .confirmationDialog("Leave \(trip.name)? It leaves your Trips; the places you added stay on it.", isPresented: $confirmLeave, titleVisibility: .visible) {
                Button("Leave trip", role: .destructive) { Task { await leave() } }
            }
        }
    }

    private func remove(_ m: TripMember) async {
        do {
            try await API.shared.call("DELETE", "/v1/trips/\(trip.id)/members/\(m.userId)")
            _ = try? await store.loadTrip(trip.id)
            store.show("\(m.name) was removed")
        } catch { store.fail(error) }
    }

    private func turnOffLink() async {
        do {
            try await API.shared.call("DELETE", "/v1/trips/\(trip.id)/invite")
            store.show("The old link no longer works")
        } catch { store.fail(error) }
    }

    private func leave() async {
        guard let me = trip.members?.first(where: \.you) else { return }
        do {
            try await API.shared.call("DELETE", "/v1/trips/\(trip.id)/members/\(me.userId)")
            store.tripDetails[trip.id] = nil
            await store.reloadTrips()
            dismiss()
            store.show("You left \(trip.name)")
        } catch { store.fail(error) }
    }
}
