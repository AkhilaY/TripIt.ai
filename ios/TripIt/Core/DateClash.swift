import Foundation

/// A booking that falls outside its trip's dates, and what would put that right. Nil when it fits: an overnight flight
/// may leave the day before the trip starts or land the day after it ends, but a stay has to be inside it.
struct DateClash: Equatable {
    enum Fit { case away, early, late }  // nowhere near the trip's dates; starts before them; ends after them

    let fit: Fit
    let kind: BookingKind
    let first: String  // the booking's days
    let last: String
    let start: String  // the trip's
    let days: Int
    var end: String { BookingTime.addDays(start, days - 1) }

    init?(kind: BookingKind, startAt: String?, endAt: String?, start: String?, days: Int) {
        guard let start, days > 0, let startAt else { return nil }
        let first = String(startAt.prefix(10))
        let ends = max(first, endAt.map { String($0.prefix(10)) } ?? first)
        let end = BookingTime.addDays(start, days - 1)
        switch kind {
        case .flight, .other:
            if ends >= start && first <= end { return nil }
            fit = .away
            last = first
        case .reservation, .tour:
            if first >= start && first <= end { return nil }
            fit = .away
            last = first
        case .hotel, .car:
            if first >= start && ends <= end { return nil }
            fit = ends < start || first > end ? .away : first < start ? .early : .late
            last = ends
        }
        self.kind = kind
        self.first = first
        self.start = start
        self.days = days
    }

    /// A saved booking against its trip (nil for your home city's collection, which has no dates).
    init?(_ b: Booking, trip: Trip) {
        guard !trip.isLocal else { return nil }
        self.init(kind: b.bookingKind, startAt: b.startAt, endAt: b.endAt, start: trip.startDate, days: trip.dayCount)
    }

    // MARK: In words

    private var noun: String {
        switch kind {
        case .flight: "flight"
        case .hotel: "stay"
        case .reservation: "table"
        case .tour: "tour"
        case .car: "car"
        case .other: "booking"
        }
    }

    private static func span(_ days: Int) -> String {
        days >= 14 ? Fmt.plural(days / 7, "week") : Fmt.plural(max(1, days), "day")
    }

    /// "This flight is 11 weeks after your trip".
    var title: String {
        switch fit {
        case .away where first > end: "This \(noun) is \(Self.span(BookingTime.days(from: end, to: first))) after your trip"
        case .away: "This \(noun) is \(Self.span(BookingTime.days(from: last, to: start))) before your trip"
        case .early: "This \(noun) starts \(Self.span(BookingTime.days(from: first, to: start))) before your trip"
        case .late: "This \(noun) ends \(Self.span(BookingTime.days(from: end, to: last))) after your trip"
        }
    }

    /// The same for a booking already on the trip: "AF 007 is outside your trip".
    func title(for name: String) -> String {
        switch fit {
        case .away: "\(name) is outside your trip"
        case .early: "\(name) starts before your trip"
        case .late: "\(name) ends after your trip"
        }
    }

    static func range(_ a: String, _ b: String) -> String {
        guard let x = Fmt.day(a), let y = Fmt.day(b) else { return a }
        return a == b ? x.formatted(.dateTime.month(.abbreviated).day()) : Fmt.range(x, y)
    }

    /// "Flight Apr 9 · Trip Jan 20–23".
    var dates: String { "\(noun.capitalized) \(Self.range(first, last)) · Trip \(Self.range(start, end))" }
    var changeLabel: String { "Change the \(noun)’s date" }

    // MARK: Putting it right

    /// New dates for the trip that take this booking in, with its other bookings.
    struct Fix: Equatable {
        let start: String
        let days: Int
        let longer: Int  // days added, when the trip still covers the dates it has; 0 when it moves

        var label: String {
            longer > 0 ? "Add \(Fmt.plural(longer, "day")) to the trip"
                : "Move the trip to \(DateClash.range(start, BookingTime.addDays(start, days - 1)))"
        }
        var short: String { longer > 0 ? "Add \(Fmt.plural(longer, "day"))" : "Move trip" }
    }

    /// Makes the trip longer when this booking is close to it, or others fit the dates it has; otherwise moves it,
    /// together with any others that are off in the same way. Trips go up to 21 days.
    func fix(others: [Booking]) -> Fix? {
        let dated = others.filter { $0.startDay != nil }
        let off = dated.compactMap { DateClash(kind: $0.bookingKind, startAt: $0.startAt, endAt: $0.endAt, start: start, days: days) }
        let a = min(first, start), z = max(last, end)
        let total = BookingTime.days(from: a, to: z) + 1
        if fit != .away || off.count < dated.count || total - days <= 3, total <= 21 {
            return total > days ? Fix(start: a, days: total, longer: total - days) : nil
        }
        guard fit == .away else { return nil }
        let gone = off.filter { $0.fit == .away }
        let from = ([first] + gone.map(\.first)).min() ?? first
        let to = ([last] + gone.map(\.last)).max() ?? last
        let all = BookingTime.days(from: from, to: to) + 1
        if all <= 21 { return Fix(start: from, days: max(days, all), longer: 0) }
        return Fix(start: first, days: min(21, max(days, BookingTime.days(from: first, to: last) + 1)), longer: 0)
    }

    // MARK: "Both are right"

    private static let store = "bookings.kept"

    /// This booking on these dates: changing either brings the warning back.
    func key(tripId: String, title: String) -> String {
        "\(tripId):\(title.replacingOccurrences(of: "|", with: " ")):\(first):\(last):\(start):\(days)"
    }

    static func keep(_ key: String) {
        let kept = (UserDefaults.standard.string(forKey: store) ?? "").split(separator: "|").map(String.init)
        UserDefaults.standard.set((kept + [key]).suffix(50).joined(separator: "|"), forKey: store)
    }

    static func isKept(_ key: String) -> Bool {
        (UserDefaults.standard.string(forKey: store) ?? "").split(separator: "|").contains(Substring(key))
    }
}
