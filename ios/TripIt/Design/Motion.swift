import SwiftUI

/// The space a page's sticky titles measure themselves in. Put `.stickyPage()` on the page's ScrollView.
enum StickyPage { static let name = "sticky-page" }

extension View {
    func stickyPage() -> some View { coordinateSpace(.named(StickyPage.name)) }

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
