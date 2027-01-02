import SwiftUI

/// Flights joined into journeys: legs that leave within 24 hours of the last one landing (or taking off) are one
/// journey, so a layover isn't mistaken for where you're going.
enum Journeys {
    static func all(_ bookings: [Booking]) -> [[Booking]] {
        let flights = bookings.filter { $0.kind == "flight" && $0.startAt != nil }.sorted { ($0.startAt ?? "") < ($1.startAt ?? "") }
        var out: [[Booking]] = []
        for leg in flights {
            if let last = out.last?.last, let gap = hours(from: last.endAt ?? last.startAt, to: leg.startAt), gap >= 0, gap <= 24,
               connects(last, leg) {
                out[out.count - 1].append(leg)
            } else {
                out.append([leg])
            }
        }
        return out
    }

    /// The first journey: how you get there.
    static func outbound(_ bookings: [Booking]) -> [Booking] { all(bookings).first ?? [] }

    /// The cities a flight booking lands in, for suggesting them as trip stops (layovers left out).
    static func destinations(_ bookings: [Booking]) -> [String] {
        all(bookings).compactMap { $0.last?.destination }.map(cityName)
    }

    private static func connects(_ a: Booking, _ b: Booking) -> Bool {
        guard let to = code(a.destination), let from = code(b.origin) else { return true }  // unknown airports: trust the times
        return to == from
    }

    private static func hours(from a: String?, to b: String?) -> Double? {
        guard let a, let b, let x = stamp(a), let y = stamp(b) else { return nil }
        return y.timeIntervalSince(x) / 3600
    }

