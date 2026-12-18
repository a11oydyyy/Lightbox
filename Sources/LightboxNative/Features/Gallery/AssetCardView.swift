import AppKit
import SwiftUI

struct AssetContextMenuTitles: Equatable {
    var copy: String
    var restore: String
    var moveToTrash: String
    var openWith: String
    var other: String
    var defaultApp: String
    var share: String
    var showInFinder: String
    var rename = "Rename…"
    var quickLook = "Quick Look"
    var openInPhotoshop = "Open in Photoshop"

    static let english = AssetContextMenuTitles(
        copy: "Copy",
        restore: "Restore",
        moveToTrash: "Move to Trash",
        openWith: "Open With",
        other: "Other...",
        defaultApp: "Default",
        share: "Share...",
        showInFinder: "Show in Finder"
    )

    init(
        copy: String,
        restore: String,
        moveToTrash: String,
        openWith: String,
        other: String,
        defaultApp: String,
        share: String,
        showInFinder: String
    ) {
        self.copy = copy
        self.restore = restore
        self.moveToTrash = moveToTrash
        self.openWith = openWith
        self.other = other
        self.defaultApp = defaultApp
        self.share = share
        self.showInFinder = showInFinder
    }

    @MainActor
    init(appState: AppState) {
        self.init(
            copy: appState.localized(.copy),
            restore: appState.localized(.restore),
            moveToTrash: appState.localized(.moveToTrash),
            openWith: appState.localized(.openWith),
            other: appState.localized(.other),
            defaultApp: appState.localized(.defaultApp),
            share: appState.localized(.share),
            showInFinder: appState.localized(.showInFinder)
        )
        rename = appState.renameText.menuItem
        quickLook = appState.localized(.quickLook)
        openInPhotoshop = appState.photoshopText.openInPhotoshop
    }
}

