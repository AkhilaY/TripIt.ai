import MapKit
import SwiftUI
import UIKit

/// Where the tabs are while one turns into the next. At rest only `from` shows. While turning, the tab further right
/// slides over the other, which shifts back, shrinks and dims.
@MainActor @Observable
final class Pager {
    private(set) var from: AppTab = .home
    private(set) var to: AppTab?
    private(set) var progress: CGFloat = 0
    @ObservationIgnored var order: [AppTab] = []
    @ObservationIgnored var width: CGFloat = 402
    @ObservationIgnored var safeTop: CGFloat = 59
    @ObservationIgnored private var aim: AppTab = .home  // the tab it will be at rest on
    @ObservationIgnored private var turn = 0  // so an animation that was overtaken doesn't finish the next one

    var moving: Bool { to != nil }

    func index(_ tab: AppTab) -> Int { order.firstIndex(of: tab) ?? order.count }

    /// The highlight's place in the bottom bar: 0 for the first tab, 1.5 for halfway from the second to the third.
    var position: CGFloat {
        let a = CGFloat(index(from))
        return to.map { a + (CGFloat(index($0)) - a) * progress } ?? a
    }

    func neighbour(next: Bool) -> AppTab? {
        let i = index(from) + (next ? 1 : -1)
        return order.indices.contains(i) ? order[i] : nil
    }

    /// A tab was tapped, or a link opened one.
    func show(_ tab: AppTab) {
        guard tab != aim else { return }
        if moving { settle(on: aim) }
        aim = tab
        turn += 1
        let mine = turn
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { to = tab }
        // A frame later, so the new tab is first drawn at the edge, and slides in from there.
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            if mine == turn { finish(true) }
        }
    }

    // MARK: Following the finger

    func beginDrag(next: Bool) -> Bool {
        if moving { settle(on: aim) }
        guard let tab = neighbour(next: next) else { return false }
        turn += 1
        to = tab
        return true
    }

    func drag(_ distance: CGFloat) {
        guard moving else { return }
        progress = min(1, max(0, distance / max(1, width)))
    }

    /// Carries on to the new tab, or back to where it was.
    func finish(_ done: Bool) {
        guard let target = to else { return }
        turn += 1
        let mine = turn
        aim = done ? target : from
        withAnimation(.spring(duration: 0.42, bounce: 0), completionCriteria: .removed) {
            progress = done ? 1 : 0
        } completion: {
            if mine == self.turn { self.settle(on: self.aim) }
        }
    }

    private func settle(on tab: AppTab) {
        turn += 1
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) {
            from = tab
            to = nil
            progress = 0
        }
    }
}

/// Puts one tab where the pager says it is.
struct PageSlot: ViewModifier {
    let tab: AppTab
    let pager: Pager

    func body(content: Content) -> some View {
        let role: PageTurn.Role = if let to = pager.to {
            tab == to || tab == pager.from
                ? (pager.index(tab) > pager.index(tab == to ? pager.from : to) ? .over : .under) : .hidden
        } else {
            tab == pager.from ? .rest : .hidden
        }
        content
            .modifier(PageTurn(role: role, forward: pager.to.map { pager.index($0) > pager.index(pager.from) } ?? true,
                               progress: pager.progress, width: pager.width, safeTop: pager.safeTop))
            .zIndex(role == .over ? 1 : 0)
    }
}

/// Animatable, so a tab that has just been shown starts from the edge instead of already being in place.
private struct PageTurn: ViewModifier, Animatable {
    enum Role { case rest, hidden, over, under }

    let role: Role
    let forward: Bool
    var progress: CGFloat
    let width: CGFloat
    let safeTop: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let cover = forward ? progress : 1 - progress  // how much of the page below is covered
        let over = role == .over, under = role == .under
        let slides = !reduceMotion
        let corner = over && slides ? 34 * min(1, (1 - cover) * 4) : 0
        content
            .overlay {
                Color.black.opacity(under && slides ? 0.2 * cover : 0).ignoresSafeArea().allowsHitTesting(false)
            }
            .clipShape(PageShape(corner: corner, top: safeTop))
            .overlay(alignment: .leading) {
                LinearGradient(colors: [.clear, .black.opacity(0.16)], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 20).offset(x: -20).ignoresSafeArea()
                    .opacity(over && slides ? min(1, (1 - cover) * 6) : 0)
                    .allowsHitTesting(false)
            }
            .scaleEffect(under && slides ? 1 - 0.07 * cover : 1)
            .offset(x: !slides ? 0 : over ? (1 - cover) * (width + 16) : under ? -130 * cover : 0)
            .offset(x: role == .hidden ? 3000 : 0)  // out of the way, so a hidden tab's rows never take a swipe
            .opacity(role == .hidden ? 0 : over && !slides ? cover : 1)
    }
}

