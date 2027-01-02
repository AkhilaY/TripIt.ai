import SwiftUI
import UIKit

// MARK: - Images

/// Downloads and caches photos (place photos are signed links on the server, so no headers are needed).
actor ImageLoader {
    static let shared = ImageLoader()

    /// Photos are kept on the phone too (up to 300 MB), so one seen before shows at once, even offline.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 40 << 20, diskCapacity: 300 << 20, diskPath: "photos")
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 12
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()
    /// Photos already decoded this run. Views read it while drawing, so a photo seen before shows at once instead
    /// of flashing its placeholder and fading in again (NSCache is safe to read from any thread).
    private static let memory: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 120 << 20
        return cache
    }()
    private var running: [URL: Task<UIImage?, Never>] = [:]

    static func cached(_ url: URL?) -> UIImage? {
        url.flatMap { memory.object(forKey: $0 as NSURL) }
    }

    /// A photo downloaded on an earlier run, read straight from the phone's cache. Each address is looked for once a
    /// run, so a photo that isn't there costs nothing the next time the screen is drawn.
    @discardableResult
    static func fromDisk(_ url: URL?) -> UIImage? {
        guard let url else { return nil }
        if let hit = memory.object(forKey: url as NSURL) { return hit }
        guard checked.object(forKey: url as NSURL) == nil else { return nil }
        checked.setObject(NSNumber(value: true), forKey: url as NSURL)
        guard let data = session.configuration.urlCache?.cachedResponse(for: URLRequest(url: url))?.data,
              let found = UIImage(data: data) else { return nil }
        let image = found.preparingForDisplay() ?? found  // unpacked now, not in the middle of the swipe that first shows it
        memory.setObject(image, forKey: url as NSURL, cost: Int(image.size.width * image.size.height * image.scale * image.scale * 4))
        return image
    }
    private static let checked = NSCache<NSURL, NSNumber>()

    func image(_ url: URL) async -> UIImage? {
        if let hit = Self.cached(url) { return hit }
        if let task = running[url] { return await task.value }
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await Self.session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let image = UIImage(data: data) else { return nil }
            return await image.byPreparingForDisplay() ?? image
        }
        running[url] = task
        let image = await task.value
        running[url] = nil
        if let image {
            let bytes = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            Self.memory.setObject(image, forKey: url as NSURL, cost: bytes)
        }
        return image
    }
}

/// A photo that arrived over the network, and the address it came from.
private struct LoadedPhoto {
    let key: [URL]
    let image: UIImage
}

/// A photo from TripIt (fills its frame; shows the placeholder until it loads or if it can't).
/// One already on the phone shows straight away; only a fresh download fades in.
struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: LoadedPhoto?

    var body: some View {
        let image = ImageLoader.cached(url) ?? (url != nil && loaded?.key == [url!] ? loaded?.image : nil)
        ZStack {
            placeholder()
            if let image {
                // Inside a frame-sized overlay, so the filled picture never makes this view bigger than its frame.
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.transition(.opacity)
            }
        }
        .clipped()
        .contentShape(Rectangle())  // a filled picture overflows its frame; taps must stay inside it
        .task(id: url) {
            guard let url, ImageLoader.cached(url) == nil,
                  let found = await ImageLoader.shared.image(url) else { return }
            withAnimation(.easeOut(duration: 0.35)) { loaded = LoadedPhoto(key: [url], image: found) }
        }
    }
}

/// Like RemoteImage, but tries each address in turn (a Google photo link can expire; a saved place's photo won't).
struct ChainImage<Placeholder: View>: View {
    let urls: [URL]
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: LoadedPhoto?

    var body: some View {
        let image = urls.lazy.compactMap { ImageLoader.cached($0) }.first ?? (loaded?.key == urls ? loaded?.image : nil)
        ZStack {
            placeholder()
            if let image {
                // Inside a frame-sized overlay, so the filled picture never makes this view bigger than its frame.
                Color.clear.overlay { Image(uiImage: image).resizable().scaledToFill() }.transition(.opacity)
            }
        }
        .clipped()
        .contentShape(Rectangle())  // a filled picture overflows its frame; taps must stay inside it
        .task(id: urls) {
            guard !urls.contains(where: { ImageLoader.cached($0) != nil }) else { return }
            for url in urls {
                if let found = await ImageLoader.shared.image(url) {
                    withAnimation(.easeOut(duration: 0.35)) { loaded = LoadedPhoto(key: urls, image: found) }
                    return
                }
            }
        }
    }
}

