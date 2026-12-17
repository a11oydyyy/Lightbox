import AppKit
import OSLog
import SwiftUI

private let assetInteractionLogger = Logger(subsystem: "io.github.a11oydyyy.Lightbox", category: "Preview")

struct AssetInteractionLayer: NSViewRepresentable {
    var keyboardFocusRequested = false
    var accessibilitySelected = false
    var onKeyboard: (UInt16, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onPreviewArrow: (UInt16) -> Bool = { _ in false }
    var onActivate: (() -> Void)? = nil
    var onFocusChanged: (Bool) -> Void = { _ in }
    var debugSurface = "asset"
    var debugTargetName = "unknown"
    var assetTags: [String]
    var assetURL: URL?
    var isDeleted: Bool
    var canRevealInFinder: Bool
    var isInteractionEnabled: Bool
    var compareMenuTitle: String
    var menuTitles: AssetContextMenuTitles
    var showsPressFeedback: Bool
    var dragSourceURLs: () -> [URL]
    var windowTopInset: CGFloat = 0
    var triggersClickOnMouseDown = false
    var onPressChanged: (Bool) -> Void
    var onClick: (LightboxClickContext) -> Void
    var onRestore: () -> Void
    var onMoveToTrash: () -> Void
    var onToggleTag: (String) -> Void
    var onOpenWith: (URL?) -> Void
    var onRevealInFinder: () -> Void
    var onCopy: () -> Void
    var onShare: (NSView) -> Void
    var onAddToCompareTray: () -> Void
    var onRename: (() -> Void)? = nil
    var onQuickLook: (() -> Void)? = nil
    var onSpace: (() -> Void)? = nil

    func makeNSView(context: Context) -> AssetInteractionView {
        AssetInteractionView()
    }

    func updateNSView(_ nsView: AssetInteractionView, context: Context) {
        nsView.assetTags = assetTags
        nsView.debugSurface = debugSurface
        nsView.debugTargetName = debugTargetName
        nsView.assetURL = assetURL
        nsView.isDeleted = isDeleted
        nsView.canRevealInFinder = canRevealInFinder
        nsView.isInteractionEnabled = isInteractionEnabled
        nsView.compareMenuTitle = compareMenuTitle
        nsView.menuTitles = menuTitles
        nsView.showsPressFeedback = showsPressFeedback
        nsView.dragSourceURLs = dragSourceURLs
        nsView.windowTopInset = windowTopInset
        nsView.triggersClickOnMouseDown = triggersClickOnMouseDown
        nsView.onPressChanged = onPressChanged
        nsView.onClick = onClick
        nsView.onRestore = onRestore
        nsView.onMoveToTrash = onMoveToTrash
        nsView.onToggleTag = onToggleTag
        nsView.onOpenWith = onOpenWith
        nsView.onRevealInFinder = onRevealInFinder
        nsView.onCopy = onCopy
        nsView.onShare = onShare
        nsView.onAddToCompareTray = onAddToCompareTray
        nsView.onRename = onRename
        nsView.onQuickLook = onQuickLook
        nsView.onSpace = onSpace
        nsView.onKeyboard = onKeyboard
        nsView.onPreviewArrow = onPreviewArrow
        nsView.onActivate = onActivate
        nsView.onFocusChanged = onFocusChanged
        nsView.configureAccessibility(selected: accessibilitySelected)
        let requestsFocus = keyboardFocusRequested && isInteractionEnabled
        nsView.requestedKeyboardFocus = requestsFocus
    }
}

final class AssetInteractionView: NSView, NSDraggingSource {
    private struct AccessibilityConfiguration: Equatable {
        var name: String
        var tags: [String]
        var selected: Bool
        var enabled: Bool
        var hasActivation: Bool
        var copyTitle: String
        var compareTitle: String
    }

    private var accessibilityConfiguration: AccessibilityConfiguration?

