import SwiftUI

struct TrashAccessHint: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lightboxGlassOpacity) private var glassOpacity

    var message: String
    var actionTitle: String
    var action: () -> Void

    var body: some View {
        let materialOpacity = GlassTokens.floatingCapsuleMaterialOpacity(glassOpacity)
        let fillOpacity = GlassTokens.floatingCapsuleFillOpacity(glassOpacity, colorScheme: colorScheme)
        let strokeOpacity = GlassTokens.floatingCapsuleStrokeOpacity(glassOpacity)
        let shadowOpacity = GlassTokens.floatingCapsuleShadowOpacity(glassOpacity)

        HStack(spacing: 12) {
            Text(message)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LightboxColorTokens.secondaryText)
                .lineLimit(1)

            Button(action: action) {
                Text(actionTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(LightboxColorTokens.primaryText)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .contentShape(Capsule())
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Capsule()))
        }
        .padding(.leading, 14)
        .padding(.trailing, 7)
        .frame(height: 34)
        .background(.ultraThinMaterial.opacity(materialOpacity), in: Capsule())
        .background {
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor).opacity(fillOpacity))
        }
        .overlay {
            Capsule()
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.7)
        }
        .shadow(color: .black.opacity(shadowOpacity), radius: 8, y: 3)
    }
}

struct GalleryEmptyState: View {
    var symbol: String
    var title: String
    var actionTitle: String? = nil
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .light))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.primary.opacity(0.34))

            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(LightboxColorTokens.mutedText)

            if let actionTitle {
                Button(actionTitle, action: action)
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .allowsHitTesting(actionTitle != nil)
    }
}

/// One heading style for every collapsible gallery section: chevron, title,
/// count and a trailing hairline.
struct GallerySectionHeader: View {
    var title: String
    var count: Int
    var isExpanded: Bool
    var accessibilityValue: String
    var onToggle: () -> Void

