import AppKit
import QuartzCore
import SwiftUI

// State changes show where they happen: on the control that caused them or the
// thing that changed, and in the header's activity slot when that trigger is no
// longer on screen. No alerts, no toasts, no beeps.

/// One line in the header's activity slot.
struct InlineNotice: Identifiable {
    enum Kind: Equatable { case info, error }
    struct Action {
        var title: String
        var perform: @MainActor () -> Void
    }

    static let errorLifetime: Duration = .seconds(6)
    static let infoLifetime: Duration = .milliseconds(2500)

    let id = UUID()
    var text: String
    var kind: Kind = .info
    /// The longer reason, as a tooltip.
    var detail: String?
    var action: Action?
    /// Nil stays until dismissed: an offer to act on, or work in progress.
    var lifetime: Duration?
    /// Set: shown only while this folder is on screen.
    var folderPath: String?
    /// Dismissed for good when the folder on screen changes.
    var dropsOnLeave = false

    static func info(_ text: String) -> InlineNotice {
        InlineNotice(text: text, lifetime: infoLifetime)
    }

    static func error(_ text: String, detail: String? = nil) -> InlineNotice {
        InlineNotice(text: text, kind: .error, detail: detail, lifetime: errorLifetime)
    }

    /// A file name cut in the middle, so the line stays short.
    static func shortName(_ name: String, limit: Int = 32) -> String {
        guard name.count > limit else { return name }
        let head = (limit - 1) / 2
        return "\(name.prefix(head))…\(name.suffix(limit - 1 - head))"
    }

    /// Says it to VoiceOver, which the alerts and the beep used to do.
    @MainActor
    static func announce(_ text: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue
        ])
    }
}

/// A sideways nudge, 3 pt, twice across, eased. At rest on every whole `amount`.
struct Nudge: GeometryEffect {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 3 * sin(amount * .pi * 4), y: 0))
    }
}

extension View {
    /// Nudges once each time `token` changes to a value other than zero; never
    /// on first appearance, never with Reduce Motion.
    func nudges(on token: Int) -> some View {
        modifier(NudgeOnChange(token: token))
    }
}

private struct NudgeOnChange: ViewModifier {
    var token: Int
    @LightboxViewState private var amount: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(Nudge(amount: amount))
            .onChange(of: token) { _, new in
                guard new != 0, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.3)) { amount += 1 }
            }
    }
}

extension NSView {
    /// The AppKit form of `Nudge`.
    func lightboxNudge() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        let animation = CAKeyframeAnimation(keyPath: "transform.translation.x")
        animation.values = [0, 3, -3, 3, -3, 0]
        animation.duration = 0.3
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        animation.isAdditive = true
        layer?.add(animation, forKey: "lightboxNudge")
    }
}

/// The outgoing part shrinks, blurs and fades while the incoming part grows out
/// of a blur. Reduce Motion keeps only the fade.
private struct SwapOut: ViewModifier {
    var shown: Bool
    var reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .scaleEffect(shown || reduceMotion ? 1 : 0.7)
            .blur(radius: shown || reduceMotion ? 0 : 3)
    }
}

extension AnyTransition {
    static func workSwap(reduceMotion: Bool) -> AnyTransition {
        .modifier(active: SwapOut(shown: false, reduceMotion: reduceMotion),
                  identity: SwapOut(shown: true, reduceMotion: reduceMotion))
    }
}

enum WorkPhase: Equatable { case idle, working, done }

enum WorkMotion {
    static let appearDelay: Duration = .milliseconds(200)
    static let minimumShown: TimeInterval = 0.45
    static let checkHold: Duration = .milliseconds(650)
    static let swap = Animation.easeInOut(duration: 0.25)
}

/// A label, its working ring and its checkmark in one place. The label keeps
/// its size throughout, so nothing around the control moves.
struct WorkSwap<Label: View>: View {
    var phase: WorkPhase
    @ViewBuilder var label: Label
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            label.modifier(SwapOut(shown: phase == .idle, reduceMotion: reduceMotion))
            if phase == .working {
                WorkRing()
                    .id(reduceMotion)
                    .frame(width: 13, height: 13)
                    .transition(.workSwap(reduceMotion: reduceMotion))
            }
            if phase == .done {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .transition(.workSwap(reduceMotion: reduceMotion))
            }
        }
        .animation(WorkMotion.swap, value: phase)
    }
}

/// A button label that swaps for its work: a ring once the work has run 0.2 s,
/// then a checkmark when it succeeded, then the label again.
struct WorkLabel<Label: View>: View {
    var running: Bool
    var succeeded = true
    @ViewBuilder var label: Label
    @LightboxViewState private var phase = WorkPhase.idle
    @LightboxViewState private var shownAt: Date?

    var body: some View {
        WorkSwap(phase: phase) { label }
            .task(id: running) { await follow() }
    }

    private func follow() async {
        if running {
            guard phase != .working else { return }
            if phase == .idle {
                try? await Task.sleep(for: WorkMotion.appearDelay)
                guard !Task.isCancelled else { return }
            }
            shownAt = Date()
            phase = .working
            return
        }
        guard phase != .idle else { return }
        if phase == .working, let shownAt {
            let left = WorkMotion.minimumShown - Date().timeIntervalSince(shownAt)
            if left > 0 { try? await Task.sleep(for: .seconds(left)) }
            guard !Task.isCancelled else { return }
        }
        if succeeded {
            phase = .done
            try? await Task.sleep(for: WorkMotion.checkHold)
            guard !Task.isCancelled else { return }
        }
        phase = .idle
    }
}

private struct WorkRing: View {
    @LightboxViewState private var turned = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().stroke(lineWidth: 1.5).opacity(0.2)
            Circle().trim(from: 0, to: 0.28)
                .stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(turned ? 360 : 0))
        }
        .padding(0.75)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { turned = true }
        }
    }
}