    func configureAccessibility(selected: Bool) {
        let configuration = AccessibilityConfiguration(
            name: debugTargetName,
            tags: assetTags,
            selected: selected,
            enabled: isInteractionEnabled,
            hasActivation: onActivate != nil,
            copyTitle: menuTitles.copy,
            compareTitle: compareMenuTitle
        )
        let previous = accessibilityConfiguration
        guard previous != configuration else { return }
        if previous?.enabled != configuration.enabled {
            setAccessibilityElement(configuration.enabled)
            setAccessibilityEnabled(configuration.enabled)
        }
        if previous?.hasActivation != configuration.hasActivation {
            setAccessibilityRole(configuration.hasActivation ? .button : .image)
        }
        if previous?.name != configuration.name || previous?.tags != configuration.tags {
            setAccessibilityLabel(([configuration.name] + configuration.tags).joined(separator: ", "))
        }
        if previous?.selected != configuration.selected {
            setAccessibilitySelected(configuration.selected)
        }
        if previous?.name != configuration.name {
            toolTip = configuration.name
        }
        if previous?.copyTitle != configuration.copyTitle || previous?.compareTitle != configuration.compareTitle {
            setAccessibilityCustomActions([
                NSAccessibilityCustomAction(name: configuration.copyTitle, target: self, selector: #selector(accessibilityCopy)),
                NSAccessibilityCustomAction(name: configuration.compareTitle, target: self, selector: #selector(accessibilityCompare))
            ])
        }
        accessibilityConfiguration = configuration
    }

    static func canRestoreGalleryFocus(over responder: NSResponder?) -> Bool {
        // 切換動畫期間，原清單仍是第一回應者。只允許接手正在離開的清單。
        if let table = responder as? FileListTableView {
            return table.coordinator?.appState.galleryViewMode == .grid
        }
        return !(responder is NSTextView) && !(responder is NSControl)
    }
    private var showsKeyboardFocus = false
    var onFocusChanged: (Bool) -> Void = { _ in }

    private func publishFocusAppearance() {
        // AppKit can move focus while SwiftUI is updating; publish after the
        // responder transition, using its final state rather than a stale event.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onFocusChanged(self.isInteractionEnabled && self.showsKeyboardFocus && self.window?.firstResponder === self)
        }
    }
    var requestedKeyboardFocus = false {
        didSet { if requestedKeyboardFocus && !oldValue { restoreFocusWhenAttached() } }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restoreFocusWhenAttached()
        publishFocusAppearance()
    }

    private func restoreFocusWhenAttached() {
        guard requestedKeyboardFocus, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.requestedKeyboardFocus, self.isInteractionEnabled,
                  Self.canRestoreGalleryFocus(over: self.window?.firstResponder)
            else { return }
            self.window?.makeFirstResponder(self)
        }
    }
    var onKeyboard: (UInt16, NSEvent.ModifierFlags) -> Void = { _, _ in }
    var onPreviewArrow: (UInt16) -> Bool = { _ in false }
    var onActivate: (() -> Void)?
    override var acceptsFirstResponder: Bool { isInteractionEnabled && debugSurface == "gallery-card" }

    override func becomeFirstResponder() -> Bool {
        showsKeyboardFocus = requestedKeyboardFocus || NSApp.currentEvent?.type == .keyDown
        publishFocusAppearance()
        return true
    }

    override func resignFirstResponder() -> Bool {
        publishFocusAppearance()
        return true
    }

    @objc func copy(_ sender: Any?) { guard isInteractionEnabled else { return }; onCopy() }
    override func selectAll(_ sender: Any?) { guard isInteractionEnabled else { return }; onKeyboard(0, .command) }
    @objc func accessibilityCopy() -> Bool { guard isInteractionEnabled else { return false }; onCopy(); return true }
    @objc func accessibilityCompare() -> Bool { guard isInteractionEnabled else { return false }; onAddToCompareTray(); return true }

