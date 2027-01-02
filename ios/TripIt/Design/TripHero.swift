import SwiftUI

/// How far a trip's page is scrolled, for the header that folds down as the page comes up.
@MainActor @Observable
final class TripHero {
    static let block: CGFloat = 256  // the header showing under the navigation bar, before the page starts
    static let space = "trip-page"

    /// Below zero while the page is pulled down; never more than `block`, when the header is as small as it gets.
    private(set) var offset: CGFloat = 0
    @ObservationIgnored private var measured: CGFloat = 0
    @ObservationIgnored private var headers = 0  // Places and Plan each have one; both exist for a moment while switching

    /// The bar's height. Kept apart from the list's own inset, which grows while it refreshes.
    @ObservationIgnored var inset: CGFloat = 0 {
        didSet { if let raw { move(raw + inset) } }
    }
    @ObservationIgnored private var raw: CGFloat?

    func scrolled(to contentOffset: CGFloat) {
        raw = contentOffset
        if inset > 0 { move(contentOffset + inset) }
    }

    func move(_ y: CGFloat) {
        measured = y
        set(y)
    }

    /// iOS 17 only measures rows on screen, so the header leaving and coming back are told apart here.
    func header(showing: Bool) {
        headers += showing ? 1 : -1
        set(headers > 0 ? measured : Self.block)
    }

    /// Back to the top, for a list that's just been opened.
    func reset() {
        raw = nil
        move(0)
    }

    private func set(_ y: CGFloat) {
        let y = min(y, Self.block)
        if offset != y { offset = y }
    }
}

extension View {
    /// Reports this list's scrolling to the header behind it.
    func scrolls(_ hero: TripHero) -> some View { modifier(ScrollsHero(hero: hero)) }

    /// iOS 26 shades the page under the navigation bar; the trip's header is drawn there instead.
    @ViewBuilder func noEdgeShade() -> some View {
        if #available(iOS 26.0, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

private struct ScrollsHero: ViewModifier {
    let hero: TripHero

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in hero.scrolled(to: y) }
        } else {
            content.coordinateSpace(.named(TripHero.space))
        }
    }
}

/// The header of a trip's page: the city's photo with the trip's name, or the trip's colour with its boarding pass until
/// there's a photo. As the page comes up it folds down to the navigation bar and stays there with the name and dates.
///
/// It's drawn twice, pixel for pixel the same: behind the list, so pulling down still shows the refresh spinner over it,
/// and as a `strip` in front of the list once it's nearly folded, so the rows pass under it.
struct TripHeader: View {
    let info: TicketInfo
    let places: Int
    let tone: PassTone
    let hero: TripHero
    var strip = false
    var folded = false  // the map: always the small header
    let side: CGFloat  // room for the bar's buttons on each side of the name

    var body: some View {
        let photo = CityPhotoBook.shared.photo(for: info.photoCity)
        let when = info.when.isEmpty ? Fmt.plural(places, "place") : info.when
        GeometryReader { geo in
            let inset = geo.safeAreaInsets.top
            let width = geo.size.width
            ZStack(alignment: .top) {
                HeaderPicture(photo: photo, tone: tone, hero: hero, folded: folded, width: width, inset: inset)
                if photo == nil && !strip {
                    BoardingPass(info: info, tone: tone, edged: true) {}
                        .padding(.horizontal, 28)
                        .modifier(HeaderPass(hero: hero, inset: inset))
                }
                HeaderName(name: info.name, when: when, ink: photo == nil ? tone.ink : .photo, credit: photo?.credit, hero: hero,
                           folded: folded, width: width, inset: inset, side: side)
            }
            .modifier(HeaderFold(hero: hero, strip: strip, folded: folded, width: width, inset: inset))
            .offset(y: -inset)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { if !strip { hero.inset = $0 } }
        .allowsHitTesting(false)
        .accessibilityHidden(true)  // the list's first row says it
        .task(id: info.photoCity) { await CityPhotoBook.shared.load(city: info.photoCity, country: info.photoCountry) }
    }
}

/// Cuts the header off where the page starts. Behind the list it goes on a little further, under the page's own top, so
/// a fast scroll never shows a gap between them.
private struct HeaderFold: ViewModifier {
    let hero: TripHero
    let strip: Bool
    let folded: Bool
    let width: CGFloat
    let inset: CGFloat