    var body: some View {
        Button(action: onToggle) {
            HStack(spacing: 8) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .frame(width: 12)

                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("\(count)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(LightboxColorTokens.mutedText)
                    .monospacedDigit()

                Rectangle()
                    .fill(.secondary.opacity(0.16))
                    .frame(height: 1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(LightboxTextHoverStyle(rest: LightboxColorTokens.secondaryText))
        .accessibilityValue(accessibilityValue)
    }
}

struct SearchGroupHeader: View {
    @EnvironmentObject private var appState: AppState
    var title: String
    var count: Int
    var isExpanded: Bool
    var onToggle: () -> Void

    var body: some View {
        GallerySectionHeader(
            title: title, count: count, isExpanded: isExpanded,
            accessibilityValue: appState.localized(isExpanded ? .expandedState : .collapsedState),
            onToggle: onToggle
        )
    }
}

struct SearchLimitHint: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.lightboxGlassOpacity) private var glassOpacity

    var message: String

    var body: some View {
        let materialOpacity = GlassTokens.floatingCapsuleMaterialOpacity(glassOpacity)
        let fillOpacity = GlassTokens.floatingCapsuleFillOpacity(glassOpacity, colorScheme: colorScheme)
        let strokeOpacity = GlassTokens.floatingCapsuleStrokeOpacity(glassOpacity)
        let shadowOpacity = GlassTokens.floatingCapsuleShadowOpacity(glassOpacity)

        HStack(spacing: 7) {
            Image(systemName: "exclamationmark.circle")
                .font(.system(size: 12, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(LightboxColorTokens.mutedText)

            Text(message)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(LightboxColorTokens.secondaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(.ultraThinMaterial.opacity(materialOpacity), in: Capsule())
        .background {
            Capsule()
                .fill(Color(nsColor: .controlBackgroundColor).opacity(fillOpacity))
        }
        .overlay {
            Capsule()
                .stroke(Color.primary.opacity(strokeOpacity), lineWidth: 0.7)
        }
        .shadow(color: .black.opacity(shadowOpacity), radius: 8, y: 3)
        .frame(maxWidth: .infinity, alignment: .center)
    }
}

struct FolderRowView: View, Equatable {
    @LightboxViewState private var isExpanded = true

    var folders: [LibraryFolderEntry]
    var availableWidth: CGFloat
    var columnGuide: FolderColumnGuide? = nil
    var title: String
    var showInFinderTitle: String
    var openInNewTabTitle: String
    var renameTitle: String
    var expandedTitle: String
    var collapsedTitle: String
    var selectedFolderID: LibraryFolderEntry.ID?
    var nudges: [LibraryFolderEntry.ID: Int] = [:]
    var summaries: FolderSummaryService? = nil
    var imageCountText: (Int) -> String = { "\($0)" }
    var clearSelection: () -> Void
    var showsRelativePath = false
    var open: (LibraryFolderEntry) -> Void
    var openInNewTab: (LibraryFolderEntry) -> Void
    var rename: (LibraryFolderEntry) -> Void
    var reveal: (LibraryFolderEntry) -> Void

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.folders == rhs.folders && lhs.title == rhs.title && lhs.availableWidth == rhs.availableWidth
            && lhs.columnGuide == rhs.columnGuide
            && lhs.showInFinderTitle == rhs.showInFinderTitle
            && lhs.openInNewTabTitle == rhs.openInNewTabTitle && lhs.renameTitle == rhs.renameTitle
            && lhs.expandedTitle == rhs.expandedTitle && lhs.collapsedTitle == rhs.collapsedTitle
            && lhs.selectedFolderID == rhs.selectedFolderID && lhs.showsRelativePath == rhs.showsRelativePath
            && lhs.nudges == rhs.nudges
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GallerySectionHeader(
                title: title, count: folders.count, isExpanded: isExpanded,
                accessibilityValue: isExpanded ? expandedTitle : collapsedTitle
            ) { isExpanded.toggle() }

            if isExpanded {
                NativeFolderGrid(
                    folders: folders, availableWidth: availableWidth, columnGuide: columnGuide,
                    showsRelativePath: showsRelativePath,
                    selectedFolderID: selectedFolderID,
                    showInFinderTitle: showInFinderTitle, openInNewTabTitle: openInNewTabTitle,
                    renameTitle: renameTitle,
                    clearSelection: clearSelection, open: open, openInNewTab: openInNewTab,
                    rename: rename, reveal: reveal,
                    summaries: summaries, imageCountText: imageCountText, nudges: nudges
                )
                .frame(height: FolderGridPlacement(count: folders.count, width: availableWidth,
                                                  showsRelativePath: showsRelativePath, columnGuide: columnGuide).height)
            }
        }
    }
}

struct AssetFrameProbe: View {
    var id: LightboxAsset.ID
    var onUpdate: (CGRect, UUID, Bool) -> Void
    var onDisappear: (UUID) -> Void
    @LightboxViewState private var owner = UUID()

    var body: some View {
        GeometryReader { proxy in
            let frame = proxy.frame(in: .named("GalleryContent"))
            Color.clear
                .onAppear { onUpdate(frame, owner, true) }
                .onChange(of: frame) { _, frame in onUpdate(frame, owner, false) }
                .onDisappear { onDisappear(owner) }
        }
    }
}

struct GalleryContentOriginProbe: View {
    var onUpdate: (GalleryContentOrigin) -> Void

    var body: some View {
        GeometryReader { proxy in
            let origin = GalleryContentOrigin(
                selection: proxy.frame(in: .named("GallerySelectionSpace")).origin,
                preview: proxy.frame(in: .named("PreviewSpace")).origin,
                scrollOffset: max(0, -proxy.frame(in: .named("GalleryScroll")).minY)
            )
            Color.clear
                .onAppear { onUpdate(origin) }
                .onChange(of: origin) { _, origin in onUpdate(origin) }
        }
    }
}

struct FolderRowFrameProbe: View {
    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: FolderRowFramePreferenceKey.self,
                value: proxy.frame(in: .named("GalleryContent"))
            )
        }
    }
}

struct FolderRowFramePreferenceKey: PreferenceKey {
    static let defaultValue: CGRect? = nil

    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() {
            value = next
        }
    }
}

struct SearchGroupHeaderFrameProbe: View {
    var id: String

    var body: some View {
        GeometryReader { proxy in
            Color.clear.preference(
                key: SearchGroupHeaderFramePreferenceKey.self,
                value: [id: proxy.frame(in: .named("GalleryContent"))]
            )
        }
    }
}

struct SearchGroupHeaderFramePreferenceKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct RubberBandSelectionRect: View {
    var rect: CGRect

    var body: some View {
        RoundedRectangle(cornerRadius: RadiusTokens.small, style: .continuous)
            .fill(.gray.opacity(0.10))
            .overlay {
                RoundedRectangle(cornerRadius: RadiusTokens.small, style: .continuous)
                    .stroke(.gray.opacity(0.72), lineWidth: 1)
            }
            .frame(width: max(1, rect.width), height: max(1, rect.height))
            .position(x: rect.midX, y: rect.midY)
    }
}

/// Sizes a header row to its grid's columns and applies the same centering
/// inset, so it starts exactly where the grid's first column does.
struct GalleryColumnFrame: ViewModifier {
    var metrics: (columns: Int, itemWidth: CGFloat, usedWidth: CGFloat, leadingInset: CGFloat)

    func body(content: Content) -> some View {
        content
            .frame(width: metrics.usedWidth)
            .padding(.leading, metrics.leadingInset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
