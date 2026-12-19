import AppKit
import SwiftUI

struct CompareTrayMembershipBadge: View {
    var label: String
    var compact = false

    var body: some View {
        Text(label)
            .font(.system(size: compact ? 8 : 10, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.primary.opacity(0.82))
            .frame(width: compact ? 14 : 22, height: compact ? 14 : 22)
            .background(.ultraThinMaterial.opacity(0.72), in: Circle())
            .overlay {
                Circle()
                    .stroke(.white.opacity(0.34), lineWidth: 0.7)
            }
            .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
            .allowsHitTesting(false)
    }
}

/// Camera Raw has develop settings for the image (Bridge marks the same).
/// The thumbnail itself still shows the unedited original.
struct CameraRawSettingsBadge: View {
    var body: some View {
        // A small dark disc, no ring: legible on light and dark photos
        // without drawing a second outline on every edited card.
        Image(systemName: "slider.horizontal.3")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.white.opacity(0.95))
            .frame(width: 16, height: 16)
            .background(.black.opacity(0.38), in: Circle())
            .shadow(color: .black.opacity(0.16), radius: 1.5, y: 0.5)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct AssetColorTagStrip: View {
    var tags: [String]

    private var visibleTags: [MacColorTag] {
        let sortedNames = MacColorTag.sort(tags.filter(MacColorTag.isColorTag))
        let sortedTags = sortedNames.compactMap { name in
            MacColorTag.all.first { $0.name == name }
        }
        return Array(sortedTags.reversed())
    }

    var body: some View {
        if !visibleTags.isEmpty {
            HStack(spacing: MacTagDotMetrics.assetOverlaySpacing) {
                ForEach(visibleTags) { tag in
                    Circle()
                        .fill(tag.color)
                        .frame(
                            width: MacTagDotMetrics.assetOverlayDotDiameter,
                            height: MacTagDotMetrics.assetOverlayDotDiameter
                        )
                        .overlay {
                            Circle()
                                .stroke(.white.opacity(0.78), lineWidth: MacTagDotMetrics.assetOverlayStrokeWidth)
                        }
                        .shadow(color: .black.opacity(0.30), radius: 2, y: 1)
                }
            }
            .allowsHitTesting(false)
        }
    }
}

final class ColorTagMenuView: NSView {
    private let selectedTags: Set<String>
    private let onToggleTag: (String) -> Void
    private var trackingArea: NSTrackingArea?
    private var hoveredTagName: String? {
        didSet {
            guard hoveredTagName != oldValue else { return }
            needsDisplay = true
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: MacTagDotMetrics.menuIntrinsicWidth, height: MacTagDotMetrics.menuHeight)
    }

    init(selectedTags: Set<String>, onToggleTag: @escaping (String) -> Void) {
        self.selectedTags = selectedTags
        self.onToggleTag = onToggleTag
        super.init(frame: NSRect(
            origin: .zero,
            size: NSSize(width: MacTagDotMetrics.menuIntrinsicWidth, height: MacTagDotMetrics.menuHeight)
        ))
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }

        let nextTrackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(nextTrackingArea)
        trackingArea = nextTrackingArea
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        for tag in MacColorTag.all {
            let rect = dotRect(for: tag)
            let isSelected = selectedTags.contains(tag.name)
            let isHovered = hoveredTagName == tag.name

            if isSelected {
                let ringRect = rect.insetBy(dx: -3, dy: -3)
                NSColor.labelColor.withAlphaComponent(0.30).setStroke()
                let ringPath = NSBezierPath(ovalIn: ringRect)
                ringPath.lineWidth = 1.4
                ringPath.stroke()
            }

            if isHovered {
                let hoverRect = rect.insetBy(dx: -4, dy: -4)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowBlurRadius = 5
                shadow.shadowOffset = .zero
                shadow.shadowColor = NSColor.white.withAlphaComponent(0.48)
                shadow.set()

                NSColor.white.withAlphaComponent(0.82).setStroke()
                let hoverPath = NSBezierPath(ovalIn: hoverRect)
                hoverPath.lineWidth = 1.7
                hoverPath.stroke()
                NSGraphicsContext.restoreGraphicsState()

                NSColor.labelColor.withAlphaComponent(0.24).setStroke()
                let edgePath = NSBezierPath(ovalIn: hoverRect.insetBy(dx: 0.5, dy: 0.5))
                edgePath.lineWidth = 0.8
                edgePath.stroke()
            }

            tag.nsColor.setFill()
            NSBezierPath(ovalIn: rect).fill()

            NSColor.white.withAlphaComponent(0.45).setStroke()
            let edgePath = NSBezierPath(ovalIn: rect)
            edgePath.lineWidth = MacTagDotMetrics.menuStrokeWidth
            edgePath.stroke()
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        hoveredTagName = MacColorTag.all.first(where: { hitRect(for: $0).contains(point) })?.name
    }

    override func mouseExited(with event: NSEvent) {
        hoveredTagName = nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let tag = MacColorTag.all.first(where: { hitRect(for: $0).contains(point) }) else {
            return
        }

        onToggleTag(tag.name)
        enclosingMenuItem?.menu?.cancelTracking()
    }