    func body(content: Content) -> some View {
        let y = folded ? TripHero.block : hero.offset
        content
            // Once the strip in front has taken over, nothing extra: it would show through the gaps between sections.
            .frame(width: width, height: TripHero.block + inset - y + (strip || y >= TripHero.block * 0.7 ? 0 : 40), alignment: .top)
            .clipped()
            .opacity(strip && y < TripHero.block * 0.7 ? 0 : 1)
    }
}

/// The photo, which drifts up more slowly than the page and stretches when it's pulled down; or the trip's colour.
private struct HeaderPicture: View {
    let photo: ScenePhoto?
    let tone: PassTone
    let hero: TripHero
    let folded: Bool
    let width: CGFloat
    let inset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let y = folded ? TripHero.block : hero.offset
        let full = TripHero.block + inset
        let q = max(0, y / TripHero.block)
        ZStack(alignment: .top) {
            tone.fill.frame(height: full + 40 + max(0, -y))
            if let photo {
                RemoteImage(url: photo.large) { Color.clear }
                    .frame(width: width, height: full + 40)
                    .scaleEffect(1 + max(0, -y) / full, anchor: .top)
                    .offset(y: reduceMotion ? 0 : -0.38 * max(0, y))
                LinearGradient(stops: [.init(color: .black.opacity(0.42 + 0.08 * q), location: 0), .init(color: .black.opacity(0.14 + 0.28 * q), location: 0.45),
                                       .init(color: .black.opacity(0.66 - 0.16 * q), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: full - y)
                Color.black.opacity(0.66 - 0.16 * q).frame(height: 40).offset(y: full - y)
            }
        }
        .animation(.easeOut(duration: 0.35), value: photo)
    }
}

/// The boarding pass on a header without a photo: the page slides over it as it fades.
private struct HeaderPass: ViewModifier {
    let hero: TripHero
    let inset: CGFloat

    func body(content: Content) -> some View {
        let y = hero.offset
        let q = max(0, y / TripHero.block)
        content
            .offset(y: inset + 18 - (y > 0 ? 0.12 * y : 0.5 * y))
            .opacity(1 - min(1, max(0, (q - 0.3) / 0.4)))
    }
}

/// The trip's name and dates. Over a photo they start large at its bottom left, and shrink towards the middle of the bar
/// as it folds. With a boarding pass, which has them already, they only appear at the end.
private struct HeaderName: View {
    let name: String
    let when: String
    let ink: PassInk
    let credit: String?
    let hero: TripHero
    let folded: Bool
    let width: CGFloat
    let inset: CGFloat
    let side: CGFloat
    @State private var nameSize = CGSize(width: 200, height: 43)
    @State private var whenWidth: CGFloat = 120
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let y = folded ? TripHero.block : hero.offset
        let q = max(0, y / TripHero.block)
        let bottom = TripHero.block + inset - y
        ZStack(alignment: .topLeading) {
            if credit != nil, !reduceMotion {
                let e = q < 0.5 ? 4 * q * q * q : 1 - pow(2 - 2 * q, 3) / 2
                let small = min(19 / 36, (width - 2 * side) / max(1, nameSize.width))
                let s = 1 + (small - 1) * q
                let t = 1 + (12.5 / 15 - 1) * q
                let top = bottom - 88 + 45 * q
                Text(name).font(Theme.serif(36)).lineLimit(1).minimumScaleFactor(0.6)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { nameSize = $0 }
                    .frame(width: width - 40, alignment: .leading)
                    .scaleEffect(s, anchor: .topLeading)
                    .offset(x: 20 + ((width - nameSize.width * s) / 2 - 20) * e, y: top)
                Text(when).font(Theme.text(.subheadline)).lineLimit(1)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { whenWidth = $0 }
                    .frame(width: width - 40, alignment: .leading)
                    .scaleEffect(t, anchor: .topLeading)
                    .offset(x: 20 + ((width - whenWidth * t) / 2 - 20) * e, y: top + nameSize.height * s)
            } else {
                if credit != nil {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(name).font(Theme.serif(36)).lineLimit(1).minimumScaleFactor(0.6)
                        Text(when).font(Theme.text(.subheadline)).lineLimit(1)
                    }
                    .padding(.horizontal, 20)
                    .offset(y: bottom - 88).opacity(1 - min(1, q * 2))
                }
                VStack(spacing: 0) {
                    Text(name).font(Theme.serif(19)).foregroundStyle(ink.title).lineLimit(1).minimumScaleFactor(0.7)
                    Text(when).font(Theme.text(.caption)).foregroundStyle(ink.small).lineLimit(1)
                }
                .frame(width: max(60, width - 2 * side))
                .frame(width: width)
                .offset(y: bottom - 43)
                .opacity(min(1, max(0, (q - 0.7) / 0.3)))
            }
            if let credit {
                Text(credit).font(Theme.text(.caption2)).lineLimit(1)
                    .frame(width: width - 40, alignment: .trailing)
                    .offset(x: 20, y: bottom - 22)
                    .opacity(0.7 * max(0, 1 - 3 * q))
            }
        }
        .foregroundStyle(.white)
        .frame(width: width, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// The list's first row: the room the header shows through. It says the header for VoiceOver, and on a pass that asks for
/// a flight it opens the bookings.
struct TripHeaderSpace: View {
    let info: TicketInfo
    let hero: TripHero
    let addFlight: (() -> Void)?

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: TripHero.block)
            .contentShape(Rectangle())
            .onTapGesture { addFlight?() }
            .accessibilityElement()
            .accessibilityLabel([info.name, info.when].filter { !$0.isEmpty }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            .modifier(MeasuresHero(hero: hero))
    }
}

/// iOS 17's way to follow the scrolling (see `scrolls`).
private struct MeasuresHero: ViewModifier {
    let hero: TripHero

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(TripHero.space)).minY } action: { hero.move(-$0) }
                .onAppear { hero.header(showing: true) }
                .onDisappear { hero.header(showing: false) }
        }
    }
}
