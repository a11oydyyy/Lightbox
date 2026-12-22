import SwiftUI

/// What a Sort & Filter choice under the pointer would leave, shown in the
/// gallery behind the panel before it is clicked: the photos it would hide
/// fade back. Kept apart from `AppState`, so hovering redraws only the
/// cards' dimming, never the gallery's layout.
@MainActor
final class FilterPreviewState: ObservableObject {
    /// The filter a click would set. Nil shows the gallery as it is.
    @Published private(set) var filter: GalleryAttributeFilter?
    private(set) var matcher: (LightboxAsset) -> Bool = { _ in true }
    private var pending: Task<Void, Never>?

    /// A pointer passing over the panel on its way somewhere does not flash
    /// the gallery: the first preview waits a moment; moving between choices
    /// and leaving are immediate.
    func show(_ candidate: GalleryAttributeFilter?) {
        pending?.cancel()
        pending = nil
        guard candidate != filter else { return }
        guard let candidate, filter == nil else { return apply(candidate) }
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            self?.apply(candidate)
        }
    }

    func dims(_ asset: LightboxAsset) -> Bool {
        filter != nil && !matcher(asset)
    }

    private func apply(_ candidate: GalleryAttributeFilter?) {
        matcher = candidate?.matcher() ?? { _ in true }
        filter = candidate
    }
}

/// Fades a gallery card the hovered filter choice would hide.
struct FilterPreviewDimming: ViewModifier {
    let asset: LightboxAsset
    @ObservedObject var preview: FilterPreviewState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let dims = preview.dims(asset)
        content
            .opacity(dims ? 0.14 : 1)
            .saturation(dims ? 0 : 1)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: dims)
    }
}
