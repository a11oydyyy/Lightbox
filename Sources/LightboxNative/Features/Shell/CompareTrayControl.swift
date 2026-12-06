import SwiftUI
import UniformTypeIdentifiers

struct CompareTrayControl: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isDropTargeted = false
    @LightboxViewState private var rejectFlash = false

    private var trayShadowOpacity: Double {
        GlassTokens.floatingCapsuleShadowOpacity(appState.glassOpacity)
    }

    private let dropTypes: [UTType] = [
        .fileURL,
        UTType(exportedAs: LightboxPasteboardTypes.internalAssetDragIdentifier)
    ]

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(Array(appState.compareTrayAssets.enumerated()), id: \.element.id) { index, asset in
                    CompareTrayThumbnail(asset: asset, label: label(for: index))
                        .scaleEffect(appState.compareTrayPulseID == asset.id ? 1.025 : 1)
                        .onDrag {
                            appState.beginCompareTrayDrag(asset.id)
                            return NSItemProvider(object: asset.id as NSString)
                        }
                        .onDrop(
                            of: [.text],
                            delegate: CompareTrayReorderDropDelegate(targetID: asset.id, appState: appState)
                        )
                }
            }

            Text("\(appState.compareTrayAssets.count)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .frame(minWidth: 10)

            Button {
                withAnimation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion)) {
                    appState.startCompareTrayComparison()
                }
            } label: {
                Text(appState.localized(.compare))
                    .font(.system(size: 11, weight: .semibold))
                    .frame(height: 24)
                    .padding(.horizontal, 8)
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Capsule()))
            .disabled(!appState.canStartCompareTrayComparison)

            Button {
                withAnimation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion)) {
                    appState.clearCompareTray()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
            .help(appState.localized(.clearCompareTray))
        }
        .padding(.leading, 8)
        .padding(.trailing, 7)
        .frame(height: 34)
        .bottomControlGlass(Capsule())
        .shadow(color: .black.opacity(trayShadowOpacity), radius: 8, y: 3)
        .overlay {
            Capsule()
                .stroke(compareTrayStrokeColor, lineWidth: 1)
        }
        .onDrop(of: dropTypes, isTargeted: $isDropTargeted) { providers in
            appState.handleCompareTrayDrop(providers: providers)
        }
        .onChange(of: appState.compareTrayRejectGeneration) {
            flashRejectFeedback()
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: isDropTargeted)
        .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: rejectFlash)
        .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: appState.compareTrayPulseID)
        .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: appState.compareTrayRejectGeneration)
    }

    private var compareTrayStrokeColor: Color {
        if rejectFlash {
            return .red.opacity(0.42)
        }
        return isDropTargeted ? LightboxColorTokens.accent.opacity(0.42) : .clear
    }

    private func flashRejectFeedback() {
        guard appState.compareTrayRejectGeneration > 0 else { return }
        rejectFlash = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(280))
            rejectFlash = false
        }
    }

    private func label(for index: Int) -> String {
        "\(index + 1)"
    }
}

struct CompareTrayThumbnail: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var asset: LightboxAsset
    var label: String

    var body: some View {
        ZStack(alignment: .topTrailing) {
            AssetImageView(asset: asset, quality: .thumbnailFast)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(.white.opacity(0.35), lineWidth: 0.7)
                }
                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                .overlay(alignment: .bottomLeading) {
                    Text(label)
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(LightboxColorTokens.primaryText)
                        .frame(width: 14, height: 14)
                        .background(.ultraThinMaterial.opacity(0.80), in: Circle())
                        .padding(2)
                }

            Button {
                withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                    appState.removeFromCompareTray(asset.id)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 6.5, weight: .bold))
                    .foregroundStyle(LightboxColorTokens.secondaryText)
                    .frame(width: 13, height: 13)
                    .background(.ultraThinMaterial.opacity(0.86), in: Circle())
            }
            .buttonStyle(LightboxButtonHoverStyle(
                shape: Circle()
            ))
            .offset(x: 4, y: -4)
            .help(appState.localized(.remove))
        }
        .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .help(asset.originalName)
    }
}

struct CompareTrayReorderDropDelegate: DropDelegate {
    var targetID: LightboxAsset.ID
    var appState: AppState

    func dropEntered(info: DropInfo) {
        appState.moveCompareTrayDraggedItem(onto: targetID)
    }

    func performDrop(info: DropInfo) -> Bool {
        appState.endCompareTrayDrag()
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