extension PlacePhoto {
    /// The photo's address at a given width (the server resizes Google photos).
    func url(width: Int) -> URL? {
        // The server keeps each photo at 400, 800 and 1200 px; asking for one of those means it's usually ready.
        let size = width <= 400 ? 400 : width <= 800 ? 800 : 1200
        return API.shared.url(url + (url.contains("?") ? "&" : "?") + "w=\(size)")
    }
}

// MARK: - Category tiles and place thumbnails

struct CategoryTile: View {
    let category: Category
    var size: CGFloat = 30

    var body: some View {
        SymbolTile(symbol: category.symbol, color: category.color, size: size)
    }
}

/// A softly tinted square with a coloured symbol, for list rows (like the web app's tiles).
struct SymbolTile: View {
    let symbol: String
    var color: Color = Theme.gray
    var size: CGFloat = 30

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
            .fill(Theme.cell)
            .frame(width: size, height: size)
            .overlay(Image(systemName: symbol).font(.system(size: size * 0.44, weight: .light)).foregroundStyle(color))
    }
}

struct PlaceThumb: View {
    let place: Place
    var size: CGFloat = 56

    var body: some View {
        let category = Category(place.category)
        RemoteImage(url: place.photos.first?.url(width: Int(size * 3))) {
            ZStack {
                Theme.cell
                Image(systemName: category.symbol).font(.system(size: size * 0.34, weight: .light)).foregroundStyle(Theme.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: min(size * 0.14, 14), style: .continuous))
    }
}

// MARK: - Place rows

struct PlaceRow: View {
    let place: Place
    var showCategory = true
    var showDay = false
    var distance: Double?
    var compact = false  // the Library: name and one line, no ratings or "Try"
    var people = false  // on a trip planned together: who saved it, in place of "Try"

    var body: some View {
        HStack(spacing: 14) {
            PlaceThumb(place: place)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(place.name)
                        .font(Theme.text(.body))
                        .strikethrough(place.visited)
                        .lineLimit(1)
                    if place.mustDo {
                        Image(systemName: "star.fill").font(Theme.text(.caption)).foregroundStyle(Theme.gold)
                    }
                    if !place.isLocated {
                        Circle().fill(Theme.warn).frame(width: 6, height: 6).accessibilityLabel("Not on the map yet")
                    }
                }
                HStack(spacing: 6) {
                    Circle().fill(PlaceGroup.of(place.category).swatch).frame(width: 6, height: 6)
                    Text(subtitle).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
                if !compact { chips }
                if people, let by = place.savedBy {
                    HStack(spacing: 6) {
                        MiniFace(name: by.name, you: by.you)
                        Text(savedLine(by)).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).lineLimit(1)
                    }
                    .padding(.top, 2)
                    .accessibilityElement(children: .combine)
                } else if !compact && !place.recommendedItems.isEmpty {
                    Text("Try: " + place.recommendedItems.joined(separator: ", "))
                        .font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }

    private func savedLine(_ by: PersonRef) -> String {
        let notes = place.notes?.count ?? 0
        return "Saved by \(by.you ? "you" : by.first)" + (notes > 0 ? " · \(Fmt.plural(notes, "note"))" : "")
    }

    private var subtitle: String {
        [showCategory ? Category(place.category).label : nil, place.neighborhood, place.city.isEmpty ? nil : place.city]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// The facts after the area, as one grey line ("★ 4.4 (939) · Book ahead"), with status words in their colour.
    @ViewBuilder private var chips: some View {
        let items = chipItems
        if !items.isEmpty {
            metaLine(items)
            .font(Theme.text(.footnote))
            .lineLimit(1)
        }
    }

    private func metaLine(_ items: [ChipItem]) -> Text {
        var line = Text("")
        for (i, item) in items.enumerated() {
            if i > 0 { line = line + Text(" · ").foregroundColor(Theme.secondary) }
            line = line + Text((item.symbol == "star.fill" ? "★ " : "") + item.text).foregroundColor(item.color)
        }
        return line
    }

    private struct ChipItem: Identifiable {
        let text: String
        let symbol: String?
        let color: Color
        var id: String { text }
    }

    private var chipItems: [ChipItem] {
        var out: [ChipItem] = []
        if Category(place.category) == .event {
            out.append(ChipItem(text: place.eventDate.map(Fmt.shortDay) ?? "Date TBC", symbol: "calendar", color: Theme.secondary))
        }
        if place.suggested { out.append(ChipItem(text: "Suggested", symbol: "lightbulb", color: Theme.gold)) }
        if place.shownNeed == "required" {
            out.append(ChipItem(text: place.bookingKind == "tickets" ? "Tickets needed" : "Book ahead", symbol: nil, color: Theme.warn))
        }
        if let rating = place.rating {
            let count = place.ratingCount.map { " (\(Fmt.count($0)))" } ?? ""
            out.append(ChipItem(text: String(format: "%.1f", rating) + count, symbol: "star.fill", color: Theme.secondary))
        }
        if place.mentionCount >= 2 { out.append(ChipItem(text: "\(place.mentionCount) posts", symbol: nil, color: Theme.secondary)) }
        if showDay, let day = place.dayNumber { out.append(ChipItem(text: "Day \(day)", symbol: nil, color: Theme.secondary)) }
        if let distance { out.append(ChipItem(text: Fmt.distance(distance), symbol: nil, color: Theme.secondary)) }
        return out
    }
}

/// Someone's initial in a small circle, beside what they saved or wrote.
struct MiniFace: View {
    let name: String
    let you: Bool
    var size: CGFloat = 18

    var body: some View {
        Text(name.prefix(1).uppercased())
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(you ? Theme.accentInk : .white)
            .frame(width: size, height: size)
            .background(you ? Theme.accent : Color(hex: 0x8A6A3B), in: Circle())
            .accessibilityHidden(true)
    }
}

struct Chip: View {
    let text: String
    var symbol: String?
    var color: Color = Theme.secondary

    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)) }
            Text(text).font(Theme.text(.footnote)).lineLimit(1)
        }
        .foregroundStyle(color)
    }
}

