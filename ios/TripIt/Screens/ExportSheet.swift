import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// What to export: a whole trip (the plan, flights, stays and tables), or saved places with no trip (a list, a city).
enum ExportSource {
    case trip(TripDetail)
    case places(name: String, [Place])

    var name: String {
        switch self {
        case .trip(let trip): trip.name
        case .places(let name, _): name
        }
    }
}

/// Export (Plus): a PDF, text for Apple Notes or Notion and, for a trip, a calendar. The server writes each one; this
/// sheet fetches it and hands it on.
struct ExportSheet: View {
    let source: ExportSource
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var style = "designed"
    @State private var busy: String?
    @State private var copied: String?
    @State private var error: String?
    @State private var group = "city"

    private var isTrip: Bool { if case .trip = source { true } else { false } }

    /// The cities of a list's places, the one with the most first. Empty for a trip.
    private var cities: [String] {
        guard case .places(_, let places) = source else { return [] }
        return Dictionary(grouping: places.filter { !$0.city.isEmpty }, by: \.city)
            .sorted { ($0.value.count, $1.key) > ($1.value.count, $0.key) }.map(\.key)
    }

    private var summary: String {
        guard case .places(let name, let places) = source else { return "The plan for each day, with your flights, stays and tables." }
        let count = Fmt.plural(places.count, "place")
        let place = switch cities.count {
        case 0: ""
        case 1: cities[0] == name ? "" : " in \(cities[0])"
        case 2: " in \(cities[0]) and \(cities[1])"
        default: " in \(cities.count) cities"
        }
        return "\(count)\(place), with your notes and map links."
    }

    private var styleDetail: String {
        switch (style, isTrip) {
        case ("designed", true): "A cover photo, your bookings at a glance, then a page for each day with photos and notes."
        case ("designed", false): "A cover photo, then each place with its picture and your notes."
        case (_, true): "The whole trip on two or three pages, with boxes to tick. No photos, easy on ink."
        default: "Every place with a box to tick. No photos, easy on ink."
        }
    }

