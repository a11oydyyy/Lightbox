import AppKit
import SwiftUI

/// Multi-selection summary shown in the header's center slot, where the folder
/// title sits otherwise: count, Finder tags for the selection, Compare and Clear.
struct HeaderSelectionBar: View {
    @EnvironmentObject private var appState: AppState
    /// `AppState` republishes only when a multi-selection starts or ends;
    /// the count and tag coverage follow the selection itself.
    @ObservedObject var selection: GallerySelectionState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            controls(compact: false)
            controls(compact: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func controls(compact: Bool) -> some View {
        let count = appState.selectedCountText(appState.selectedAssetCount)
        return HStack(spacing: compact ? 5 : 10) {
            Text(compact ? String(appState.selectedAssetCount) : count)
                .accessibilityLabel(count)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(LightboxColorTokens.primaryText)
                .monospacedDigit()
                .lightboxNumericTextTransition(value: Double(appState.selectedAssetCount))
                .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: appState.selectedAssetCount)

            if !compact { divider }

            HStack(spacing: compact ? 1 : MacTagDotMetrics.selectionSpacing) {
                ForEach(MacColorTag.all) { tag in
                    SelectionTagButton(tag: tag, coverage: appState.selectedAssetTagCoverage(for: tag.name)) {
                        withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                            appState.toggleTagForSelection(tag.name)
                        }
                    }
                }
            }
            .frame(height: MacTagDotMetrics.selectionHeight)

            if !compact { divider }

            HStack(spacing: 2) {
                actionButton(appState.localized(.compare), symbol: compact ? "rectangle.split.2x1" : nil) {
                    appState.showComparisonFromSelection()
                }
                .disabled(!appState.canCompareSelection)
                actionButton(appState.localized(.clear), symbol: compact ? "xmark" : nil) { appState.clearSelection() }
            }
        }
        .fixedSize()
    }

    private var divider: some View {
        Capsule()
            .fill(LightboxColorTokens.border)
            .frame(width: 1, height: 16)
    }

    private func actionButton(_ title: String, symbol: String?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol {
                    Image(systemName: symbol).frame(width: 24)
                } else {
                    Text(title).lineLimit(1).padding(.horizontal, 9)
                }
            }
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(LightboxColorTokens.secondaryText)
            .frame(height: 24)
            .contentShape(Capsule())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Capsule()))
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct SelectionTagButton: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var tag: MacColorTag
    var coverage: Double
    var action: () -> Void

    private var isFullyApplied: Bool { coverage >= 0.999 }
    private var isPartiallyApplied: Bool { coverage > 0 && !isFullyApplied }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isFullyApplied || isPartiallyApplied {
                    Circle()
                        .fill(tag.color.opacity(isFullyApplied ? 0.18 : 0.10))
                        .frame(width: MacTagDotMetrics.selectionHitWidth, height: MacTagDotMetrics.selectionHitWidth)
                }

                Circle()
                    .fill(tag.color.opacity(isFullyApplied ? 1 : 0.84))
                    .frame(width: MacTagDotMetrics.selectionDotDiameter, height: MacTagDotMetrics.selectionDotDiameter)
                    .overlay {
                        Circle().stroke(.white.opacity(0.58), lineWidth: 0.7)
                    }

                if isFullyApplied {
                    Circle()
                        .stroke(tag.color.opacity(0.72), lineWidth: 1.4)
                        .frame(width: MacTagDotMetrics.selectionRingDiameter, height: MacTagDotMetrics.selectionRingDiameter)
                } else if isPartiallyApplied {
                    Circle()
                        .stroke(tag.color.opacity(0.55), style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
                        .frame(width: MacTagDotMetrics.selectionRingDiameter, height: MacTagDotMetrics.selectionRingDiameter)
                }
            }
            .frame(width: MacTagDotMetrics.selectionHitWidth, height: MacTagDotMetrics.selectionHeight)
            .contentShape(Circle())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
        .help(appState.localizedColorTagName(tag.name))
        .accessibilityLabel(appState.localizedColorTagName(tag.name))
        .accessibilityValue("\(Int((coverage * 100).rounded()))%")
        .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: coverage)
    }
}
