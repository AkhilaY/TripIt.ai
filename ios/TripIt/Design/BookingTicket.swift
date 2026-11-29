import SwiftUI

/// A booking as a ticket, for checking what was read: a flight's route and times (+1 when it lands the next day),
/// a stay's check-in and check-out and nights, or a table's or tour's time and place. Tap it to change anything.
struct BookingTicket: View {
    let fields: BookingFields

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(fields.kind.formLabel, systemImage: symbol).font(Theme.text(.footnote, weight: .medium))
                Spacer()
                if let extra = headerNote { Text(extra).font(Theme.text(.footnote)).lineLimit(1) }
            }
            .foregroundStyle(Theme.label)
            .padding(.horizontal, 16).padding(.vertical, 11)
            .background(Theme.dynamic(0xEFE7DD, 0x2B241D))
            Group {
                switch fields.kind {
                case .flight: flight
                case .hotel: stay
                default: other
                }
            }
            .padding(16)
            dashed
            HStack {
                if fields.confirmation.isEmpty {
                    Text("No confirmation number").foregroundStyle(Theme.secondary)
                    Spacer()
                    Text("Add").foregroundStyle(Theme.link)
                } else {
                    Text("Confirmation").foregroundStyle(Theme.secondary)
                    Spacer()
                    Text(fields.confirmation).font(Theme.text(.subheadline, weight: .medium)).foregroundStyle(Theme.label)
                }
            }
            .font(Theme.text(.subheadline))
            .padding(.horizontal, 16).padding(.vertical, 12)
            if !fields.notes.isEmpty {
                Text(fields.notes).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary)
                    .padding(.horizontal, 16).padding(.bottom, 14)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(Theme.background)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Theme.border, lineWidth: 1))
    }

    // MARK: Kinds

    private var flight: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .bottom, spacing: 8) {
                end(fields.origin, align: .leading)
                VStack(spacing: 4) {
                    Image(systemName: "airplane").font(.system(size: 13, weight: .light)).foregroundStyle(Theme.tertiary)
                    Rectangle().fill(Theme.border).frame(height: 1)
                }
                .frame(maxWidth: .infinity).padding(.bottom, 10)
                end(fields.destination, align: .trailing)
            }
            HStack(alignment: .top) {
                when(fields.startAt, label: "Departs")
                Spacer()
                when(fields.endAt, label: "Arrives", trailing: true, plus: daysLater)
            }
        }
    }

    private var stay: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(fields.title.isEmpty ? "Your stay" : fields.title).font(Theme.serif(24)).foregroundStyle(Theme.label)
                if !fields.address.isEmpty { Text(fields.address).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary) }
            }
            HStack(alignment: .top) {
                when(fields.startAt, label: "Check in")
                Spacer()
                if let n = nights { Text(Fmt.plural(n, "night")).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).padding(.top, 14) }
                Spacer()
                when(fields.endAt, label: "Check out", trailing: true)
            }
        }
    }

    private var other: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(fields.title.isEmpty ? fields.kind.formLabel : fields.title).font(Theme.serif(24)).foregroundStyle(Theme.label)
            if !fields.address.isEmpty || !fields.origin.isEmpty {
                Text(fields.address.isEmpty ? fields.origin : fields.address).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary)
            }
            HStack(alignment: .top) {
                when(fields.startAt, label: fields.kind.startLabel)
                Spacer()
                if let guests = fields.partySize, fields.kind.hasGuests {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("GUESTS").font(Theme.text(.caption2, weight: .medium)).kerning(1.4).foregroundStyle(Theme.secondary)
                        Text("\(guests)").font(Theme.text(.subheadline, weight: .medium))
                    }
                } else if fields.endAt != nil, let label = fields.kind.endLabel {
                    when(fields.endAt, label: label, trailing: true)
                }
            }
        }
    }

    // MARK: Pieces

    /// An airport: its code large, and the city's name above when the booking gave one ("Chicago (ORD)").
    private func end(_ place: String, align: HorizontalAlignment) -> some View {
        let code = Journeys.code(place)
        let name = Journeys.cityName(place)
        return VStack(alignment: align, spacing: 2) {
            Text(code != nil && name.count > 3 ? name.uppercased() : " ").font(Theme.text(.caption2, weight: .medium)).kerning(1.4)
                .foregroundStyle(Theme.secondary).lineLimit(1)
            Text(place.isEmpty ? "—" : (code ?? name)).font(Theme.serif(code == nil ? 22 : 34)).foregroundStyle(Theme.label)
                .lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    private func when(_ value: String?, label: String, trailing: Bool = false, plus: Int = 0) -> some View {
        VStack(alignment: trailing ? .trailing : .leading, spacing: 2) {
            Text(label.uppercased()).font(Theme.text(.caption2, weight: .medium)).kerning(1.4).foregroundStyle(Theme.secondary)
            if let value, let day = Fmt.day(String(value.prefix(10))) {
                Text(day.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))).font(Theme.text(.subheadline))
                    .foregroundStyle(Theme.label)
                HStack(spacing: 4) {
                    if value.count > 10 { Text(Fmt.clock(String(value.suffix(5)))).font(Theme.text(.title3, weight: .medium)) }
                    if plus > 0 {
                        Text("+\(plus)").font(Theme.text(.caption2, weight: .semibold)).foregroundStyle(Theme.background)
                            .padding(.horizontal, 5).padding(.vertical, 1).background(Theme.label, in: RoundedRectangle(cornerRadius: 5))
                    }
                }
                .foregroundStyle(Theme.label)
            } else {
                Text("Add").font(Theme.text(.subheadline)).foregroundStyle(Theme.link)
            }
        }
    }

    private var dashed: some View {
        BoardingPass.Line().stroke(Theme.border, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])).frame(height: 1).padding(.horizontal, 12)
    }

    private var daysLater: Int {
        guard let s = fields.startAt, let e = fields.endAt else { return 0 }
        return max(0, BookingTime.days(from: String(s.prefix(10)), to: String(e.prefix(10))))
    }

    private var nights: Int? {
        guard let s = fields.startAt, let e = fields.endAt else { return nil }
        let n = BookingTime.days(from: String(s.prefix(10)), to: String(e.prefix(10)))
        return n > 0 ? n : nil
    }

    private var headerNote: String? {
        switch fields.kind {
        case .flight: fields.title.isEmpty ? nil : fields.title
        case .reservation, .tour: fields.partySize.map { Fmt.plural($0, "guest") }
        default: nil
        }
    }

    private var symbol: String {
        switch fields.kind {
        case .flight: "airplane"
        case .hotel: "bed.double.fill"
        case .reservation: "fork.knife"
        case .tour: "ticket.fill"
        case .car: "car.fill"
        case .other: "doc.text"
        }
    }
}
