import SwiftUI

struct BottomScaleControl: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tagFilterNamespace
    var maximumThumbnailWidth: CGFloat

    private var bottomShadowOpacity: Double {
        GlassTokens.floatingCapsuleShadowOpacity(appState.glassOpacity)
    }

    private var thumbnailScaleRange: ClosedRange<CGFloat> {
        GalleryThumbnailSizing.minimumWidth...max(
            GalleryThumbnailSizing.minimumWidth,
            min(GalleryThumbnailSizing.maximumStoredWidth, maximumThumbnailWidth)
        )
    }

    var body: some View {
        GlassGroup(spacing: 8) {
            HStack(spacing: 8) {
                mainControlsRow
                    .frame(height: 34)
                    .padding(.leading, 13)
                    .padding(.trailing, 9)
                    .bottomControlGlass(Capsule())
                    .shadow(color: .black.opacity(bottomShadowOpacity), radius: 8, y: 3)

                if !appState.compareTrayAssets.isEmpty {
                    CompareTrayControl()
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion), value: appState.compareTrayAssets.map(\.id))
    }

    // Inside the capsule, colors are the hierarchical styles, not the fixed
    // tokens: macOS 26 glass turns dark over dark photos even in light mode,
    // and only these follow it, so icons stay legible on either.
    private var divider: some View {
        Capsule()
            .fill(.quaternary)
            .frame(width: 1, height: 16)
            .padding(.horizontal, 1)
    }

    private var showsSubfolderScope: Bool {
        appState.galleryViewMode == .grid && !appState.isViewingTrash
    }

    private var mainControlsRow: some View {
        HStack(spacing: 10) {
            ViewModeToggle()

            // Thumbnail size means nothing to the list.
            if appState.galleryViewMode == .grid {
                divider

                // The slider's ends step whole columns: small adds one, large removes one.
                ColumnStepDot(diameter: 5, help: FilterText(appState.appLanguage).moreColumnsHelp) {
                    appState.stepThumbnailColumns(by: 1)
                }

                ThumbnailScaleField(scale: appState.thumbnailScale, range: thumbnailScaleRange)

                ColumnStepDot(diameter: 12, help: FilterText(appState.appLanguage).fewerColumnsHelp) {
                    appState.stepThumbnailColumns(by: -1)
                }
            }

            // What is shown: subfolders (grid only; the list shows one folder)
            // and tag filters. Sort & Filter lives in the header.
            if showsSubfolderScope || !appState.libraryColorTags.isEmpty {
                divider
            }

            if showsSubfolderScope {
                SubfolderScopeButton()
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }

            if !appState.libraryColorTags.isEmpty {
                BottomTagFilterStrip(selectionNamespace: tagFilterNamespace)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion), value: appState.libraryColorTags.map(\.id))
        .animation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion), value: appState.galleryViewMode)
    }

}

/// Gallery or list: two icons, the selected one in primary on a soft capsule.
private struct ViewModeToggle: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let text = FileListText(appState.appLanguage)
        HStack(spacing: 2) {
            modeButton(.grid, symbol: "square.grid.2x2", title: text.asGrid)
            modeButton(.list, symbol: "rectangle.grid.1x2", title: text.asList)
        }
        .frame(height: 26)
    }

    private func modeButton(_ mode: GalleryViewMode, symbol: String, title: String) -> some View {
        let isSelected = appState.galleryViewMode == mode
        return Button {
            guard appState.galleryViewMode != mode else { return }
            withAnimation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion)) {
                appState.galleryViewMode = mode
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .frame(width: 30, height: 24)
                .bottomSelection(isSelected)
                // The same filled capsule as Include Subfolders while on, so
                // the bar has one way of saying "selected".
                .background {
                    if isSelected { Capsule(style: .continuous).fill(Color.primary.opacity(0.1)) }
                }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Capsule(style: .continuous)))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Include subfolders, on or off: its name, in a filled capsule while on.
