import SwiftUI
import UIKit

/// The opening: THE / TRAVEL / EDIT on departure-board tiles, each tile spinning through a few letters and
/// landing, left to right, with a soft tick, then "NOW BOARDING". Just over a second and a half, while the account loads.
struct LaunchBoard: View {
    let onDone: () -> Void
    private static let rows = ["THE", "TRAVEL", "EDIT"]
    private static let letters = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
    // The board's speed, in milliseconds: between one tile starting and the next, each letter, and the finished board.
    private static let stagger = 80, flip = 60, hold = 450
    @State private var shown: [[Character]] = rows.map { Array(repeating: " ", count: $0.count) }
    @State private var boarding = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 8) {
            ForEach(Self.rows.indices, id: \.self) { r in
                HStack(spacing: 4) {
                    ForEach(shown[r].indices, id: \.self) { i in tile(shown[r][i]) }
                }
            }
            Text("NOW BOARDING")
                .font(Theme.text(.caption2, weight: .semibold)).kerning(3)
                .foregroundStyle(Theme.secondary)
                .opacity(boarding ? 1 : 0)
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("The Travel Edit")
        .task { await play() }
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
            onDone()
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
        onDone()
    }
}