struct AssetCardView: View, Equatable {
    var asset: LightboxAsset
    var keyboardFocusRequested = false
    var onKeyboard: (UInt16, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onPreviewArrow: (UInt16) -> Bool = { _ in false }
    var onActivate: (() -> Void)? = nil
    var isSelected: Bool
    var isExplicitlySelected: Bool
    var showsSelectionControl: Bool
    var imagePriority: ImageDecodePriority = .normal
    var imageQuality: ImageCacheQuality = .thumbnail
    var loadsImage = true
    var imageLoadingState: GalleryImageLoadingState?
    var compareTrayLabel: String?
    var isPreviewSourceHidden = false
    var isInteractionEnabled = true
    var compareMenuTitle: String
    var menuTitles: AssetContextMenuTitles
    var usesReducedHover = false
    var isComparePulse = false
    /// A new value nudges the card: something done to its file failed.
    var nudge = 0
    var showsPressFeedback = true
    var dragSourceURLs: () -> [URL] = { [] }
    var onClick: (LightboxClickContext) -> Void
    var onRestore: () -> Void
    var onMoveToTrash: () -> Void
    var onApplyTag: (String) -> Void
    var onOpenWith: (URL?) -> Void
    var onRevealInFinder: () -> Void
    var onCopy: () -> Void
    var onShare: (NSView) -> Void
    var onAddToCompareTray: () -> Void
    /// Nil leaves Rename out of the menu.
    var onRename: (() -> Void)?
    /// Space, when it does something other than `onActivate`; nil leaves
    /// Quick Look out of the menu.
    var onQuickLook: (() -> Void)?
    var onSpace: (() -> Void)?

    nonisolated static func == (lhs: AssetCardView, rhs: AssetCardView) -> Bool {
        lhs.keyboardFocusRequested == rhs.keyboardFocusRequested &&
        lhs.asset.id == rhs.asset.id &&
        lhs.asset.sourceURL == rhs.asset.sourceURL &&
        lhs.asset.originalName == rhs.asset.originalName &&
        lhs.asset.width == rhs.asset.width &&
        lhs.asset.height == rhs.asset.height &&
        lhs.asset.contentModifiedAt == rhs.asset.contentModifiedAt &&
        lhs.asset.fileSize == rhs.asset.fileSize &&
        lhs.asset.deletedAt == rhs.asset.deletedAt &&
        lhs.asset.tags == rhs.asset.tags &&
        lhs.asset.hasCameraRawSettings == rhs.asset.hasCameraRawSettings &&
        lhs.isSelected == rhs.isSelected &&
        lhs.isExplicitlySelected == rhs.isExplicitlySelected &&
            lhs.showsSelectionControl == rhs.showsSelectionControl &&
            lhs.imagePriority == rhs.imagePriority &&
            lhs.imageQuality == rhs.imageQuality &&
            lhs.loadsImage == rhs.loadsImage &&
            lhs.imageLoadingState === rhs.imageLoadingState &&
            lhs.compareTrayLabel == rhs.compareTrayLabel &&
            lhs.isPreviewSourceHidden == rhs.isPreviewSourceHidden &&
            lhs.isInteractionEnabled == rhs.isInteractionEnabled &&
            lhs.compareMenuTitle == rhs.compareMenuTitle &&
            lhs.menuTitles == rhs.menuTitles &&
            lhs.usesReducedHover == rhs.usesReducedHover &&
            lhs.isComparePulse == rhs.isComparePulse &&
            lhs.nudge == rhs.nudge &&
            lhs.showsPressFeedback == rhs.showsPressFeedback
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isPressed = false
    @LightboxViewState private var showsKeyboardFocus = false

    var body: some View {
        Group {
            if !asset.isImage {
                FileTileView(asset: asset)
            } else if let imageLoadingState {
                GalleryAssetImageView(asset: asset, loadingState: imageLoadingState)
            } else {
                AssetImageView(asset: asset, quality: imageQuality, loadsImage: loadsImage)
                    .imageDecodePriority(imagePriority)
            }
        }
            .accessibilityHidden(true)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: RadiusTokens.card, style: .continuous))
            .overlay {
                // strokeBorder draws inside the rounded clip (centered .stroke
                // bled half-outside, showing a corner box under scale effects,
                // most visibly in dark mode). primary adapts to color scheme.
                RoundedRectangle(cornerRadius: RadiusTokens.card, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.6)
            }
            .overlay {
                if isComparePulse {
                    ComparePulseGlow(cornerRadius: RadiusTokens.card)
                        .transition(.opacity)
                }
            }
            .overlay {
                if isPressed {
                    PressFeedback(cornerRadius: RadiusTokens.card)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .topTrailing) {
                if let compareTrayLabel {
                    CompareTrayMembershipBadge(label: compareTrayLabel)
                        .padding(8)
                        .transition(.scale(scale: 0.72).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if asset.hasCameraRawSettings == true {
                    CameraRawSettingsBadge()
                        .padding(.leading, 8)
                        .padding(.bottom, 8)
                        .transition(.opacity)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                AssetColorTagStrip(tags: asset.tags)
                    .padding(.trailing, 8)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.88, anchor: .bottomTrailing)))
            }
            .opacity(isPreviewSourceHidden ? 0 : 1)
            // Flatten the clipped card + overlays before transforms so the
            // rounded corners can't overhang under scaleEffect.
            .compositingGroup()
            .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.card, style: .continuous))
            // Return the outline only after preview teardown restores gallery focus.
            .modifier(CardHoverChrome(
                isEnabled: isInteractionEnabled && !isPreviewSourceHidden,
                isFocused: showsKeyboardFocus,
                isHighlighted: isSelected,
                isExplicitlySelected: isExplicitlySelected,
                isSelecting: showsSelectionControl,
                reduceMotion: reduceMotion
            ))
            .overlay {
                AssetInteractionLayer(
                    keyboardFocusRequested: keyboardFocusRequested,
                    accessibilitySelected: isExplicitlySelected,
                    onKeyboard: onKeyboard,
                    onPreviewArrow: onPreviewArrow,
                    onActivate: onActivate,
                    onFocusChanged: { showsKeyboardFocus = $0 },
                    debugSurface: "gallery-card",
                    debugTargetName: asset.originalName,
                    assetTags: asset.tags,
                    assetURL: asset.sourceURL,
                    isDeleted: asset.isDeleted,
                    canRevealInFinder: asset.sourceURL != nil,
                    isInteractionEnabled: isInteractionEnabled,
                    compareMenuTitle: compareMenuTitle,
                    menuTitles: menuTitles,
                    showsPressFeedback: showsPressFeedback,
                    dragSourceURLs: dragSourceURLs,
                    windowTopInset: LightboxControlMetrics.headerHeight,
                    onPressChanged: { isPressed in
                        self.isPressed = isPressed
                    },
                    onClick: onClick,
                    onRestore: onRestore,
                    onMoveToTrash: onMoveToTrash,
                    onToggleTag: onApplyTag,
                    onOpenWith: onOpenWith,
                    onRevealInFinder: onRevealInFinder,
                    onCopy: onCopy,
                    onShare: onShare,
                    onAddToCompareTray: onAddToCompareTray,
                    onRename: onRename,
                    onQuickLook: onQuickLook,
                    onSpace: onSpace
                )
            }
            .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: isComparePulse)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isPressed)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isSelected)
            .nudges(on: nudge)
    }
}