private struct SubfolderScopeButton: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isOn = appState.galleryLayoutMode == .recursive
        Button {
            withAnimation(MotionTokens.ifAllowed(MotionTokens.standard, reduceMotion: reduceMotion)) {
                appState.galleryLayoutMode = appState.galleryLayoutMode.next
            }
        } label: {
            // The same width on or off (sized by the bolder weight): the bar
            // must not move.
            ZStack {
                title.fontWeight(.semibold).hidden()
                title.fontWeight(isOn ? .semibold : .medium)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            // Words need more than a weight change to read as on: a filled
            // capsule, and secondary (not the icons' tertiary) when off.
            .foregroundStyle(isOn ? HierarchicalShapeStyle.primary : .secondary)
            .background {
                if isOn { Capsule(style: .continuous).fill(Color.primary.opacity(0.1)) }
            }
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Capsule(style: .continuous)))
        .help(appState.localized(.includeSubfoldersHelp))
        .accessibilityLabel(appState.localized(.includeSubfolders))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var title: Text {
        Text(appState.localized(.includeSubfolders)).font(.system(size: 11.5))
    }
}

/// One end of the size slider as a button: a step of one image per row,
/// growing and darkening under the pointer and dipping when pressed.
private struct ColumnStepDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var diameter: CGFloat
    var help: String
    var action: () -> Bool
    @LightboxViewState private var isHovering = false

    var body: some View {
        Button {
            withAnimation(MotionTokens.ifAllowed(MotionTokens.thumbnailScale, reduceMotion: reduceMotion)) {
                _ = action()
            }
        } label: {
            // A symbol, not a filled Circle: glass draws shapes in primary as a
            // mid grey, while symbols keep the full black (or white).
            Image(systemName: "circle.fill")
                .resizable()
                .foregroundStyle(isHovering ? HierarchicalShapeStyle.primary : .secondary)
                .frame(width: diameter, height: diameter)
                .scaleEffect(isHovering ? 1.3 : 1)
                .frame(width: 18, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(ColumnStepDotStyle())
        .onHover { isHovering = $0 }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isHovering)
        .help(help)
        .accessibilityLabel(help)
    }
}

private struct ColumnStepDotStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.82 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct BottomTagFilterStrip: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var selectionNamespace: Namespace.ID

    var body: some View {
        HStack(spacing: MacTagDotMetrics.selectionSpacing) {
            ForEach(appState.libraryColorTags) { tag in
                BottomTagFilterButton(
                    tag: tag,
                    isSelected: appState.selectedFilter == .tag(tag.name),
                    selectionNamespace: selectionNamespace
                ) {
                    withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                        appState.selectedFilter = appState.selectedFilter == .tag(tag.name) ? .all : .tag(tag.name)
                    }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        appState.clearSelection()
                    }
                }
            }
        }
        .frame(height: MacTagDotMetrics.selectionHeight)
    }
}

private struct BottomTagFilterButton: View {
    @EnvironmentObject private var appState: AppState
    var tag: MacColorTag
    var isSelected: Bool
    var selectionNamespace: Namespace.ID
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(tag.color.opacity(0.16))
                        .matchedGeometryEffect(id: "bottomTagFilterSelection", in: selectionNamespace)
                        .frame(
                            width: MacTagDotMetrics.selectionRingDiameter,
                            height: MacTagDotMetrics.selectionRingDiameter
                        )
                        .overlay {
                            Circle()
                                .stroke(tag.color.opacity(0.34), lineWidth: 0.8)
                        }
                }

                Circle()
                    .fill(tag.color.opacity(isSelected ? 1 : 0.84))
                    .frame(
                        width: MacTagDotMetrics.selectionDotDiameter,
                        height: MacTagDotMetrics.selectionDotDiameter
                    )
                    .overlay {
                        Circle()
                            .stroke(.white.opacity(0.58), lineWidth: 0.7)
                    }
            }
            .frame(width: MacTagDotMetrics.selectionHitWidth, height: MacTagDotMetrics.selectionHeight)
            .contentShape(Circle())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
        .help(appState.localizedColorTagFilterTitle(tag.name))
    }
}

/// The size slider observes the thumbnail scale directly: a drag re-renders
/// this field and the gallery, not the rest of the bottom bar.
private struct ThumbnailScaleField: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var scale: ThumbnailScaleState
    var range: ClosedRange<CGFloat>

    private var widthBinding: Binding<CGFloat> {
        Binding(
            get: { min(range.upperBound, max(range.lowerBound, scale.width)) },
            set: { value in
                let width = GalleryThumbnailSizing.clampedStoredWidth(value.rounded())
                guard appState.thumbnailWidth != width else { return }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    appState.thumbnailWidth = width
                }
            }
        )
    }

    var body: some View {
        ThumbnailScaleSlider(value: widthBinding, range: range) { editing in
            // Releasing re-flows the grid to fill the row; let the cards glide there.
            withAnimation(editing ? nil : MotionTokens.ifAllowed(MotionTokens.thumbnailScale, reduceMotion: reduceMotion)) {
                appState.isScalingThumbnails = editing
            }
        }
            .accessibilityLabel(appState.localized(.imageSize))
            .accessibilityValue("\(Int(scale.width)) pt")
    }
}