    private func dotRect(for tag: MacColorTag) -> NSRect {
        let index = MacColorTag.all.firstIndex(of: tag) ?? 0
        let x = MacTagDotMetrics.menuHorizontalInset
            + CGFloat(index) * MacTagDotMetrics.menuHitDiameter
            + (MacTagDotMetrics.menuHitDiameter - MacTagDotMetrics.menuDotDiameter) / 2
        let y = (bounds.height - MacTagDotMetrics.menuDotDiameter) / 2
        return NSRect(
            x: x,
            y: y,
            width: MacTagDotMetrics.menuDotDiameter,
            height: MacTagDotMetrics.menuDotDiameter
        )
    }

    private func hitRect(for tag: MacColorTag) -> NSRect {
        let index = MacColorTag.all.firstIndex(of: tag) ?? 0
        let x = MacTagDotMetrics.menuHorizontalInset + CGFloat(index) * MacTagDotMetrics.menuHitDiameter
        return NSRect(x: x, y: 0, width: MacTagDotMetrics.menuHitDiameter, height: bounds.height)
    }
}

/// The card's hover-driven chrome under one pointer tracker: the outline
/// (hover, keyboard focus, selection) and the selection checkbox. Selected
/// cards always show their checkbox; while a selection is active, others show
/// an empty one only under the pointer or keyboard focus, so the grid stays
/// quiet. The checkbox is built only while shown: most cards never show one,
/// and every mounted card pays for what it builds. Hover lives here so it
/// re-renders only this chrome, not the card.
struct CardHoverChrome: ViewModifier {
    var isEnabled: Bool
    var isFocused: Bool
    /// Selected or otherwise highlighted (the accent outline).
    var isHighlighted: Bool
    var isExplicitlySelected: Bool
    var isSelecting: Bool
    var reduceMotion: Bool
    @Environment(\.colorScheme) private var colorScheme
    @LightboxViewState private var isHovering = false

    private var showsOutline: Bool {
        isEnabled && (isFocused || isHighlighted || isHovering)
    }

    private var showsCheckbox: Bool {
        isExplicitlySelected || (isSelecting && (isHovering || isFocused))
    }

    private var outlineAnimation: Animation {
        isFocused ? MotionTokens.chromeReveal : MotionTokens.feedback
    }

    /// Focus without selection sits further out, so a gap separates it from the
    /// graphite selection ring that hugs the card at the same tone.
    private var outlineOffset: CGFloat {
        isFocused && !isHighlighted ? 4 : 2
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topLeading) {
                ZStack {
                    if showsCheckbox {
                        SelectionCheckbox(isSelected: isExplicitlySelected)
                            .accessibilityHidden(true)
                            .padding(8)
                            .transition(.opacity)
                    }
                }
                .allowsHitTesting(false)
                .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: showsCheckbox)
                .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isExplicitlySelected)
            }
            .overlay {
                RoundedRectangle(cornerRadius: RadiusTokens.card + outlineOffset, style: .continuous)
                    .stroke(isHighlighted ? LightboxColorTokens.accent : LightboxColorTokens.secondaryText.opacity(isFocused ? 1 : (colorScheme == .light ? 0.42 : 0.35)), lineWidth: isFocused ? 2 : (isHighlighted ? LightboxControlMetrics.focusLineWidth : 1))
                    .padding(-outlineOffset)
                    .opacity(showsOutline ? 1 : 0)
                    // Keep one resident outline through selection and focus handoff.
                    // Scope feedback to the outline so the returning image stays solid.
                    .animation(MotionTokens.ifAllowed(outlineAnimation, reduceMotion: reduceMotion), value: showsOutline)
                    .animation(MotionTokens.ifAllowed(outlineAnimation, reduceMotion: reduceMotion), value: isFocused)
                    .animation(MotionTokens.ifAllowed(outlineAnimation, reduceMotion: reduceMotion), value: isHighlighted)
                    .allowsHitTesting(false)
            }
            .onHover { isHovering = $0 }
            .onChange(of: isEnabled) { _, enabled in if !enabled { isHovering = false } }
    }
}

struct SelectionCheckbox: View {
    var isSelected: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: RadiusTokens.small, style: .continuous)
                .fill(.gray.opacity(isSelected ? 0.42 : 0.24))
                .overlay {
                    RoundedRectangle(cornerRadius: RadiusTokens.small, style: .continuous)
                        .stroke(.white.opacity(0.56), lineWidth: 0.8)
                }

            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.28), radius: 1, y: 0.5)
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .frame(width: 18, height: 18)
        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
    }
}

struct ComparePulseGlow: View {
    var cornerRadius: CGFloat
    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius + 2, style: .continuous)
            .stroke(LightboxColorTokens.accent, lineWidth: LightboxControlMetrics.focusLineWidth)
            .padding(-2)
            .allowsHitTesting(false)
    }
}

struct PressFeedback: View {
    var cornerRadius: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(.black.opacity(0.055))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.22), lineWidth: 0.8)
            }
            .blendMode(.multiply)
            .allowsHitTesting(false)
    }
}
