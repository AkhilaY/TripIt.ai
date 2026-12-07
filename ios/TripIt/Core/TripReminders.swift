import Foundation
import UserNotifications

/// Reminders for your trips, scheduled on the phone (so they arrive in your time zone, even offline):
/// a week before, the evening before, time to leave for a flight, and each morning of the trip with that day's
/// first stops. Rebuilt whenever your trips or bookings change; off in Profile with "Trip reminders".
@MainActor
enum TripReminders {
    nonisolated static let enabledKey = "reminders.trips"
    nonisolated private static let prefix = "trip."

    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    static func schedule(trips: [Trip], details: [String: TripDetail], bookings: [Booking]) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        guard enabled, await center.notificationSettings().authorizationStatus == .authorized else { return }

        var requests: [UNNotificationRequest] = []
        let today = Calendar.current.startOfDay(for: Date())
        for trip in trips.sorted(by: { ($0.startDate ?? "~") < ($1.startDate ?? "~") }) {
            guard let start = trip.startDate.flatMap(Fmt.day), start >= Calendar.current.date(byAdding: .day, value: -21, to: today)! else { continue }
            let place = trip.city.isEmpty ? trip.name : trip.city
            let link = "/#/trip/\(trip.id)"
            let mine = bookings.filter { $0.tripId == trip.id }
            let flight = Journeys.outbound(mine).first

            if let week = at(start, days: -7, hour: 9) {
                requests.append(make("\(prefix)\(trip.id).week", "\(place) in a week",
                                     "Make your packing list: it's made for the weather on your dates.", link, week))
            }
            if let eve = at(start, days: -1, hour: 18) {
                let body = flight.map { f in "\(f.title) leaves at \(f.startTime.map(Fmt.clock) ?? "—"). Check in online and download your boarding pass." }
                    ?? "\(Fmt.plural(trip.dayCount, "day")), \(Fmt.plural(trip.placeCount, "place")) saved. Have a wonderful trip."
                requests.append(make("\(prefix)\(trip.id).eve", "Tomorrow: \(trip.name)", body, link, eve))
            }
            for leg in mine where leg.kind == "flight" {
                guard let day = leg.startDay.flatMap(Fmt.day), let time = leg.startTime, let m = DayBookings.minutes(time),
                      let leave = Calendar.current.date(byAdding: .minute, value: m - 180, to: day), leave > Date() else { continue }
                requests.append(make("\(prefix)\(trip.id).leave.\(leg.id)", "Time to head to the airport",
                                     "\(leg.title) to \(Journeys.short(leg.destination)) leaves at \(Fmt.clock(time)).", link, leave))
            }
            if let detail = details[trip.id] {
                for day in 1...max(1, min(detail.dayCount, 21)) {
                    let stops = detail.dayPlaces(day)
                    guard !stops.isEmpty, let morning = at(start, days: day - 1, hour: 8, minute: 30) else { continue }
                    let names = stops.prefix(3).map(\.name).joined(separator: ", ") + (stops.count > 3 ? " and more" : "")
                    let city = detail.stop(on: day)?.city ?? place
                    requests.append(make("\(prefix)\(trip.id).day\(day)", "Day \(day) in \(city)", "Today: \(names).", link, morning))
                }
            }
        }
        // iOS keeps 64 at most: the soonest first.
        for request in requests.sorted(by: { fire($0) < fire($1) }).prefix(60) {
            try? await center.add(request)
        }
    }

    private static func at(_ start: Date, days: Int, hour: Int, minute: Int = 0) -> Date? {
        guard let day = Calendar.current.date(byAdding: .day, value: days, to: start),
              let date = Calendar.current.date(bySettingHour: hour, minute: minute, second: 0, of: day), date > Date() else { return nil }
        return date
    }

    private static func make(_ id: String, _ title: String, _ body: String, _ url: String, _ date: Date) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = ["url": url]
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    private static func fire(_ r: UNNotificationRequest) -> Date {
        (r.trigger as? UNCalendarNotificationTrigger)?.nextTriggerDate() ?? .distantFuture
    }
}
