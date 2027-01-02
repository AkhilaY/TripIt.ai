import SwiftUI
import UIKit

/// The opening: THE / TRAVEL / EDIT on departure-board tiles, each tile spinning through a few letters and
/// landing, left to right, with a soft tick, then "NOW BOARDING". Just over a second and a half, while the account loads.
/// Then the tiles lift away one after another and the first screen rises in behind them (see `arrives`).
struct LaunchBoard: View {
    let onLift: () -> Void
    let onDone: () -> Void
    private static let rows = ["THE", "TRAVEL", "EDIT"]
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    // The board's speed, in milliseconds: between one tile starting and the next, each letter, and the finished board.
    private static let stagger = 80, flip = 60, hold = 450
    @State private var shown: [[Character]] = rows.map { Array(repeating: " ", count: $0.count) }
    @State private var boarding = false
    @State private var lifting = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Self.rows.indices, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(shown[r].indices, id: \.self) { i in
                        tile(shown[r][i])
                            .offset(y: lifting && !reduceMotion ? -46 : 0)
                            .scaleEffect(lifting && !reduceMotion ? 0.88 : 1)
                            .opacity(lifting ? 0 : 1)
                            .animation(.easeIn(duration: 0.28).delay(reduceMotion ? 0 : Double(Self.order(r, i)) * 0.02), value: lifting)
                    }
                }
            }
            Text("NOW BOARDING")
                .font(Theme.text(.caption2, weight: .semibold)).kerning(3)
                .foregroundStyle(Theme.secondary)
                .opacity(boarding && !lifting ? 1 : 0)
                .animation(.easeOut(duration: 0.2), value: lifting)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.opacity(lifting ? 0 : 1).ignoresSafeArea().animation(.easeOut(duration: 0.4).delay(0.12), value: lifting))
        .allowsHitTesting(!lifting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The Travel Edit")
        .task { await play() }
    }

    /// How many tiles come before this one.
    private static func order(_ row: Int, _ i: Int) -> Int { rows.prefix(row).reduce(0) { $0 + $1.count } + i }

    private func lift() async {
        lifting = true
        onLift()
        try? await Task.sleep(for: .milliseconds(620))
        onDone()
    }

    private func tile(_ c: Character) -> some View {
        Text(String(c))
            .font(Theme.serif(24))
            .foregroundStyle(Color(hex: 0xF4EDE2))
            .frame(width: 30, height: 42)
            .background(Color(hex: 0x1E1A17), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay { Rectangle().fill(.black).frame(height: 1) }  // the flap's hinge
    }

    private func play() async {
        if reduceMotion {
            shown = Self.rows.map(Array.init)
            boarding = true
            try? await Task.sleep(for: .milliseconds(500))
            await lift()
            return
        }
        let tick = UIImpactFeedbackGenerator(style: .soft)
        tick.prepare()
        // Each tile starts a moment after the one before, spins through four letters, then lands.
        await withTaskGroup(of: Void.self) { group in
            var order = 0
            for r in Self.rows.indices {
                for (i, final) in Self.rows[r].enumerated() {
                    let start = order * Self.stagger
                    order += 1
                    group.addTask { @MainActor in
                        try? await Task.sleep(for: .milliseconds(start))
                        for _ in 0..<4 {
                            shown[r][i] = Self.letters.randomElement() ?? "A"
                            try? await Task.sleep(for: .milliseconds(Self.flip))
                        }
                        shown[r][i] = final
                        tick.impactOccurred(intensity: 0.5)
                    }
                }
            }
        }
        withAnimation(.easeOut(duration: 0.25)) { boarding = true }
        try? await Task.sleep(for: .milliseconds(Self.hold))
        await lift()
    }
}

private struct ArrivedKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    /// False while the opening board covers the first screen.
    var arrived: Bool {
        get { self[ArrivedKey.self] }
        set { self[ArrivedKey.self] = newValue }
    }
}

extension View {
    /// Fades and rises into place the first time it's shown, once the opening has lifted; `order` staggers the pieces.
    /// With Reduce Motion it only fades.
    func arrives(_ order: Int) -> some View { modifier(Arrives(order: order)) }
}

private struct Arrives: ViewModifier {
    let order: Int
    @State private var shown = false
    @Environment(\.arrived) private var arrived
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 30)
            .onAppear { if arrived { show() } }
            .onChange(of: arrived) { _, now in if now { show() } }
    }

    private func show() {
        guard !shown else { return }
        withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.7, bounce: 0.1).delay(0.1 + Double(order) * 0.1)) { shown = true }
    }
}
