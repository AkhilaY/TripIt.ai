import SwiftUI
import UIKit

/// Your OK for features that send your posts, screenshots or plans to Anthropic (App Store 5.1.2). Asked once, the
/// first time one of them is used, over whatever is on screen; changeable in Profile.
@MainActor @Observable
final class AIConsent {
    static let shared = AIConsent()
    private(set) var granted: Bool?
    @ObservationIgnored private var waiting: [CheckedContinuation<Bool, Never>] = []
    @ObservationIgnored private weak var sheet: UIViewController?

    struct State: Codable { var granted: Bool }

    func load() async {
        if let s: State = try? await API.shared.get("/v1/me/ai-consent") { granted = s.granted }
    }

    func set(_ value: Bool) async {
        granted = value
        _ = try? await API.shared.put("/v1/me/ai-consent", ["granted": value], as: State.self)
    }

    /// True once you've allowed it; otherwise asks and waits for your answer.
    func ensure() async -> Bool {
        if granted == true { return true }
        return await withCheckedContinuation { c in
            waiting.append(c)
            present()
        }
    }

    private func answer(_ yes: Bool) async {
        if yes { await set(true) }
        sheet?.dismiss(animated: true)
        let all = waiting
        waiting = []
        all.forEach { $0.resume(returning: yes) }
    }

    private func present() {
        guard sheet == nil || sheet?.presentingViewController == nil,
              let root = UIApplication.shared.connectedScenes.compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first?.rootViewController
        else { return }
        var top = root
        while let next = top.presentedViewController, !next.isBeingDismissed { top = next }
        let host = UIHostingController(rootView: AIConsentSheet { yes in Task { await self.answer(yes) } })
        host.isModalInPresentation = true
        if let s = host.sheetPresentationController { s.detents = [.large()]; s.prefersGrabberVisible = false }
        sheet = host
        top.present(host, animated: true)
    }
}

/// What's sent, to whom and why, in plain words, with Allow and Not now.
struct AIConsentSheet: View {
    let onAnswer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Image(systemName: "text.viewfinder").font(.system(size: 30, weight: .light)).foregroundStyle(Theme.gold)
                .padding(.top, 28)
            Text("Reading your posts with AI").font(Theme.serif(30)).foregroundStyle(Theme.label)
            Text("To find the places in a post, a screenshot or a confirmation, The Travel Edit sends it to Anthropic's Claude, an AI service.")
                .font(Theme.text(.body)).foregroundStyle(Theme.label)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 12) {
                point("doc.text.magnifyingglass", "What's sent", "The post's link, caption, transcript and a few frames; screenshots and booking emails you add; your saved places when you ask for a packing list or edits.")
                point("lock", "What isn't", "Your name, email and card details are never sent. Anthropic doesn't use it to train its models.")
                point("switch.2", "Your choice", "Without it, you can still add places by search or by hand. Change it any time in Profile.")
            }
            Spacer(minLength: 0)
            Button { onAnswer(true) } label: { Text("Allow") }.buttonStyle(PrimaryButtonStyle())
            Button { onAnswer(false) } label: { Text("Not now").frame(maxWidth: .infinity) }
                .font(Theme.text(.body)).foregroundStyle(Theme.secondary).padding(.bottom, 8)
            Link("Privacy policy", destination: AppConfig.baseURL.appendingPathComponent("privacy"))
                .font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
        .background(Theme.background.ignoresSafeArea())
    }

    private func point(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 16)).foregroundStyle(Theme.label).frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(Theme.text(.subheadline, weight: .medium)).foregroundStyle(Theme.label)
                Text(text).font(Theme.text(.footnote)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
