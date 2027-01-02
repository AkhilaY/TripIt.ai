import SwiftUI

/// How far a trip's page is scrolled, for the photo behind it and the title that docks in the bar.
@MainActor @Observable
final class TripHero {
    static let block: CGFloat = 236  // the photo showing under the navigation bar, before the page starts
    static let space = "trip-page"

    private(set) var offset: CGFloat = 0
    private(set) var docked = false  // the photo is gone: the bar is white and has the trip's name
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
        set(headers > 0 ? measured : 10_000)
    }

    /// Back to the top, for a list that's just been opened.
    func reset() {
        raw = nil
        move(0)
    }

    private func set(_ y: CGFloat) {
        if offset != y { offset = y }
        let now = y >= Self.block - 10
        if docked != now { docked = now }
    }
}

extension View {
    /// Reports this list's scrolling to the photo behind it.
    func scrolls(_ hero: TripHero) -> some View { modifier(ScrollsHero(hero: hero)) }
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

/// The photo across the top of a trip's page, behind its list. As the page comes up over it, it drifts more slowly,
/// grows a little and blurs; pulling down stretches it. The page itself is drawn here too, with its rounded top.
/// Without a photo of the city it's the trip's jewel colour, as on its boarding pass.
struct TripHeroBackdrop: View {
    let info: TicketInfo
    let jewel: Int
    let hero: TripHero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let inset = geo.safeAreaInsets.top
            let full = TripHero.block + inset
            let y = hero.offset
            let p = reduceMotion ? 0 : min(1, max(0, y / TripHero.block))
            ZStack(alignment: .top) {
                Theme.background
                if y < full {
                    picture
                        .frame(width: geo.size.width, height: full + 30)
                        .clipped()
                        .blur(radius: 7 * p * p, opaque: true)
                        .scaleEffect(1 + max(0, -y) / full + 0.06 * p, anchor: .top)
                        .offset(y: -max(0, y) * (reduceMotion ? 1 : 0.42))
                }
                UnevenRoundedRectangle(topLeadingRadius: 26, topTrailingRadius: 26, style: .continuous)
                    .fill(Theme.background)
                    .frame(height: geo.size.height + inset + 400)
                    .offset(y: max(-400, full - y))
            }
            .frame(width: geo.size.width, height: geo.size.height + inset, alignment: .top)
            .clipped()
            .offset(y: -inset)
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { hero.inset = $0 }
        .accessibilityHidden(true)
        .task(id: info.photoCity) { await CityPhotoBook.shared.load(city: info.photoCity, country: info.photoCountry) }
    }

    private var picture: some View {
        ZStack {
            BoardingPass.jewelColour(jewel)
            if let photo = CityPhotoBook.shared.photo(for: info.photoCity) {
                RemoteImage(url: photo.large) { Color.clear }
            }
            LinearGradient(stops: [.init(color: .black.opacity(0.4), location: 0), .init(color: .black.opacity(0.08), location: 0.4),
                                   .init(color: .black.opacity(0.68), location: 1)], startPoint: .top, endPoint: .bottom)
        }
    }
}

/// The trip's name, flights and dates over its photo. It's the list's first row, so it scrolls with the page, and fades
/// as the name moves into the bar.
struct TripHeroTitle: View {
    let trip: TripDetail
    let info: TicketInfo
    let hero: TripHero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let p = min(1, max(0, hero.offset / TripHero.block))
        VStack(alignment: .leading, spacing: 6) {
            Spacer(minLength: 0)
            Text(info.name).font(Theme.serif(34)).lineLimit(2).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            ForEach(info.legs.prefix(2)) { LegRow(leg: $0, size: 18, ink: .white) }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text([info.stub.isEmpty ? nil : info.stub, Fmt.plural(trip.places.count, "place"),
                      info.daysToGo.flatMap { $0 > 0 ? "in " + Fmt.plural($0, "day") : nil }].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.text(.footnote)).lineLimit(2)
                Spacer(minLength: 0)
                if let photo = CityPhotoBook.shared.photo(for: info.photoCity) {
                    Text(photo.credit).font(Theme.text(.caption2)).opacity(0.65).lineLimit(1)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20).padding(.bottom, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: TripHero.block)
        .scaleEffect(reduceMotion ? 1 : 1 - 0.25 * p, anchor: .bottomLeading)
        .opacity(1 - min(1, max(0, (p - 0.45) / 0.4)))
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

/// The trip's name in the bar, rising in as the photo leaves.
struct DockedTitle: View {
    let text: String
    let shown: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(text).font(Theme.serif(17)).foregroundStyle(Theme.label).lineLimit(1)
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 14)
            .animation(.easeOut(duration: 0.22), value: shown)
            .accessibilityHidden(!shown)
    }
}
