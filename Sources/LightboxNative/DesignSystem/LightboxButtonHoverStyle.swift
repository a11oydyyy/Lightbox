import SwiftUI

/// Shared feedback for ordinary controls: neutral hover/press, without geometry changes.
struct LightboxButtonHoverStyle<S: Shape>: ButtonStyle {
    var shape: S

    func makeBody(configuration: Configuration) -> some View {
        LightboxButtonHoverBody(configuration: configuration, shape: shape)
    }
}

private struct LightboxButtonHoverBody<S: Shape>: View {
    let configuration: ButtonStyle.Configuration
    var shape: S
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @LightboxViewState private var isHovered = false

    var body: some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(shape)
            .background {
                shape.fill(LightboxColorTokens.primaryText.opacity(
                    !isEnabled ? 0 : configuration.isPressed ? LightboxControlMetrics.pressedOpacity
                        : isHovered ? LightboxControlMetrics.hoverOpacity : 0
                ))
                .allowsHitTesting(false)
            }
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isHovered)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: configuration.isPressed)
            .onHover { isHovered = $0 }
    }
}

/// Text-only controls such as section disclosures: the label steps up to
/// primary text on hover or press instead of gaining a fill.
struct LightboxTextHoverStyle: ButtonStyle {
    var rest: Color

    func makeBody(configuration: Configuration) -> some View {
        LightboxTextHoverBody(configuration: configuration, rest: rest)
    }
}

private struct LightboxTextHoverBody: View {
    let configuration: ButtonStyle.Configuration
    var rest: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isHovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(isHovered || configuration.isPressed ? LightboxColorTokens.primaryText : rest)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isHovered)
            .onHover { isHovered = $0 }
    }
}