    private static let full: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm"
        return f
    }()

    private static func stamp(_ s: String) -> Date? { s.count > 10 ? full.date(from: String(s.prefix(16))) : Fmt.day(s) }

    /// "Atlanta (ATL)" → "ATL"; a plain three-letter code stays as it is.
    static func code(_ place: String?) -> String? {
        guard let place, !place.isEmpty else { return nil }
        if let match = place.firstMatch(of: #/\(([A-Z]{3})\)/#) { return String(match.1) }
        let t = place.trimmingCharacters(in: .whitespaces)
        return t.count <= 4 ? t.uppercased() : nil
    }

    /// "Zurich (ZRH)" → "Zurich".
    static func cityName(_ place: String) -> String {
        place.replacing(#/\s*\([A-Z]{3}\)/#, with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The short form shown on a ticket: the airport code, else the place's name.
    static func short(_ place: String?) -> String {
        code(place) ?? place.map(cityName) ?? "—"
    }
}

/// What a trip's ticket says, worked out once for the pass and the trip header.
struct TicketInfo {
    let name: String
    let legs: [Booking]
    let dates: String?
    let daysToGo: Int?
    let destination: String  // the city it's to, or the trip's name
    let nights: Int
    let photoCity: String  // whose photo the pass wears; "" when the trip has no city yet
    let photoCountry: String

    init(name: String, city: String, country: String = "", startDate: String?, dayCount: Int, stops: [TripStop]?, bookings: [Booking]) {
        self.name = name
        destination = (stops ?? []).first(where: { !$0.city.isEmpty })?.city ?? (city.isEmpty ? name : city)
        nights = max(0, dayCount - 1)
        let first = (stops ?? []).first(where: { !$0.city.isEmpty })
        photoCity = first?.city ?? city
        photoCountry = first?.country ?? country
        legs = Journeys.outbound(bookings)
        if let s = startDate.flatMap(Fmt.day) {
            let e = Calendar.current.date(byAdding: .day, value: max(0, dayCount - 1), to: s) ?? s
            dates = Fmt.range(s, e)
            daysToGo = BookingTime.days(from: Fmt.iso(Date()), to: Fmt.iso(s))
        } else {
            dates = nil
            daysToGo = nil
        }
    }

    /// "May 6–10 · 4 nights".
    var when: String { [dates, nights > 0 ? Fmt.plural(nights, "night") : nil].compactMap { $0 }.joined(separator: " · ") }
}

/// The colours of a pass without a photo: dark neutrals with gold, or off-whites with espresso. The gold runs from deep
/// bronze to pale champagne, so it reads as metal and not yellow.
struct PassTone: Equatable {
    let top: UInt32
    let bottom: UInt32
    var light = false

    /// Espresso, ivory, black, champagne, mocha, charcoal.
    static let all = [PassTone(top: 0x3A281E, bottom: 0x1D130D), PassTone(top: 0xF8F4EC, bottom: 0xE9E0D1, light: true),
                      PassTone(top: 0x211C18, bottom: 0x0A0807), PassTone(top: 0xE6D9C6, bottom: 0xCDBBA1, light: true),
                      PassTone(top: 0x654A39, bottom: 0x412D21), PassTone(top: 0x45413D, bottom: 0x262321)]

    /// Each trip's colour, from its name; a pass never has the same one as the pass before it.
    static func tones(for names: [String]) -> [PassTone] {
        var out: [Int] = []
        for name in names {
            var n = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF } % all.count
            if n == out.last { n = (n + 1) % all.count }
            out.append(n)
        }
        return out.map { all[$0] }
    }

    var fill: LinearGradient {
        LinearGradient(colors: [Color(hex: top), Color(hex: bottom)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static let gold = LinearGradient(stops: [.init(color: Color(hex: 0xB7925C), location: 0), .init(color: Color(hex: 0xEBDAB6), location: 0.4),
                                             .init(color: Color(hex: 0xCBAA76), location: 0.66), .init(color: Color(hex: 0xA8834D), location: 1)],
                                     startPoint: UnitPoint(x: 0, y: 0.35), endPoint: UnitPoint(x: 1, y: 0.65))
    /// The thin gold line between the colour and the stub.
    static let foil = LinearGradient(colors: [Color(hex: 0xA8834D), Color(hex: 0xEBDAB6), Color(hex: 0xA8834D)], startPoint: .leading, endPoint: .trailing)

    var ink: PassInk {
        light ? PassInk(title: AnyShapeStyle(Color(hex: 0x3A281E)), small: Color(hex: 0x3A281E), accent: Color(hex: 0x8C6846),
                        tile: Color(hex: 0x2A1C14), digits: Color(hex: 0xF3E9DB))
            : PassInk(title: AnyShapeStyle(Self.gold), small: Color(hex: 0xDCC59C), accent: Color(hex: 0xCBAA76),
                      tile: .white.opacity(0.09), digits: Color(hex: 0xE3CBA6))
    }

    var edge: Color { light ? Color(hex: 0x8C6846).opacity(0.28) : Color(hex: 0xCBAA76).opacity(0.38) }
}

/// What a pass is written in: gold or espresso on a colour, white on a photo.
struct PassInk {
    let title: AnyShapeStyle
    let small: Color
    let accent: Color
    let tile: Color  // behind the days to go
    let digits: Color

    static let photo = PassInk(title: AnyShapeStyle(Color.white), small: .white, accent: .white,
                               tile: Color(hex: 0x140E0A).opacity(0.6), digits: .white)
}

/// How far Home's passes are folded, from the whole pass (0) to the slim one that stays at the top (1). Only the pass's
/// layers watch it, so scrolling moves them without drawing the rest of Home again.
@MainActor @Observable
final class PassFold {
    private(set) var amount: CGFloat = 0
    func set(_ value: CGFloat) { if value != amount { amount = value } }
}

/// A trip as a boarding pass: the photo of where it's going (or a neutral colour with gold until there is one) with its
/// name, dates, the days to go and the way there in large airport codes; then a white stub with the departure and a
/// barcode, or "Add your flight". On Home it folds into a slim pass with the name and the route.
struct BoardingPass: View {
    let info: TicketInfo
    var tone = PassTone.all[0]
    var fold: PassFold?
    var invite: String?  // on an invite, the stub says this ("12 places saved") instead of the flight
    let onOpen: () -> Void

    static let height: CGFloat = 214
    static let slim: CGFloat = 66
    private static let top: CGFloat = 150  // the coloured part

    private var photo: ScenePhoto? { CityPhotoBook.shared.photo(for: info.photoCity) }

    var body: some View {
        let photo = self.photo
        let ink = photo == nil ? tone.ink : .photo
        ZStack(alignment: .top) {
            backdrop(photo)
                .frame(height: Self.top).clipped()
                .modifier(PassLayer(fold: fold, y: photo == nil ? 0 : -36))
            stub
                .modifier(PassLayer(fold: fold, y: -24, fades: 0...0.45))
                .frame(height: Self.height - Self.top)
                .background(Color.white)
                .overlay(alignment: .top) { if photo == nil { Rectangle().fill(PassTone.foil).frame(height: 1) } }
                .modifier(PassLayer(fold: fold, y: Self.slim - Self.top))
                .offset(y: Self.top)
            name(size: 20, ink: ink)
                .padding(.leading, 16).padding(.trailing, 84).padding(.top, 14)
                .modifier(PassLayer(fold: fold, y: -1, scale: 0.9, fades: 0.8...0.95))
            PassDays(days: info.daysToGo, ink: ink)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.trailing, 16).padding(.top, 14)
                .modifier(PassLayer(fold: fold, fades: 0...0.33))
            route(ink)
                .padding(.horizontal, 16).padding(.bottom, 12)
                .frame(height: Self.top, alignment: .bottom)
                .modifier(PassLayer(fold: fold, y: -32, fades: 0...0.385))
            if fold != nil {
                slimRow(ink)
                    .padding(.horizontal, 16)
                    .frame(height: Self.slim)
                    .offset(y: 10)
                    .modifier(PassLayer(fold: fold, y: -10, fades: 0.62...0.92, appears: true))
                    .accessibilityHidden(true)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)  // a fixed-size ticket: larger text would be cut off
        .modifier(PassCard(fold: fold, onOpen: onOpen))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .task(id: info.photoCity) { await CityPhotoBook.shared.load(city: info.photoCity, country: info.photoCountry) }
    }

    /// The photo fades in over the colour, so a missing or slow one never leaves the pass blank.
    private func backdrop(_ photo: ScenePhoto?) -> some View {
        ZStack {
            tone.fill
            if let photo {
                RemoteImage(url: photo.wide) { Color.clear }
                LinearGradient(stops: [.init(color: .black.opacity(0.52), location: 0), .init(color: .black.opacity(0.28), location: 0.45),
                                       .init(color: .black.opacity(0.62), location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
    }

    private func name(size: CGFloat, ink: PassInk) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(info.name).font(Theme.serif(size)).foregroundStyle(ink.title).lineLimit(1).minimumScaleFactor(0.7)
            Text(info.when).font(Theme.text(.caption)).foregroundStyle(ink.small).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func route(_ ink: PassInk) -> some View {
        if let first = info.legs.first {
            HStack(spacing: 8) {
                code(first.origin, size: 31, ink: ink)
                HStack(spacing: 5) {
                    dash
                    Image(systemName: "airplane").font(.system(size: 12))
                    if info.legs.count > 1 {
                        Text(info.legs.count == 2 ? "1 stop" : "\(info.legs.count - 1) stops").font(Theme.text(.caption2, weight: .medium)).fixedSize()
                    }
                    dash
                }
                .foregroundStyle(ink.accent)
                code((info.legs.last ?? first).destination, size: 31, ink: ink)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text("DESTINATION").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).foregroundStyle(ink.accent)
                Text(info.destination).font(Theme.serif(28)).foregroundStyle(ink.title).lineLimit(1).minimumScaleFactor(0.6)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The folded pass: the name and dates, and the route small beside them.
    private func slimRow(_ ink: PassInk) -> some View {
        HStack(spacing: 10) {
            name(size: 18, ink: ink)
            if let first = info.legs.first {
                HStack(spacing: 6) {
                    code(first.origin, size: 20, ink: ink)
                    HStack(spacing: 4) {
                        dash
                        Image(systemName: "airplane").font(.system(size: 11))
                        dash
                    }
                    .foregroundStyle(ink.accent)
                    code((info.legs.last ?? first).destination, size: 20, ink: ink)
                }
                .frame(width: 146)
            } else if let days = info.daysToGo {
                Text(days > 0 ? "In \(Fmt.plural(days, "day"))" : "On now").font(Theme.text(.footnote, weight: .medium))
                    .foregroundStyle(ink.small).fixedSize()
            }
        }
    }

    private var stub: some View {
        let ink = Color(hex: 0x19110B)
        return HStack(spacing: 12) {
            if let invite {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PLACES").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).opacity(0.55)
                    Text(invite).font(Theme.text(.footnote, weight: .semibold)).lineLimit(1)
                }
                Spacer(minLength: 8)
                Barcode(seed: info.name).frame(width: 88, height: 25)
            } else if let first = info.legs.first {
                VStack(alignment: .leading, spacing: 2) {
                    Text("DEPARTS").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).opacity(0.55)
                    Text(Self.departure(first))
                        .font(Theme.text(.footnote, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                Spacer(minLength: 8)
                Barcode(seed: info.name).frame(width: 88, height: 25)
            } else {
                Label("Add your flight", systemImage: "airplane").font(Theme.text(.footnote, weight: .semibold))
                Spacer()
                Image(systemName: "chevron.right").font(Theme.text(.caption, weight: .medium)).opacity(0.4)
            }
        }
        .foregroundStyle(ink)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// "Wed, May 5 · 6:40 PM · TP 210".
    static func departure(_ flight: Booking) -> String {
        [flight.startDay.flatMap(Fmt.day).map { $0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) },
         flight.startTime.map(Fmt.clock), flight.title.isEmpty ? nil : flight.title].compactMap { $0 }.joined(separator: " · ")
    }

    private var dash: some View {
        Line().stroke(style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(height: 1)
    }

    private func code(_ place: String?, size: CGFloat, ink: PassInk) -> some View {
        Text(Journeys.short(place)).font(Theme.serif(size)).foregroundStyle(ink.title)
            .lineLimit(1).minimumScaleFactor(0.5).layoutPriority(1)
    }

    struct Line: Shape {
        func path(in rect: CGRect) -> Path {
            var p = Path()
            p.move(to: CGPoint(x: 0, y: rect.midY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            return p
        }
    }
}

/// The days to go on a pass, on a small board; "ON NOW" during the trip.
struct PassDays: View {
    let days: Int?
    let ink: PassInk
    var size: CGFloat = 18

    var body: some View {
        if let days, days > 0 {
            VStack(alignment: .trailing, spacing: 3) {
                Text("IN").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).foregroundStyle(ink.accent)
                CountdownBoard(days: days, size: size, tile: ink.tile, digits: ink.digits)
            }
        } else if days != nil {
            Text("ON NOW").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).foregroundStyle(ink.digits)
                .padding(.horizontal, 9).padding(.vertical, 5).background(ink.tile, in: Capsule())
        }
    }
}

/// One piece of a pass as it folds: moved, scaled and faded as it's drawn, never laid out again.
private struct PassLayer: ViewModifier {
    let fold: PassFold?
    var y: CGFloat = 0  // how far it has moved once the pass is slim
    var scale: CGFloat = 1
    var fades: ClosedRange<CGFloat>?  // the part of the fold it fades over
    var appears = false  // fades in rather than out

    func body(content: Content) -> some View {
        let k = fold?.amount ?? 0
        let gone = fades.map { min(1, max(0, (k - $0.lowerBound) / ($0.upperBound - $0.lowerBound))) } ?? 0
        content
            .scaleEffect(1 + (scale - 1) * k, anchor: .topLeading)
            .offset(y: y * k)
            .opacity(appears ? gone : 1 - gone)
    }
}

/// The pass's outline, as tall as it's folded, in a space that always has the whole pass's height. The shadows belong
/// to plain shapes behind it, which cost far less to draw than the shadow of the pass itself.
private struct PassCard: ViewModifier {
    let fold: PassFold?
    let onOpen: () -> Void

    func body(content: Content) -> some View {
        let k = fold?.amount ?? 0
        let shape = RoundedRectangle(cornerRadius: 20 - 3 * k, style: .continuous)
        content
            .frame(height: BoardingPass.height - (BoardingPass.height - BoardingPass.slim) * k, alignment: .top)
            .clipShape(shape)
            .background {
                ZStack {
                    shape.fill(Color(hex: 0x19110B)).padding(2).shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
                    shape.fill(Color(hex: 0x19110B)).padding(8).shadow(color: Color(hex: 0x1E120A).opacity(0.34), radius: 11, y: 12)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { Haptics.tap(); onOpen() }
            .frame(height: BoardingPass.height, alignment: .top)
    }
}

/// A decorative barcode, the same for the same trip.
struct Barcode: View {
    let seed: String
    var color = Color.black

    var body: some View {
        Canvas { ctx, size in
            var x: CGFloat = 0
            var n = seed.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
            while x < size.width {
                n = (n &* 1103515245 &+ 12345) & 0x7FFFFFFF
                let w = CGFloat(1 + n % 3)
                ctx.fill(Path(CGRect(x: x, y: 0, width: w, height: size.height)), with: .color(color))
                x += w + CGFloat(1 + (n >> 3) % 2)
            }
        }
    }
}