/// The page with its left corners rounded, reaching up behind the clock.
private struct PageShape: Shape {
    var corner: CGFloat
    let top: CGFloat

    func path(in rect: CGRect) -> Path {
        var page = rect
        let up = corner > 0 ? top : 2000
        page.origin.y -= up
        page.size.height += corner > 0 ? up : up + 2000
        return UnevenRoundedRectangle(topLeadingRadius: corner, bottomLeadingRadius: corner, style: .continuous).path(in: page)
    }
}

/// Swiping sideways between the tabs. It's a UIKit gesture on the window, so it can give way to everything that has its
/// own sideways movement: rows you carry, lists with swipe actions, maps, and the swipe back from an opened page.
struct PagerSwipe: UIViewRepresentable {
    let pager: Pager
    let enabled: () -> Bool  // the open tab is on its first page, and nothing is typed
    let onTurn: (AppTab) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Host {
        let host = Host()
        host.isUserInteractionEnabled = false
        host.coordinator = context.coordinator
        context.coordinator.host = host
        return host
    }

    func updateUIView(_ view: Host, context: Context) {
        context.coordinator.pager = pager
        context.coordinator.enabled = enabled
        context.coordinator.onTurn = onTurn
    }

    static func dismantleUIView(_ view: Host, coordinator: Coordinator) {
        coordinator.pan.view?.removeGestureRecognizer(coordinator.pan)
    }

    final class Host: UIView {
        weak var coordinator: Coordinator?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard let pan = coordinator?.pan else { return }
            pan.view?.removeGestureRecognizer(pan)
            window?.addGestureRecognizer(pan)
            measure()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            measure()
        }

        private func measure() {
            guard let window, bounds.width > 0 else { return }
            coordinator?.pager?.width = bounds.width
            coordinator?.pager?.safeTop = window.safeAreaInsets.top
        }
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        weak var host: UIView?
        var pager: Pager?
        var enabled: () -> Bool = { false }
        var onTurn: (AppTab) -> Void = { _ in }
        private var next = true

        lazy var pan: UIPanGestureRecognizer = {
            let pan = UIPanGestureRecognizer(target: self, action: #selector(moved))
            pan.maximumNumberOfTouches = 1
            pan.delegate = self
            return pan
        }()

        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let host, let window = host.window, let pager, enabled(),
                  window.rootViewController?.presentedViewController == nil else { return false }
            let speed = pan.velocity(in: window)
            guard abs(speed.x) > abs(speed.y) * 1.4 else { return false }
            let point = pan.location(in: window)
            let moved = pan.translation(in: window)
            let start = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
            guard host.convert(host.bounds, to: window).contains(start), !movesSideways(window, at: start, in: window) else { return false }
            next = speed.x < 0
            return pager.neighbour(next: next) != nil
        }

        /// Whether something under the finger has its own sideways swipe.
        private func movesSideways(_ view: UIView, at point: CGPoint, in window: UIWindow) -> Bool {
            guard !view.isHidden, view.alpha > 0.01 else { return false }
            if !view.convert(view.bounds, to: window).contains(point) {
                if view.clipsToBounds { return false }
            } else {
                if view is MKMapView || view is UICollectionView || view is UITableView || view is UISegmentedControl || view is UISlider { return true }
                if let scroll = view as? UIScrollView, scroll.isScrollEnabled, scroll.contentSize.width > scroll.bounds.width + 1 { return true }
            }
            return view.subviews.contains { movesSideways($0, at: point, in: window) }
        }

        @objc private func moved() {
            guard let pager, let host else { return }
            let distance = pan.translation(in: host).x * (next ? -1 : 1)
            switch pan.state {
            case .began:
                if pager.beginDrag(next: next) { pager.drag(distance) }
            case .changed:
                pager.drag(distance)
            case .ended:
                let speed = pan.velocity(in: host).x * (next ? -1 : 1)
                let done = distance + speed * 0.2 > pager.width * 0.5
                if done, let tab = pager.to { onTurn(tab) }
                pager.finish(done)
            case .cancelled, .failed:
                pager.finish(false)
            default: break
            }
        }
    }
}