    /// US-style paper where it's used; A4 everywhere else.
    private var paper: String {
        ["US", "CA", "MX", "PH", "CL", "CO"].contains(Locale.current.region?.identifier ?? "") ? "Letter" : "A4"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(source.name).font(Theme.serif(30)).foregroundStyle(Theme.label)
                        Text(summary)
                            .font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary)
                    }
                    .padding(.bottom, 6)

                    card(symbol: "doc.richtext", title: "PDF", detail: "Share it, print it, or save it to Files or Notes.") {
                        Picker("Style", selection: $style) {
                            Text("Designed").tag("designed")
                            Text("Printable").tag("printable")
                        }
                        .pickerStyle(.segmented)
                        Text(styleDetail)
                            .font(Theme.text(.footnote)).foregroundStyle(Theme.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Button { Task { await makePDF() } } label: { working("pdf", "Make the PDF") }
                            .buttonStyle(PrimaryButtonStyle())
                    }

                    card(symbol: "doc.on.clipboard", title: "Notes and Notion",
                         detail: isTrip ? "Copy the trip, then paste it into a note or a Notion page: headings, bookings and a list for each day."
                             : "Copy the list, then paste it. Notion gives each place a box to tick.") {
                        HStack(spacing: 10) {
                            copyButton("notes", "Copy for Notes")
                            copyButton("notion", "Copy for Notion")
                        }
                        if let copied {
                            Label(copied == "notes" ? "Copied. Paste it into a new note." : "Copied. Paste it into a Notion page.",
                                  systemImage: "checkmark")
                                .font(Theme.text(.footnote)).foregroundStyle(Theme.ok)
                        }
                    }

                    if case .trip(let trip) = source {
                        card(symbol: "calendar.badge.plus", title: "Calendar",
                             detail: "Flights, stays, tables and each day's places, at local time.") {
                            Button { Task { await addToCalendar(trip) } } label: { working("calendar", "Add to Calendar") }
                                .buttonStyle(OutlinedButton())
                        }
                    } else if cities.count > 1 {
                        HStack {
                            Text("Group places by").font(Theme.text(.body, weight: .medium)).foregroundStyle(Theme.label)
                            Spacer(minLength: 12)
                            Picker("Group places by", selection: $group) {
                                Text("City").tag("city")
                                Text("Type").tag("type")
                            }
                            .pickerStyle(.segmented).frame(width: 170)
                        }
                        .padding(.horizontal, 4)
                        .onChange(of: group) { copied = nil }
                    }

                    if let error {
                        Text(error).font(Theme.text(.footnote)).foregroundStyle(Theme.danger)
                    }
                }
                .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 30)
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    // MARK: Pieces

    private func card<Content: View>(symbol: String, title: String, detail: String,
                                     @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17, weight: .light)).foregroundStyle(Theme.label)
                    .frame(width: 36, height: 36).background(Theme.fill, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.text(.headline, weight: .medium)).foregroundStyle(Theme.label)
                    Text(detail).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            content()
        }
        .padding(16)
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.border))
    }

    private func working(_ job: String, _ title: String) -> some View {
        HStack(spacing: 8) {
            if busy == job { ProgressView().controlSize(.small) }
            Text(busy == job ? "Making it…" : title)
        }
        .frame(maxWidth: .infinity)
    }

    private func copyButton(_ kind: String, _ title: String) -> some View {
        Button { Task { await copy(kind) } } label: { working(kind, title) }
            .buttonStyle(OutlinedButton())
    }

    // MARK: Exports

    private func run(_ job: String, _ work: () async throws -> Void) async {
        busy = job
        error = nil
        defer { busy = nil }
        do { try await work() } catch is CancellationError {
        } catch let e as CocoaError where e.code == .fileWriteOutOfSpace {
            self.error = "Your iPhone is out of storage. Free up some space, then try again."
        } catch { self.error = (error as? APIError)?.message ?? error.localizedDescription }
    }

    private func makePDF() async {
        await run("pdf") {
            let data = switch source {
            case .trip(let trip): try await API.shared.data("/v1/trips/\(trip.id)/document?style=\(style)&size=\(paper)")
            case .places(let name, let places):
                try await API.shared.data("/v1/export/document",
                                          posting: listBody(name, places).merging(["style": style, "size": paper]) { $1 })
            }
            let name = source.name.replacingOccurrences(of: "/", with: "-") + (style == "printable" ? " (printable)" : "")
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".pdf")
            try data.write(to: file, options: .atomic)
            let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
            Links.topViewController()?.present(share, animated: true)
        }
    }

    /// One city's places go by type; several cities', as you chose.
    private func listBody(_ name: String, _ places: [Place]) -> [String: Any?] {
        ["name": String(name.prefix(120)), "place_ids": Array(places.prefix(1000).map(\.id)), "group": cities.count > 1 ? group : "type"]
    }

    private struct ExportText: Decodable {
        let markdown: String
        let html: String
    }

    /// Notes keeps headings, bold and lists from rich text; Notion turns Markdown into headings and to-dos.
    private func copy(_ kind: String) async {
        await run(kind) {
            let text: ExportText = switch source {
            case .trip(let trip): try await API.shared.get("/v1/trips/\(trip.id)/text")
            case .places(let name, let places): try await API.shared.post("/v1/export/text", listBody(name, places))
            }
            if kind == "notes" {
                UIPasteboard.general.setItems([[UTType.html.identifier: text.html, UTType.utf8PlainText.identifier: text.markdown]])
            } else {
                UIPasteboard.general.string = text.markdown
            }
            withAnimation { copied = kind }
        }
    }

    private struct Link: Decodable {
        let url: String
    }

    /// Opens the trip's calendar file, which offers to add every event to Apple Calendar.
    private func addToCalendar(_ trip: TripDetail) async {
        await run("calendar") {
            let link: Link = try await API.shared.post("/v1/trips/\(trip.id)/export-link?format=ics")
            if let url = API.shared.url(link.url) { openURL(url) }
        }
    }
}

/// A full-width outlined button, the quieter partner of PrimaryButtonStyle.
struct OutlinedButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.text(.subheadline, weight: .medium))
            .foregroundStyle(Theme.label)
            .padding(.horizontal, 14).frame(minHeight: 46)
            .overlay(Capsule().strokeBorder(Theme.chipBorder))
            .contentShape(Capsule())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}
