import SwiftUI

/// Days to go, on a small tile. The digits roll into place when the pass appears, with a tick.
struct CountdownBoard: View {
    let days: Int
    var size: CGFloat = 18
    let tile: Color
    let digits: Color
    @State private var shown = 0

    var body: some View {
        Text(String(shown)).font(Theme.serif(size)).kerning(2).monospacedDigit()
            .contentTransition(.numericText(value: Double(shown)))
            .foregroundStyle(digits)
            .padding(.leading, 8).padding(.trailing, 6).padding(.vertical, 1)
            .background(tile, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .sensoryFeedback(.impact(flexibility: .rigid, intensity: 0.6), trigger: shown)
            .task(id: days) {
                try? await Task.sleep(for: .milliseconds(250))
                withAnimation(.spring(duration: 0.7)) { shown = days }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Fmt.plural(days, "day") + " to go")
    }
}

/// Home with no trip coming: the cities you've saved the most in, on a departures board whose letters flip into place.
/// Tapping a city starts a trip there; the last line starts one anywhere.
struct DeparturesBoard: View {
    let cities: [Store.CityGroup]
    let onCity: (Store.CityGroup) -> Void
    let onNew: () -> Void
    @State private var beat = 0  // how far the letters have flipped
    @Environment(\.arrived) private var arrived
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let gold = Color(hex: 0xE3CBA6), small = Color(hex: 0xDCC59C)
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    private static let spins = 4  // letters a tile goes through before its own

    var body: some View {
        let names = cities.map { Array($0.name.uppercased().prefix(16)) }
        // Every line has the same tiles, as on a real board: enough for the longest name.
        let columns = max(8, names.map(\.count).max() ?? 8)
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 0) {
            if !cities.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(cities.enumerated()), id: \.element.id) { i, city in
                        Button { Haptics.tap(); onCity(city) } label: { line(names[i], row: i, columns: columns, count: city.places.count) }
                            .buttonStyle(PressStyle())
                            .accessibilityLabel("Plan a trip to \(city.name), \(Fmt.plural(city.places.count, "place")) saved")
                    }
                }
                .padding(.vertical, 12)
                Rectangle().fill(PassTone.foil).frame(height: 1)
            }
            Button { Haptics.tap(); onNew() } label: {
                HStack {
                    Text(cities.isEmpty ? "Plan a trip" : "Plan a trip somewhere new").font(Theme.text(.subheadline, weight: .semibold))
                    Spacer()
                    Image(systemName: "plus").font(.system(size: 17))
                }
                .foregroundStyle(Self.gold)
                .padding(.horizontal, 18).frame(height: 64)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
        .background(PassTone.all[2].fill)
        .clipShape(shape)
        .overlay { shape.strokeBorder(PassTone.all[2].edge.opacity(0.5), lineWidth: 0.5) }  // its outline on a black page
        .background {
            ZStack {
                shape.fill(Color(hex: 0x19110B)).padding(2).shadow(color: .black.opacity(0.14), radius: 1.5, y: 1)
                shape.fill(Color(hex: 0x19110B)).padding(8).shadow(color: Color(hex: 0x1E120A).opacity(0.34), radius: 11, y: 12)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .task(id: arrived ? cities.map(\.id).joined(separator: "|") : "") {
            guard arrived, !cities.isEmpty else { return }
            let last = Self.start(row: cities.count - 1, column: columns - 1) + Self.spins
            guard beat < last else { return }  // back from another page: the letters are already there
            if reduceMotion { beat = last; return }
            try? await Task.sleep(for: .milliseconds(300))
            while beat < last, !Task.isCancelled {
                beat += 1
                try? await Task.sleep(for: .milliseconds(55))
            }
        }
    }

    /// The beat a tile starts on: left to right, each line a little after the one above.
    private static func start(row: Int, column: Int) -> Int { column + row * 4 }

    private func line(_ name: [Character], row: Int, columns: Int, count: Int) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 2) {
                ForEach(0..<columns, id: \.self) { c in
                    tile(letter(name, row: row, column: c), columns: columns)
                }
            }
            Spacer(minLength: 0)
            Text("\(count) saved").font(Theme.text(.footnote)).foregroundStyle(Self.small).lineLimit(1)
                .frame(width: 66, alignment: .trailing)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .medium)).foregroundStyle(Self.small.opacity(0.7))
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .contentShape(Rectangle())
    }

    private func letter(_ name: [Character], row: Int, column: Int) -> Character {
        let final = column < name.count ? name[column] : " "
        let turned = beat - Self.start(row: row, column: column)
        if turned <= 0 { return " " }
        if turned >= Self.spins || final == " " { return final }
        return Self.letters[(row * 7 + column * 11 + turned * 5) % Self.letters.count]
    }

    private func tile(_ c: Character, columns: Int) -> some View {
        Text(String(c))
            .font(Theme.serif(columns <= 10 ? 17 : columns <= 13 ? 14 : 11))
            .foregroundStyle(Self.gold)
            .frame(maxWidth: 21)
            .frame(height: 30)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay { Rectangle().fill(.black.opacity(0.45)).frame(height: 1) }  // the flap's hinge
    }
}

/// Your cities, one large photo each. The title stays at the top with the city you're on, and each city slides over the
/// last one, which shrinks and darkens behind it. Tap one to open it; press and hold for more.
struct CityCards: View {
    let groups: [Store.CityGroup]
    let tripLine: (Store.CityGroup) -> String
    let onOpen: (Store.CityGroup) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ShrinkingTitle(text: "Your cities", small: 0.68)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: StickyPage.title)
                .pins(to: -5, from: 0, travel: StickyPage.title - StickyPage.content + CGFloat(groups.count - 1) * CardStack.step)
            VStack(spacing: CardStack.gap) {
                ForEach(Array(groups.enumerated()), id: \.element.id) { i, city in
                    // The menu goes on before the card is moved, so pressing and holding lifts the card itself.
                    Button { onOpen(city) } label: { card(city) }
                        .buttonStyle(PressStyle())
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .contextMenu {
                            Button { onOpen(city) } label: { Label("Open \(city.name)", systemImage: "arrow.up.right") }
                        } preview: {
                            card(city).frame(width: 340)
                        }
                        .modifier(CardStack(index: i, count: groups.count))
                        .zIndex(Double(i))
                }
            }
        }
    }

    private func card(_ city: Store.CityGroup) -> some View {
        Color.clear.frame(height: CardStack.card)
            .overlay { CityCover(city: city.name, country: city.country, fallback: city.coverURLs(width: 600)) }
            .overlay(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    LinearGradient(colors: [.black.opacity(0.55), .clear], startPoint: .top, endPoint: .center)
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(city.name).font(Theme.serif(22)).foregroundStyle(.white)
                        Text(tripLine(city)).font(Theme.text(.caption)).foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(16)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .background {  // a plain shape's shadow, which costs far less to draw than the photo's own
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(hex: 0x19110B)).padding(2)
                    .shadow(color: .black.opacity(0.18), radius: 9, y: -5)
            }
    }
}
