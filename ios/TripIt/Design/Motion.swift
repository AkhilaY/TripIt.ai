import SwiftUI

/// The space a page's sticky titles measure themselves in. Put `.stickyPage()` on the page's ScrollView.
enum StickyPage {
    static let name = "sticky-page"
    static let title: CGFloat = 46  // the height of a title that stays with its picture
    static let content: CGFloat = 42  // where that picture stops, under its title
}

extension View {
    func stickyPage() -> some View { coordinateSpace(.named(StickyPage.name)) }

    /// Stops `top` from the top of the page while its part scrolls, for `travel` points, and then leaves with it. `from` is
    /// its place inside the part, so everything pinned with the same `travel` leaves together. With Reduce Motion it just scrolls.
    func pins(to top: CGFloat, from: CGFloat, travel: CGFloat) -> some View { modifier(Pins(top: top, from: from, travel: travel)) }

    /// A card fades and grows into place as it comes up from the bottom of the page. With Reduce Motion it only fades.
    func reveals() -> some View { modifier(Reveals()) }

    /// A plain list's section header: the page's own colour behind it, so rows pass under it cleanly.
    func stickyListHeader() -> some View {
        textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 14).padding(.bottom, 8)
            .background(Theme.background.padding(.horizontal, -40).padding(.top, -12))
    }
}

/// A part of a page whose header stays at the top while its content scrolls under it, until the next part pushes it
/// away. The header is moved as it's drawn, not laid out again, so scrolling stays smooth. `bleed` is the page's side
/// margin, which the header's background covers.
struct StickySection<Header: View, Content: View>: View {
    var bleed: CGFloat = 20
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content
    @State private var height: CGFloat = 0

    var body: some View {
        let height = self.height
        VStack(alignment: .leading, spacing: 0) {
            header()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background {
                    Theme.background
                        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 0.5) }
                        .padding(.horizontal, -bleed)
                        .visualEffect { view, geo in
                            // Only once it's stuck: before that it would cover the shadow of the card above.
                            view.opacity(geo.frame(in: .named(StickyPage.name)).minY < 1 ? 1 : 0)
                        }
                }
                .visualEffect { view, geo in
                    let y = geo.frame(in: .named(StickyPage.name)).minY
                    return view.offset(y: min(max(0, -y), max(0, height - geo.size.height)))
                }
                .zIndex(1)
            content()
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { self.height = $0 }
    }
}

/// A title for a sticky header: full size on the page, and smaller by the time it reaches the top.
struct ShrinkingTitle: View {
    let text: String
    var size: CGFloat = 25
    var small: CGFloat = 0.72
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let change = reduceMotion ? 0 : 1 - small
        Text(text).font(Theme.serif(size)).foregroundStyle(Theme.label).lineLimit(1)
            .accessibilityAddTraits(.isHeader)
            .visualEffect { view, geo in
                let y = geo.frame(in: .named(StickyPage.name)).minY
                let p = min(1, max(0, 1 - (y - 8) / 46))
                return view.scaleEffect(1 - change * p, anchor: .leading)
            }
    }
}

private struct Pins: ViewModifier {
    let top: CGFloat
    let from: CGFloat
    let travel: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let most = reduceMotion ? 0 : max(0, travel + top - from)
        let top = self.top
        content.visualEffect { view, geo in
            view.offset(y: min(max(0, top - geo.frame(in: .named(StickyPage.name)).minY), most))
        }
    }
}

/// One of a column of cards that slide over one another: each stops under the title, and shrinks and darkens as the next
/// covers it. Moved as it's drawn, so nothing is laid out while scrolling.
struct CardStack: ViewModifier {
    static let card: CGFloat = 220
    static let gap: CGFloat = 14
    static let step = card + gap
    let index: Int
    let count: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let after = CGFloat(count - 1 - index)
        let still = reduceMotion
        let stop = StickyPage.content, step = Self.step, card = Self.card
        content.visualEffect { view, geo in
            let y = geo.frame(in: .named(StickyPage.name)).minY
            // Where it is on the page: stopped, until the last card has stopped too, and then they all leave together.
            let place = max(y, stop) + min(0, y + after * step - stop)
            let covered = after >= 1 && !still ? min(1, max(0, (stop + card - y - step) / card)) : 0
            // Fully behind the next card once the one after that arrives, so a tall pile is never drawn.
            let hidden = after >= 2 && !still ? min(1, max(0, (stop + card / 2 - y - 2 * step) / (card / 2))) : 0
            return view
                .scaleEffect(1 - 0.06 * covered, anchor: .top)
                .brightness(-0.25 * covered)
                .offset(y: still ? 0 : place - y - 8 * covered)
                .opacity(1 - hidden)
        }
    }
}

private struct Reveals: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let still = reduceMotion
        content.scrollTransition(topLeading: .identity, bottomTrailing: .interactive.threshold(.visible(0.3)), axis: .vertical) { view, phase in
            view.opacity(phase.isIdentity ? 1 : 0.15)
                .scaleEffect(phase.isIdentity || still ? 1 : 0.93)
                .offset(y: phase.isIdentity || still ? 0 : 26)
        }
    }
}