    override func accessibilityPerformShowMenu() -> Bool {
        guard isInteractionEnabled, let window,
              let event = NSEvent.mouseEvent(with: .rightMouseDown,
                  location: convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil),
                  modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 0)
        else { return false }
        showMenu(with: event)
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        guard isInteractionEnabled, let onActivate else { return false }
        onActivate()
        return true
    }

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // Keep arrows received by the old responder during initial overlay attachment.
        if debugSurface == "gallery-card", window?.firstResponder === self,
           [123, 124].contains(event.keyCode),
           modifiers.intersection([.command, .control, .option, .shift]).isEmpty,
           onPreviewArrow(event.keyCode) { return }
        guard isInteractionEnabled else { return }
        showsKeyboardFocus = true
        publishFocusAppearance()
        // Leave system shortcuts, VoiceOver chords, and text handling to AppKit.
        guard !modifiers.contains(.control), !modifiers.contains(.option) else {
            super.keyDown(with: event); return
        }
        if event.keyCode == 109, modifiers.contains(.shift) {
            _ = accessibilityPerformShowMenu(); return
        }
        if !modifiers.contains(.command), event.keyCode == 49, let onSpace {
            onSpace(); return
        }
        if !modifiers.contains(.command), [36, 49, 76].contains(event.keyCode), let onActivate {
            onActivate(); return
        }
        if [123, 124, 125, 126, 53].contains(event.keyCode), !modifiers.contains(.command) {
            onKeyboard(event.keyCode, modifiers); return
        }
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "a" {
            onKeyboard(0, modifiers); return
        }
        if modifiers.contains(.command), event.charactersIgnoringModifiers?.lowercased() == "c" {
            onCopy(); return
        }
        super.keyDown(with: event)
    }

    var debugSurface = "asset"
    var debugTargetName = "unknown"
    var assetTags: [String] = []
    var assetURL: URL?
    var isDeleted = false
    var canRevealInFinder = false
    // hitTest and accessibility reject disabled interaction. Hiding this transparent
    // view would also discard its existing keyboard focus before the overlay attaches.
    var isInteractionEnabled = true {
        didSet { if isInteractionEnabled != oldValue { publishFocusAppearance() } }
    }
    var compareMenuTitle = "Add to Compare Tray"
    var menuTitles = AssetContextMenuTitles.english
    var showsPressFeedback = true
    var dragSourceURLs: () -> [URL] = { [] }
    var windowTopInset: CGFloat = 0
    var triggersClickOnMouseDown = false
    var onPressChanged: (Bool) -> Void = { _ in }
    var onClick: (LightboxClickContext) -> Void = { _ in }
    var onRestore: () -> Void = {}
    var onMoveToTrash: () -> Void = {}
    var onToggleTag: (String) -> Void = { _ in }
    var onOpenWith: (URL?) -> Void = { _ in }
    var onRevealInFinder: () -> Void = {}
    var onCopy: () -> Void = {}
    var onShare: (NSView) -> Void = { _ in }
    var onAddToCompareTray: () -> Void = {}
    var onRename: (() -> Void)?
    var onQuickLook: (() -> Void)?
    var onSpace: (() -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard isInteractionEnabled else {
            return nil
        }

        guard let event = window?.currentEvent ?? NSApp.currentEvent else {
            return nil
        }

        if event.type == .leftMouseDown ||
            event.type == .rightMouseDown ||
            event.type == .otherMouseDown {
            return self
        }

        return nil
    }

    // AppKit 連點時可能沿用上次的接收者，追蹤放開事件時也不會重新 hit-test。
    private func isBelowTopInset(_ event: NSEvent) -> Bool {
        guard windowTopInset > 0, let content = window?.contentView else { return true }
        return content.bounds.height - event.locationInWindow.y >= windowTopInset
    }

    override func rightMouseDown(with event: NSEvent) {
        guard isBelowTopInset(event) else { return }
        showMenu(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        guard isInteractionEnabled, isBelowTopInset(event) else { return }
        if event.modifierFlags.contains(.control) {
            showMenu(with: event)
            return
        }

        if event.clickCount >= 2, event.modifierFlags.intersection([.command, .shift]).isEmpty,
           let onActivate {
            onActivate()
            return
        }
        if debugSurface == "gallery-card",
           !showsPressFeedback || !event.modifierFlags.intersection([.command, .shift]).isEmpty {
            window?.makeFirstResponder(self)
        }
        trackClickOrDrag(from: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    private func trackClickOrDrag(from event: NSEvent) {
        guard let window else { return }

        let startPoint = convert(event.locationInWindow, from: nil)
        let clickModifiers = event.modifierFlags
        let shouldShowPress = showsPressFeedback &&
            !clickModifiers.contains(.command) &&
            !clickModifiers.contains(.shift)

        if triggersClickOnMouseDown {
            let click = LightboxClickContext(event: event, in: self, trigger: .mouseDown)
            logClick(click)
            onClick(click)
            return
        }

        if shouldShowPress {
            onPressChanged(true)
        }

        while true {
            guard let nextEvent = window.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantFuture,
                inMode: .eventTracking,
                dequeue: true
            ) else {
                return
            }
            guard isInteractionEnabled else { onPressChanged(false); return }

            switch nextEvent.type {
            case .leftMouseDragged:
                let currentPoint = convert(nextEvent.locationInWindow, from: nil)
                let distance = hypot(currentPoint.x - startPoint.x, currentPoint.y - startPoint.y)
                if distance > 4 {
                    if shouldShowPress {
                        onPressChanged(false)
                    }
                    beginExternalDrag(with: nextEvent)
                    return
                }
            case .leftMouseUp:
                guard isBelowTopInset(nextEvent),
                      bounds.contains(convert(nextEvent.locationInWindow, from: nil)) else {
                    onPressChanged(false)
                    return
                }
                let click = LightboxClickContext(event: nextEvent, in: self, trigger: .mouseUp)
                if shouldShowPress {
                    logClick(click)
                    onClick(click)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.075) { [weak self] in
                        self?.onPressChanged(false)
                    }
                } else {
                    logClick(click)
                    onClick(click)
                }
                return
            default:
                break
            }
        }
    }

    private func logClick(_ click: LightboxClickContext) {
        assetInteractionLogger.info("interaction click surface=\(self.debugSurface, privacy: .public) target=\(self.debugTargetName, privacy: .public) \(LightboxClickFormatter.describe(click), privacy: .public)")
    }

    private func beginExternalDrag(with event: NSEvent) {
        guard isInteractionEnabled, let assetURL else { return }
        let resolvedDragURLs = dragSourceURLs()
        let urls = resolvedDragURLs.isEmpty ? [assetURL] : resolvedDragURLs
        let draggingItems = urls.map { url in
            let pasteboardItem = NSPasteboardItem()
            pasteboardItem.setString(url.absoluteString, forType: .fileURL)
            pasteboardItem.setString(url.absoluteString, forType: .URL)
            pasteboardItem.setString("1", forType: LightboxPasteboardTypes.internalAssetDrag)

            let draggingItem = NSDraggingItem(pasteboardWriter: pasteboardItem)
            draggingItem.setDraggingFrame(
                NSRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1),
                contents: NSImage(size: NSSize(width: 1, height: 1))
            )
            return draggingItem
        }
        LightboxDragState.beginAssetDrag(sourceURLs: urls)
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    func draggingSession(
        _ session: NSDraggingSession,
        sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
        context == .outsideApplication ? .copy : [.copy, .move]
    }

    func ignoreModifierKeys(for session: NSDraggingSession) -> Bool {
        true
    }

    func draggingSession(
        _ session: NSDraggingSession,
        endedAt screenPoint: NSPoint,
        operation: NSDragOperation
    ) {
        LightboxDragState.endAssetDrag()
    }

    private func showMenu(with event: NSEvent) {
        guard isInteractionEnabled else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false

        let copyItem = actionItem(title: menuTitles.copy, action: #selector(copyAsset))
        copyItem.isEnabled = assetURL != nil
        menu.addItem(copyItem)

        let shareItem = actionItem(title: menuTitles.share, action: #selector(shareAsset))
        shareItem.isEnabled = assetURL != nil
        menu.addItem(shareItem)

        let openWithItem = NSMenuItem(title: menuTitles.openWith, action: nil, keyEquivalent: "")
        openWithItem.isEnabled = assetURL != nil
        if let assetURL {
            openWithItem.submenu = openWithMenu(for: assetURL)
        }
        menu.addItem(openWithItem)

        // Photoshop by name, as Bridge offers it: it is where Camera Raw
        // edits are finished.
        if !isDeleted, let assetURL, LightboxAsset.isImageName(assetURL.lastPathComponent),
           let photoshopURL = PhotoshopApp.url {
            let photoshopItem = actionItem(title: menuTitles.openInPhotoshop, action: #selector(openWithSelectedApplication(_:)))
            photoshopItem.representedObject = photoshopURL
            let icon = NSWorkspace.shared.icon(forFile: photoshopURL.path)
            icon.size = NSSize(width: 16, height: 16)
            photoshopItem.image = icon
            menu.addItem(photoshopItem)
        }

        if onQuickLook != nil {
            let quickLookItem = actionItem(title: menuTitles.quickLook, action: #selector(quickLookAsset))
            quickLookItem.isEnabled = assetURL != nil
            menu.addItem(quickLookItem)
        }

        if !isDeleted, onRename != nil {
            let renameItem = actionItem(title: menuTitles.rename, action: #selector(renameAsset))
            renameItem.isEnabled = assetURL != nil
            menu.addItem(renameItem)
        }

        menu.addItem(.separator())
        if isDeleted {
            menu.addItem(actionItem(title: menuTitles.restore, action: #selector(restore)))
        } else {
            let compareItem = actionItem(title: compareMenuTitle, action: #selector(addToCompareTray))
            // Only images compare.
            compareItem.isEnabled = assetURL.map { LightboxAsset.isImageName($0.lastPathComponent) } ?? false
            menu.addItem(compareItem)

        }

        let revealItem = actionItem(title: menuTitles.showInFinder, action: #selector(revealInFinder))
        revealItem.isEnabled = canRevealInFinder
        menu.addItem(revealItem)

        if !isDeleted {
            menu.addItem(.separator())

            let tagItem = NSMenuItem()
            let tagView = ColorTagMenuView(
                selectedTags: Set(assetTags),
                onToggleTag: { [weak self] tag in
                    guard let self, self.isInteractionEnabled else { return }
                    self.onToggleTag(tag)
                }
            )
            tagView.frame = NSRect(origin: .zero, size: tagView.intrinsicContentSize)
            tagItem.view = tagView
            menu.addItem(tagItem)
        }

        if !isDeleted {
            menu.addItem(.separator())
            menu.addItem(actionItem(title: menuTitles.moveToTrash, action: #selector(moveToTrash)))
        }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func actionItem(title: String, action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private func openWithMenu(for url: URL) -> NSMenu {
        let submenu = NSMenu()
        submenu.autoenablesItems = false

        let defaultApplicationURL = NSWorkspace.shared.urlForApplication(toOpen: url)
        if let defaultApplicationURL {
            submenu.addItem(applicationMenuItem(defaultApplicationURL, isDefault: true))
            submenu.addItem(.separator())
        }

        let applications = NSWorkspace.shared.urlsForApplications(toOpen: url)
            .filter { applicationURL in
                guard let defaultApplicationURL else { return true }
                return applicationURL.standardizedFileURL.path != defaultApplicationURL.standardizedFileURL.path
            }
            .sorted { lhs, rhs in
                applicationName(for: lhs).localizedStandardCompare(applicationName(for: rhs)) == .orderedAscending
            }

        for applicationURL in applications {
            submenu.addItem(applicationMenuItem(applicationURL, isDefault: false))
        }

        if !applications.isEmpty {
            submenu.addItem(.separator())
        }

        submenu.addItem(actionItem(title: menuTitles.other, action: #selector(openWithOtherApplication)))
        return submenu
    }

    private func applicationMenuItem(_ applicationURL: URL, isDefault: Bool) -> NSMenuItem {
        let title = isDefault
            ? "\(applicationName(for: applicationURL)) (\(menuTitles.defaultApp))"
            : applicationName(for: applicationURL)
        let item = actionItem(title: title, action: #selector(openWithSelectedApplication(_:)))
        item.representedObject = applicationURL
        let icon = NSWorkspace.shared.icon(forFile: applicationURL.path)
        icon.size = NSSize(width: 18, height: 18)
        item.image = icon
        return item
    }

    private func applicationName(for applicationURL: URL) -> String {
        let displayName = FileManager.default.displayName(atPath: applicationURL.path)
        if displayName.hasSuffix(".app") {
            return String(displayName.dropLast(4))
        }
        return displayName
    }

    @objc private func restore() {
        guard isInteractionEnabled else { return }
        onRestore()
    }

    @objc private func moveToTrash() {
        guard isInteractionEnabled else { return }
        onMoveToTrash()
    }

    @objc private func revealInFinder() {
        guard isInteractionEnabled else { return }
        onRevealInFinder()
    }

    @objc private func renameAsset() {
        guard isInteractionEnabled else { return }
        onRename?()
    }

    @objc private func quickLookAsset() {
        guard isInteractionEnabled else { return }
        onQuickLook?()
    }

    @objc private func openWithSelectedApplication(_ item: NSMenuItem) {
        guard isInteractionEnabled else { return }
        onOpenWith(item.representedObject as? URL)
    }

    @objc private func openWithOtherApplication() {
        guard isInteractionEnabled else { return }
        onOpenWith(nil)
    }

    @objc private func copyAsset() {
        guard isInteractionEnabled else { return }
        onCopy()
    }

    @objc private func shareAsset() {
        guard isInteractionEnabled else { return }
        onShare(self)
    }

    @objc private func addToCompareTray() {
        guard isInteractionEnabled else { return }
        onAddToCompareTray()
    }
}
