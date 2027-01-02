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