/// A filter chip that can be toggled on and off.
struct FilterChip: View {
    let label: String
    var count: Int?
    var symbol: String?
    var tint: Color?  // colours the symbol while the chip is off
    var emoji: String?
    var dot: Color?  // a swatch dot before the label
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let dot {
                    Circle().fill(dot).frame(width: 7, height: 7)
                        .overlay(Circle().strokeBorder(Theme.accentInk, lineWidth: isOn ? 1.5 : 0))
                }
                if let emoji { Text(emoji).font(Theme.text(.subheadline)) }
                if let symbol {
                    Image(systemName: symbol).font(Theme.text(.caption))
                        .foregroundStyle(isOn ? Theme.accentInk : tint ?? Theme.label)
                }
                Text(label).font(Theme.text(.subheadline))
                if let count { Text("\(count)").font(Theme.text(.caption)).opacity(0.6) }
            }
            .padding(.horizontal, 14).frame(minHeight: 36)
            .foregroundStyle(isOn ? Theme.accentInk : Theme.label)
            .background(isOn ? Theme.accent : Theme.background, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.chipBorder, lineWidth: isOn ? 0 : 1))
        }
        .buttonStyle(PressStyle())
        .animation(.easeOut(duration: 0.18), value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// MARK: - Buttons, empty states, toasts

/// The one main action on a screen (a black pill), or with `tinted` a quiet outlined one. `compact` is for
/// buttons inside a card.
struct PrimaryButtonStyle: ButtonStyle {
    var tinted = false
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? Theme.text(.subheadline, weight: .medium) : Theme.text(.body, weight: .medium))
            .kerning(compact ? 0.3 : 0.5)
            .padding(.horizontal, compact ? 16 : 20)
            .frame(maxWidth: .infinity, minHeight: compact ? 42 : 56)
            .foregroundStyle(tinted ? Theme.accent : Theme.accentInk)
            .background(tinted ? Color.clear : Theme.accent, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.accent, lineWidth: tinted ? 1 : 0))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Rows and cards that dip a little while pressed, so every tap answers straight away.
struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// A quiet square button with an icon over its label (Directions, Menu, Call, Website).
struct QuietTileLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 15, weight: .regular))
            Text(title).font(Theme.text(.caption2)).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(Theme.label)
        .frame(maxWidth: .infinity, minHeight: 50)
        .background(Theme.cell, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// A quiet grey line above a heading ("This weekend · 24–25 Oct"), in sentence case like an editorial caption.
struct Eyebrow: View {
    let text: String
    var color: Color = Theme.gold
    var body: some View {
        Text(text).font(Theme.text(.footnote)).kerning(0.3).foregroundStyle(color)
    }
}

/// A section heading in the serif, with an optional action on the right.
struct SectionHeading<Trailing: View>: View {
    let title: String
    var size: CGFloat = 25
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(Theme.serif(size)).foregroundStyle(Theme.label)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 36)
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(_ title: String, size: CGFloat = 25) { self.init(title: title, size: size) { EmptyView() } }
}

/// A text button in the accent colour with a symbol ("+ New trip").
struct AccentTextButton: View {
    let title: String
    var symbol: String? = "plus"
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol).font(.system(size: 13, weight: .light)) }
                Text(title).font(Theme.text(.subheadline)).underline(true, color: Theme.link)
            }
            .foregroundStyle(Theme.link)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
    }
}

