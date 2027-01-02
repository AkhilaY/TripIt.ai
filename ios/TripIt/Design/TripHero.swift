import SwiftUI

/// How far a trip's page is scrolled, for the header that folds down as the page comes up.
@MainActor @Observable
final class TripHero {
    private static let most: CGFloat = 256  // no header is taller than this
    static let space = "trip-page"

    /// How much of the header shows under the navigation bar before the page starts: room for the photo, for a pass with
    /// its flight, or for a pass without one yet.
    static func block(photo: Bool, flight: Bool) -> CGFloat { photo ? most : flight ? 202 : 150 }

    /// Below zero while the page is pulled down; stops counting once any header is as small as it gets.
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
        set(headers > 0 ? measured : Self.most)
    }

    /// Back to the top, for a list that's just been opened.
    func reset() {
        raw = nil
        move(0)
    }

    private func set(_ y: CGFloat) {
        let y = min(y, Self.most)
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

/// The header of a trip's page: the city's photo with the trip's name; without a photo, the header is the trip's boarding
/// pass from edge to edge, and its stub is the top of the page (`PassStub`). As the page comes up it folds down to the
/// navigation bar and stays there with the name, and the dates or the route.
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
        let block = TripHero.block(photo: photo != nil, flight: !info.legs.isEmpty)
        GeometryReader { geo in
            let inset = geo.safeAreaInsets.top
            let width = geo.size.width
            ZStack(alignment: .top) {
                HeaderPicture(photo: photo, tone: tone, hero: hero, folded: folded, block: block, width: width, inset: inset)
                if let photo {
                    HeaderName(name: info.name, when: when, credit: photo.credit, hero: hero, folded: folded, block: block,
                               width: width, inset: inset, side: side)
                } else {
                    HeaderPass(info: info, when: when, tone: tone, hero: hero, strip: strip, folded: folded, block: block,
                               width: width, inset: inset, side: side)
                }
            }
            .modifier(HeaderFold(hero: hero, strip: strip, folded: folded, block: block, width: width, inset: inset))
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
    let block: CGFloat
    let width: CGFloat
    let inset: CGFloat

    func body(content: Content) -> some View {
        let y = folded ? block : min(block, hero.offset)
        content
            // Once the strip in front has taken over, nothing extra: it would show through the gaps between sections.
            .frame(width: width, height: block + inset - y + (strip || y >= block * 0.7 ? 0 : 40), alignment: .top)
            .clipped()
            .opacity(strip && y < block * 0.7 ? 0 : 1)
    }
}

/// The photo, which drifts up more slowly than the page and stretches when it's pulled down; or the trip's colour.
private struct HeaderPicture: View {
    let photo: ScenePhoto?
    let tone: PassTone
    let hero: TripHero
    let folded: Bool
    let block: CGFloat
    let width: CGFloat
    let inset: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let y = folded ? block : min(block, hero.offset)
        let full = block + inset
        let q = max(0, y / block)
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

/// The header as a boarding pass: the name, dates and days to go, and the route in large airport codes along the bottom.
/// As it folds, the name moves to the middle of the bar and the route draws in under it, in place of the dates; without a
/// flight yet, the dates go there. Every piece is only moved, scaled and faded, never laid out again.
private struct HeaderPass: View {
    let info: TicketInfo
    let when: String
    let tone: PassTone
    let hero: TripHero
    let strip: Bool
    let folded: Bool
    let block: CGFloat
    let width: CGFloat
    let inset: CGFloat
    let side: CGFloat
    @State private var nameSize = CGSize(width: 200, height: 41)
    @State private var whenWidth: CGFloat = 120
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let nameFont: CGFloat = 34, codeFont: CGFloat = 44, smallCode: CGFloat = 14

    var body: some View {
        let y = folded ? block : min(block, hero.offset)
        let q = max(0, y / block)
        let bottom = block + inset - y
        let ink = tone.ink
        ZStack(alignment: .topLeading) {
            if reduceMotion {
                pieces(ink, q: 0, bottom: block + inset).opacity(1 - min(1, q * 2))
                pieces(ink, q: 1, bottom: inset).opacity(min(1, max(0, (q - 0.7) / 0.3)))
            } else {
                pieces(ink, q: q, bottom: bottom)
            }
            Rectangle().fill(PassTone.foil).frame(width: width, height: 1.5).offset(y: bottom - 1.5)
        }
        .frame(width: width, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func pieces(_ ink: PassInk, q: CGFloat, bottom: CGFloat) -> some View {
        let flight = !info.legs.isEmpty
        let over = ease(q / 0.45)  // to the middle, before it reaches the height of the buttons
        let small = min(19 / Self.nameFont, (width - 2 * side) / max(1, nameSize.width))
        let s = 1 + (small - 1) * ease(q / 0.6)
        let nameTop = flight ? mix(inset + 4, inset - 45, ease((q - 0.12) / 0.62)) : mix(bottom - 98, inset - 45, ease((q - 0.3) / 0.7))
        let t = 1 + (min(12.5 / 15, (width - 2 * side) / max(1, whenWidth)) - 1) * q
        let whenTop = flight ? nameTop + nameSize.height * s : mix(bottom - 56, inset - 22, ease((q - 0.3) / 0.7))
        return ZStack(alignment: .topLeading) {
            Text(info.name).font(Theme.serif(Self.nameFont)).foregroundStyle(ink.title).lineLimit(1).minimumScaleFactor(0.6)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { nameSize = $0 }
                .frame(width: max(60, width - 124), alignment: .leading)
                .scaleEffect(s, anchor: .topLeading)
                .offset(x: mix(20, (width - nameSize.width * s) / 2, over), y: nameTop)
            Text(when).font(Theme.text(.subheadline)).foregroundStyle(ink.small).lineLimit(1)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { whenWidth = $0 }
                .frame(width: width - 40, alignment: .leading)
                .scaleEffect(t, anchor: .topLeading)
                .offset(x: mix(20, (width - whenWidth * t) / 2, over), y: whenTop)
                .opacity(flight ? 1 - clamp(q / 0.3) : 1)
            if !strip {  // long gone by the time the strip shows
                PassDays(days: info.daysToGo, ink: ink, size: 22)
                    .frame(width: width - 20, alignment: .trailing)
                    .offset(y: flight ? inset + 6 : bottom - 102)
                    .opacity(1 - clamp(q * 3.2))
            }
            if flight { route(ink, q: q, bottom: bottom) }
        }
    }

    /// The route, large and then small. Shrunk letters would be soft in the bar, so a small row takes over on the way.
    private func route(_ ink: PassInk, q: CGFloat, bottom: CGFloat) -> some View {
        let p = ease((q - 0.15) / 0.85)
        let least = Self.smallCode / Self.codeFont
        let s = mix(1, least, p)
        let swap = clamp((p - 0.7) / 0.3)
        let top = bottom - mix(72, 23, p)
        let full = width - 40
        return ZStack(alignment: .top) {
            row(ink, code: Self.codeFont, plane: 17, gap: 12).frame(width: full)
                .scaleEffect(s, anchor: .top)
                .opacity(1 - swap)
            row(ink, code: Self.smallCode, plane: 9, gap: 5).frame(width: full * least)
                .scaleEffect(s / least, anchor: .top)
                .opacity(swap)
        }
        .frame(width: width)
        .offset(y: top)
    }

    private func row(_ ink: PassInk, code: CGFloat, plane: CGFloat, gap: CGFloat) -> some View {
        HStack(spacing: gap) {
            city(info.legs.first?.origin, code, ink)
            HStack(spacing: gap * 0.6) {
                dash(code)
                Image(systemName: "airplane").font(.system(size: plane))
                dash(code)
            }
            .foregroundStyle(ink.accent)
            city(info.legs.last?.destination, code, ink)
        }
    }

    private func city(_ place: String?, _ size: CGFloat, _ ink: PassInk) -> some View {
        Text(Journeys.short(place)).font(Theme.serif(size)).foregroundStyle(ink.title)
            .lineLimit(1).minimumScaleFactor(0.4).layoutPriority(1)
    }

    private func dash(_ code: CGFloat) -> some View {
        BoardingPass.Line().stroke(style: StrokeStyle(lineWidth: code > 20 ? 1.5 : 1, dash: code > 20 ? [4, 4] : [2.5, 2.5])).frame(height: 1.5)
    }

    private func clamp(_ x: CGFloat) -> CGFloat { min(1, max(0, x)) }
    private func mix(_ a: CGFloat, _ b: CGFloat, _ p: CGFloat) -> CGFloat { a + (b - a) * p }
    private func ease(_ x: CGFloat) -> CGFloat {
        let x = clamp(x)
        return x < 0.5 ? 4 * x * x * x : 1 - pow(2 - 2 * x, 3) / 2
    }
}

/// The pass's stub, as the top of the page under a header without a photo: the departure and a barcode, or "Add your
/// flight". Tapping it opens the trip's bookings.
struct PassStub: View {
    let info: TicketInfo
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                if let first = info.legs.first {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("DEPARTS").font(Theme.text(.caption2, weight: .semibold)).kerning(1.6).foregroundStyle(Theme.secondary)
                        Text(BoardingPass.departure(first)).font(Theme.text(.subheadline, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 8)
                    Barcode(seed: info.name, color: Theme.label).frame(width: 104, height: 30).accessibilityHidden(true)
                } else {
                    Label("Add your flight", systemImage: "airplane").font(Theme.text(.subheadline, weight: .semibold))
                    Spacer()
                    Image(systemName: "chevron.right").font(Theme.text(.footnote, weight: .medium)).foregroundStyle(Theme.tertiary)
                }
            }
            .foregroundStyle(Theme.label)
            .padding(.horizontal, 20)
            .frame(height: 72)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle())
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        // Where the stub would tear off.
        .overlay(alignment: .bottom) {
            BoardingPass.Line().stroke(Theme.chipBorder, style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [0.1, 5]))
                .frame(height: 2).padding(.horizontal, 20).accessibilityHidden(true)
        }
    }
}

/// The trip's name and dates over its photo: large at the bottom left, shrinking towards the middle of the bar as it folds.
private struct HeaderName: View {
    let name: String
    let when: String
    let credit: String
    let hero: TripHero
    let folded: Bool
    let block: CGFloat
    let width: CGFloat
    let inset: CGFloat
    let side: CGFloat
    @State private var nameSize = CGSize(width: 200, height: 43)
    @State private var whenWidth: CGFloat = 120
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let y = folded ? block : min(block, hero.offset)
        let q = max(0, y / block)
        let bottom = block + inset - y
        ZStack(alignment: .topLeading) {
            if !reduceMotion {
                let e = q < 0.5 ? 4 * q * q * q : 1 - pow(2 - 2 * q, 3) / 2
                let small = min(19 / 36, (width - 2 * side) / max(1, nameSize.width))
                let s = 1 + (small - 1) * q
                let t = 1 + (min(12.5 / 15, (width - 2 * side) / max(1, whenWidth)) - 1) * q  // clear of the buttons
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
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(Theme.serif(36)).lineLimit(1).minimumScaleFactor(0.6)
                    Text(when).font(Theme.text(.subheadline)).lineLimit(1)
                }
                .padding(.horizontal, 20)
                .offset(y: bottom - 88).opacity(1 - min(1, q * 2))
                VStack(spacing: 0) {
                    Text(name).font(Theme.serif(19)).lineLimit(1).minimumScaleFactor(0.7)
                    Text(when).font(Theme.text(.caption)).lineLimit(1).minimumScaleFactor(0.7)
                }
                .frame(width: max(60, width - 2 * side))
                .frame(width: width)
                .offset(y: bottom - 43)
                .opacity(min(1, max(0, (q - 0.7) / 0.3)))
            }
            Text(credit).font(Theme.text(.caption2)).lineLimit(1)
                .frame(width: width - 40, alignment: .trailing)
                .offset(x: 20, y: bottom - 22)
                .opacity(0.7 * max(0, 1 - 3 * q))
        }
        .foregroundStyle(.white)
        .frame(width: width, alignment: .topLeading)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// The list's first row: the room the header shows through. It says the header for VoiceOver.
struct TripHeaderSpace: View {
    let info: TicketInfo
    let hero: TripHero
    let block: CGFloat

    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: block)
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