private struct ThumbnailScaleSlider: View {
    @Binding var value: CGFloat
    var range: ClosedRange<CGFloat>
    var onEditingChanged: (Bool) -> Void
    @LightboxViewState private var draftValue: CGFloat = 206
    @LightboxViewState private var isEditing = false
    @LightboxViewState private var updates = ThumbnailScaleUpdates()

    private let width: CGFloat = 86

    // Use the native macOS slider so the knob and its grabbed/pressed feel match
    // the system exactly (the earlier custom-drawn knob didn't).
    var body: some View {
        Slider(
            value: Binding(
                get: { Double(isEditing ? draftValue : value) },
                set: { next in
                    draftValue = CGFloat(next)
                    updates.submit(draftValue) { value = $0 }
                }
            ),
            in: Double(range.lowerBound)...Double(range.upperBound),
            onEditingChanged: { editing in
                if editing { draftValue = value }
                else { updates.flush { value = $0 } }
                isEditing = editing
                onEditingChanged(editing)
            }
        )
        .controlSize(.small)
        .labelsHidden()
        .frame(width: width)
        .onDisappear {
            updates.cancel()
            onEditingChanged(false)
        }
    }
}

/// Keep the native slider tracking every input while the gallery receives only
/// the latest size in each 16 ms interval. Release always commits immediately.
@MainActor
final class ThumbnailScaleUpdates {
    private var pending: CGFloat?
    private var task: Task<Void, Never>?

    func submit(_ width: CGFloat, apply: @escaping @MainActor (CGFloat) -> Void) {
        pending = width
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled else { return }
            self?.flush(apply: apply)
        }
    }

    func flush(apply: @MainActor (CGFloat) -> Void) {
        task?.cancel()
        task = nil
        guard let width = pending else { return }
        pending = nil
        apply(width)
    }

    func cancel() {
        task?.cancel()
        task = nil
        pending = nil
    }
}

extension View {
    func bottomControlGlass<S: Shape>(_ shape: S) -> some View {
        modifier(BottomControlGlassModifier(shape: shape))
    }

    /// A selected icon in the bar is filled and drawn in primary (black over
    /// light glass, white over dark); the others are outlines in tertiary. No
    /// capsule behind it: the icon itself says it is on. Its symbol needs a
    /// `.fill` variant, hence the list's `rectangle.grid.1x2`.
    func bottomSelection(_ isSelected: Bool) -> some View {
        symbolVariant(isSelected ? .fill : .none)
            .foregroundStyle(isSelected ? HierarchicalShapeStyle.primary : .tertiary)
    }
}

private struct BottomControlGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.lightboxGlassOpacity) private var glassOpacity
    @Environment(\.colorScheme) private var colorScheme

    var shape: S

    func body(content: Content) -> some View {
        let materialOpacity = GlassTokens.floatingCapsuleMaterialOpacity(glassOpacity)
        let fillOpacity = GlassTokens.floatingCapsuleFillOpacity(glassOpacity, colorScheme: colorScheme)
        let strokeOpacity = GlassTokens.floatingCapsuleStrokeOpacity(glassOpacity)

        if #available(macOS 26.0, *) {
            // System glass tinted with the canvas: it keeps the glass edge and
            // depth, while vivid photos behind the bar only tint it instead of
            // showing through the labels.
            content.glassEffect(.regular.tint(LightboxColorTokens.canvas.opacity(GlassTokens.floatingCapsuleTintOpacity)), in: shape)
        } else {
            content
                .background {
                    shape.fill(LightboxColorTokens.control.opacity(fillOpacity))
                }
                .background(.ultraThinMaterial.opacity(materialOpacity), in: shape)
                .overlay {
                    shape.stroke(LightboxColorTokens.primaryText.opacity(strokeOpacity), lineWidth: 0.7)
                }
        }
    }
}