struct EmptyState<Actions: View>: View {
    let symbol: String
    var color: Color = Theme.gray
    let title: String
    let text: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 12) {
            SymbolTile(symbol: symbol, color: color, size: 56)
            Text(title).font(Theme.serif(24))
            Text(text).font(Theme.text(.subheadline)).foregroundStyle(Theme.secondary).multilineTextAlignment(.center)
            actions()
        }
        .padding(.horizontal, 28).padding(.vertical, 36)
        .frame(maxWidth: .infinity)
    }
}

extension EmptyState where Actions == EmptyView {
    init(symbol: String, color: Color = Theme.gray, title: String, text: String) {
        self.init(symbol: symbol, color: color, title: title, text: text) { EmptyView() }
    }
}

struct ToastView: View {
    let toast: Store.Toast
    @Environment(Store.self) private var store

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.isError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                .foregroundStyle(toast.isError ? Theme.warn : Theme.ok)
            Text(toast.text).font(Theme.text(.subheadline)).multilineTextAlignment(.leading)
            if let label = toast.actionLabel, let action = toast.action {
                Button(label) {
                    action()
                    withAnimation { store.toast = nil }
                }
                .font(Theme.text(.subheadline)).foregroundStyle(Theme.link)
                .padding(.leading, 4)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 11)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.12), radius: 14, y: 6)
        .padding(.horizontal, 20)
    }
}

struct ToastOverlay: ViewModifier {
    @Environment(Store.self) private var store

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let toast = store.toast {
                ToastView(toast: toast)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .id(toast.id)
                    .task(id: toast.id) {
                        try? await Task.sleep(for: .seconds(toast.action != nil ? 4.5 : toast.isError ? 4 : 2.6))
                        withAnimation { if store.toast?.id == toast.id { store.toast = nil } }
                    }
                    .onTapGesture { withAnimation { store.toast = nil } }
            }
        }
        .animation(.spring(duration: 0.35), value: store.toast)
    }
}

/// A soft grey panel (the design's "Before you go" box).
struct Card<Content: View>: View {
    var radius: CGFloat = 14
    var padding: CGFloat = 0
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.cell, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

/// A round button for the top of a screen (+, profile initial).
struct RoundIconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .light))
                .foregroundStyle(Theme.label)
                .frame(width: 44, height: 44)
                .background(Theme.card, in: Circle())
                .shadow(color: Color(red: 0.1, green: 0.07, blue: 0.04).opacity(0.08), radius: 9, y: 4)
                .frame(width: 48, height: 48)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// Green "Open now · until 10 PM", or the time it opens, from saved hours.
struct OpenStatusText: View {
    let hours: OpeningHours?
    var body: some View {
        if let status = Hours.status(hours) {
            Text(status.label).foregroundStyle(status.isOpen ? Theme.open : Theme.secondary)
        }
    }
}

extension View {
    /// TripIt's warm background behind lists and scroll views.
    func tripBackground() -> some View {
        scrollContentBackground(.hidden).background(Theme.background.ignoresSafeArea())
    }
}

// MARK: - Loading placeholders

/// Grey placeholder rows shown while something loads, in the shape of what's coming, instead of a spinner.
struct SkeletonRows: View {
    var count = 5
    var photo = true
    @State private var dim = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<count, id: \.self) { i in
                HStack(spacing: 12) {
                    if photo { RoundedRectangle(cornerRadius: 12, style: .continuous).frame(width: 56, height: 56) }
                    VStack(alignment: .leading, spacing: 8) {
                        Capsule().frame(width: i % 2 == 0 ? 170 : 130, height: 12)
                        Capsule().frame(width: i % 3 == 0 ? 110 : 150, height: 10)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .foregroundStyle(Theme.fill)
        .opacity(dim ? 0.55 : 1)
        .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
        .onAppear { dim = true }
        .padding(.vertical, 12)
        .accessibilityLabel("Loading")
    }
}

/// Copies of screens' data on the phone, so they open with what was there last time while the fresh copy loads.
enum DiskCache {
    private static func url(_ key: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("cache-\(key).json")
    }

    static func load<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        guard let url = url(key), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ key: String, _ value: T) {
        guard let url = url(key), let data = try? JSONEncoder().encode(value) else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Signing out removes every copy.
    static func clear() {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first,
              let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for file in files where file.lastPathComponent.hasPrefix("cache-") { try? FileManager.default.removeItem(at: file) }
    }
}

/// The phone's tap feedback for saves, errors and small changes.
@MainActor
enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func error() { UINotificationFeedbackGenerator().notificationOccurred(.error) }
    static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
}
