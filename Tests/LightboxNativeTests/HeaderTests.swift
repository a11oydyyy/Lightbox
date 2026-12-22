import Testing
import Combine
import AppKit
import SwiftUI
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@MainActor
private final class HeaderMouseUpReceiver: NSView {
    var clickCounts: [Int] = []

    override func mouseUp(with event: NSEvent) {
        clickCounts.append(event.clickCount)
    }
}

@MainActor
@Test func nativeHeaderDoesNotForwardRecognizedDoubleClickToTitlebar() throws {
    let parent = HeaderMouseUpReceiver()
    let navigation = NativeNavigationBar(appState: makeTestAppState())
    let dragArea = TitlebarInteractionView()
    for view in [navigation, dragArea] {
        parent.addSubview(view)
        for count in [1, 2, 4] {
            let event = try #require(NSEvent.mouseEvent(with: .leftMouseUp, location: .zero,
                modifierFlags: [], timestamp: Double(count), windowNumber: 0,
                context: nil, eventNumber: count, clickCount: count, pressure: 0))
            view.mouseUp(with: event)
        }
        #expect(parent.clickCounts == [1])
        parent.clickCounts.removeAll()
        view.removeFromSuperview()
    }
}

@MainActor
@Test func nativeBreadcrumbHoverPreservesGeometryAndSkipsCurrentFolderAndSeparators() throws {
    let path = BreadcrumbPathControl(frame: NSRect(x: 0, y: 0, width: 700, height: 19))
    path.font = .systemFont(ofSize: 11)
    path.backgroundColor = .clear
    let source = NSPathControl()
    source.url = URL(fileURLWithPath: "/Users/Shared")
    let items = source.pathItems
    for item in items {
        item.image = nil
        item.attributedTitle = NSAttributedString(string: item.title, attributes: [
            .font: path.font!, .foregroundColor: BreadcrumbPathControl.restingColor
        ])
    }
    path.setPathItems(items)
    let cell = try #require(path.cell as? NSPathCell)
    func frames() -> [NSRect] {
        cell.pathComponentCells.map { cell.rect(of: $0, withFrame: path.bounds, in: path) }
    }
    let before = frames()
    func move(to point: NSPoint) throws {
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: point,
            modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
            eventNumber: 0, clickCount: 0, pressure: 0))
        path.mouseMoved(with: event)
    }
    let ancestor = cell.pathComponentCells[1].titleRect(forBounds: before[1])
    try move(to: NSPoint(x: ancestor.midX, y: ancestor.midY))
    #expect(items[1].attributedTitle.attribute(.underlineStyle, at: 0, effectiveRange: nil) == nil)
    #expect(items[1].attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == .labelColor)
    #expect(frames() == before)
    #expect(items[1].attributedTitle.attribute(.font, at: 0, effectiveRange: nil) as? NSFont == path.font)

    try move(to: NSPoint(x: before[1].maxX - 1, y: before[1].midY))
    #expect(items.allSatisfy { $0.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == BreadcrumbPathControl.restingColor })
    try move(to: NSPoint(x: before.last!.midX, y: before.last!.midY))
    #expect(items.allSatisfy { $0.attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == BreadcrumbPathControl.restingColor })
    try move(to: NSPoint(x: ancestor.midX, y: ancestor.midY))
    path.setPathItems([])
    #expect(items[1].attributedTitle.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == BreadcrumbPathControl.restingColor)
}

/// Header controls live inside grouping views (the location slot fades as one).
@MainActor
private func headerDescendants(_ view: NSView) -> [NSView] {
    view.subviews + view.subviews.flatMap(headerDescendants)
}

@MainActor
@Test func nativeHeaderKeepsCurrentFolderInPathWhileShowingScanProgress() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxHeader-\(UUID())/Child")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }
    let state = makeTestAppState()
    state.currentFolderURL = folder
    state.libraryLoadingStatus = nil
    let header = NativeNavigationBar(appState: state)
    let path = try #require(headerDescendants(header).compactMap { $0 as? NSPathControl }.first)
    let title = try #require(headerDescendants(header).compactMap { $0 as? NSButton }.first { $0.title == "Child" })
    #expect(path.pathItems.map { $0.url?.path } == state.breadcrumbs.map { Optional($0.url.path) })
    #expect(path.pathItems.last?.title == "Child")

    state.searchText = "scan"
    #expect(state.searchStatus?.isSearching == true)
    header.refresh()
    header.layoutSubtreeIfNeeded()
    #expect(title.alphaValue == 0)
    #expect(title.isHidden)
    #expect(!title.isEnabled)
    #expect(path.pathItems.last?.url?.path == folder.standardizedFileURL.path)
    let progress = try #require(headerDescendants(header).compactMap { $0 as? NSTextField }
        .first { $0.stringValue == state.navigationActivityText })
    #expect(progress.superview?.alphaValue == 1)

    state.searchText = ""
    state.libraryLoadingStatus = .init(phase: .preparingPreviews, processed: 4, total: 8)
    header.refresh()
    #expect(progress.stringValue == state.navigationActivityText)
    state.libraryLoadingStatus = nil
    header.refresh()
    header.layoutSubtreeIfNeeded()
    #expect(title.alphaValue == 1)
    #expect(title.isEnabled)
    #expect(progress.superview?.alphaValue == 0)
    #expect(progress.superview?.isHidden == true)
    #expect(path.pathItems.last?.title == "Child")
}

@MainActor
@Test func nativeHeaderCounterKeepsLatestValueAndCancelsOldPhase() async throws {
    let label = NativeProgressLabel()
    label.frame = NSRect(x: 0, y: 0, width: 600, height: 23)
    let window = NSWindow(contentRect: label.frame, styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = label
    defer { window.close() }
    label.setText("Scanning… 0 images · 0 items", animated: false)
    for count in 1...50 {
        label.setText("Scanning… \(count) images · \(count) items", animated: true)
    }
    #expect(label.stringValue == "Scanning… 50 images · 50 items")
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(label.displayedText == "Scanning… 1 images · 1 items")
    }
    #expect(await waitForLightboxState {
        label.displayedText == "Scanning… 50 images · 50 items"
    })
    label.setText("Scanning… 51 images · 51 items", animated: true)
    let newPhase = "Loading image details… 0 / 51"
    label.setText(newPhase, animated: true)
    #expect(label.displayedText == newPhase)
    try await Task.sleep(for: .milliseconds(300))
    #expect(label.displayedText == newPhase)
    label.setText("Loading image details… 1 / 51", animated: true)
    label.setText("Loading image details… 51 / 51", animated: true)
    label.cancelPendingUpdates()
    #expect(label.displayedText == label.stringValue)
    try await Task.sleep(for: .milliseconds(300))
    #expect(label.displayedText == "Loading image details… 51 / 51")
}

@MainActor
@Test func nativeHeaderFadesBackWithoutRestartingOnRefresh() {
    let state = makeTestAppState()
    let header = NativeNavigationBar(appState: state)
    header.refresh()
    state.previewAssetID = "preview"
    header.refresh()
    #expect(header.layer?.opacity == 0)
    #expect(header.hitTest(.zero) == nil)
    state.previewAssetID = nil
    header.refresh()
    #expect(!header.isHidden)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        let reveal = header.layer?.animation(forKey: "previewChromeReveal")
        let start = reveal?.beginTime
        #expect(start != nil)
        #expect((start ?? .infinity) <= CACurrentMediaTime())
        #expect(reveal?.duration == MotionTokens.chromeRevealDurationSeconds)
        header.refresh()
        #expect(header.layer?.animation(forKey: "previewChromeReveal")?.beginTime == start)
    }
    state.previewAssetID = "preview"
    header.refresh()
    #expect(header.layer?.opacity == 0)
    #expect(header.hitTest(.zero) == nil)
    if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
        #expect(header.layer?.animation(forKey: "previewChromeReveal")?.duration == MotionTokens.chromeHideDurationSeconds)
    }
}

@MainActor
@Test func nativeHeaderCollapsesLeadingBreadcrumbsInsteadOfShrinkingEveryItem() throws {
    let state = makeTestAppState()
    state.sidebarCollapsed = true
    state.currentFolderURL = URL(fileURLWithPath: "/Volumes/Lightbox-Unmounted-Fixture/Studio Archive/2026/Clients/Spring Lookbook/Selects/Final 粉橘", isDirectory: true)
    let header = NativeNavigationBar(appState: state)
    let control = try #require(headerDescendants(header).compactMap { $0 as? NSPathControl }.first)
    let crumbs = state.breadcrumbs

    header.frame = NSRect(x: 0, y: 0, width: 520, height: 52)
    header.layoutSubtreeIfNeeded()
    let narrow = control.pathItems
    #expect(narrow.first?.title == "…")
    #expect(narrow.count < crumbs.count + 1)
    #expect(narrow.last?.url == crumbs.last?.url)
    // The ellipsis opens the deepest hidden ancestor.
    let hidden = crumbs.count - (narrow.count - 1)
    #expect(narrow.first?.url == crumbs[hidden - 1].url)
    #expect(Array(narrow.dropFirst()).map(\.title) == Array(crumbs.suffix(narrow.count - 1)).map(\.title))

    header.frame = NSRect(x: 0, y: 0, width: 2400, height: 52)
    header.layoutSubtreeIfNeeded()
    #expect(control.pathItems.map(\.title) == crumbs.map(\.title))
}

@MainActor
@Test func nativeHeaderPreservesExplicitBreadcrumbsAcrossUnavailablePaths() throws {
    let state = makeTestAppState()
    let header = NativeNavigationBar(appState: state)
    let control = try #require(headerDescendants(header).compactMap { $0 as? NSPathControl }.first)
    for path in ["/Volumes/Lightbox-Unmounted-Fixture/照片原图/S3",
                 "/Volumes/Lightbox-Unmounted-Fixture/照片原图/子目录 #2", "/"] {
        state.currentFolderURL = URL(fileURLWithPath: path, isDirectory: true)
        header.refresh()
        #expect(control.pathItems.map(\.url) == state.breadcrumbs.map { Optional($0.url) })
        #expect(control.pathItems.map(\.title) == state.breadcrumbs.map(\.title))
        #expect(control.pathItems.allSatisfy { $0.image == nil })
    }
}

@MainActor
private func headerFixture() throws -> (AppState, NativeNavigationBar, NSWindow) {
    let state = makeTestAppState()
    // 啟動時的掃描不能覆蓋測試指定的資料夾與選取項目。
    state.libraryLoadTask?.cancel()
    state.currentFolderURL = URL(fileURLWithPath: "/Volumes/Lightbox-Unmounted-Fixture/Photos/GR3X", isDirectory: true)
    state.libraryLoadingStatus = nil
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 120), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    let header = NativeNavigationBar(appState: state)
    header.frame = NSRect(x: 152, y: 0, width: 1128, height: 52)
    window.contentView?.addSubview(header)
    window.ignoresMouseEvents = true
    // A popover only anchors in a window that is on screen.
    window.orderFrontRegardless()
    header.layoutSubtreeIfNeeded()
    return (state, header, window)
}

@MainActor
@Test func nativeHeaderPathEditorHugsItsTextOnTheTitleAxis() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    let field = try #require(headerDescendants(header).compactMap { $0 as? HeaderPathFieldView }.first)
    let title = try #require(headerDescendants(header).compactMap { $0 as? NSButton }.first { $0.title == "GR3X" })
    #expect(field.isHidden)

    state.focusGoToFolder()
    header.refresh()
    #expect(await waitForLightboxState {
        field.alphaValue == 1 && abs(field.pill.midX - title.frame.midX) < 1 && field.pill.height == title.frame.height && field.pill.minY == title.frame.minY
    })
    let text = ceil((field.textField.stringValue as NSString).size(withAttributes: [.font: HeaderPathFieldView.font]).width)
    #expect(field.textField.stringValue == state.currentFolderURL.path)
    #expect(abs(field.pill.width - (text + 32)) < 1)
    // Centered in the fill, and wide enough to hold the whole path.
    let textFrame = field.convert(field.textField.frame, to: header)
    #expect(abs(textFrame.midX - field.pill.midX) <= 0.5)
    #expect(field.textField.frame.width >= text)
    #expect(!field.textField.isBordered && !field.textField.drawsBackground)

    // Typing grows the fill up to its cap, still centered.
    field.textField.stringValue = String(repeating: "very-long-folder-name/", count: 20)
    header.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.textField))
    header.layoutSubtreeIfNeeded()
    #expect(await waitForLightboxState { field.pill.width == 560 })
    #expect(abs(field.pill.midX - title.frame.midX) < 1)

    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    header.layoutSubtreeIfNeeded()
    #expect(await waitForLightboxState { field.isHidden })
    #expect(!state.editingHeaderPath)
}

@MainActor
@Test func nativeHeaderFilterButtonSitsLeftOfSearchAndShowsThePanel() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    // Without NSApp running, a popover's closing animation stops the main run
    // loop, which ends the test process.
    header.filterPopover.animates = false
    let text = FilterText(state.appLanguage)
    let buttons = headerDescendants(header).compactMap { $0 as? HeaderIconButton }
    let filter = try #require(buttons.first { $0.accessibilityLabel() == text.title })
    let search = try #require(buttons.first { $0.accessibilityLabel() == state.localized(.search) })
    #expect(filter.frame.maxX == search.frame.minX)
    #expect(filter.frame.minY == search.frame.minY)

    state.attributeFilter.orientation = .landscape
    header.refresh()
    #expect(filter.accessibilityLabel() == "\(text.title): \(text.chip(state.attributeFilter))")
    #expect(filter.contentTintColor == NSColor(LightboxColorTokens.accent))

    state.attributeFilter = GalleryAttributeFilter()
    state.selectedFilter = .tag("Red")
    header.refresh()
    #expect(filter.accessibilityLabel() == "\(text.title): Red")
    #expect(filter.contentTintColor == NSColor(LightboxColorTokens.accent))
    state.clearAssetFilters()
    header.refresh()
    #expect(filter.accessibilityLabel() == text.title)

    // The menu command drives the same popover through app state.
    state.showsAttributeFilterPanel = true
    header.refresh()
    let popoverShown = { header.filterPopover.isShown }
    #expect(await waitForLightboxState(condition: popoverShown))
    state.showsAttributeFilterPanel = false
    header.refresh()
    #expect(await waitForLightboxState { !popoverShown() })

    // The button toggles it as well.
    _ = filter.sendAction(filter.action, to: filter.target)
    #expect(state.showsAttributeFilterPanel)
    #expect(await waitForLightboxState(condition: popoverShown))
    _ = filter.sendAction(filter.action, to: filter.target)
    #expect(!state.showsAttributeFilterPanel)
    #expect(await waitForLightboxState { !popoverShown() })

    // Search opening moves it beside the field; the title stays clear of it.
    state.focusSearch()
    header.refresh()
    let field = try #require(headerDescendants(header).compactMap { $0 as? NSSearchField }.first)
    #expect(await waitForLightboxState { filter.frame.maxX <= field.frame.minX && field.frame.minX - filter.frame.maxX <= 4 })
    let title = try #require(headerDescendants(header).compactMap { $0 as? NSButton }.first { $0.title == "GR3X" })
    #expect(title.frame.maxX < filter.frame.minX)
}

@MainActor
@Test func nativeHeaderFilterButtonKeepsWorkingWhenPressedRepeatedly() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    header.filterPopover.animates = false
    let filter = try #require(headerDescendants(header).compactMap { $0 as? HeaderIconButton }
        .first { $0.accessibilityLabel() == FilterText(state.appLanguage).title })
    // A transient popover swallows presses on its own button.
    #expect(header.filterPopover.behavior == .applicationDefined)
    var opened: [NSPopover] = []
    for press in 1...9 {
        _ = filter.sendAction(filter.action, to: filter.target)
        header.refresh()
        let isOpen = press % 2 == 1
        #expect(state.showsAttributeFilterPanel == isOpen)
        #expect(header.filterPopover.isShown == isOpen && filter.isShowingPanel == isOpen)
        if isOpen {
            #expect(!opened.contains { $0 === header.filterPopover })
            #expect(header.filterPopover.contentViewController != nil)
            opened.append(header.filterPopover)
        }
    }
    _ = filter.sendAction(filter.action, to: filter.target)
    #expect(opened.allSatisfy { !$0.isShown })

    // Closed by something else, the button opens it with one press.
    state.showsAttributeFilterPanel = true
    header.refresh()
    try #require(await waitForLightboxState { header.filterPopover.isShown })
    header.filterPopover.close()
    #expect(await waitForLightboxState { !state.showsAttributeFilterPanel })
    _ = filter.sendAction(filter.action, to: filter.target)
    #expect(header.filterPopover.isShown && state.showsAttributeFilterPanel)
    _ = filter.sendAction(filter.action, to: filter.target)
}

@MainActor
@Test func nativeHeaderClosesFilterWhenComparisonHidesTheHeader() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    header.filterPopover.animates = false
    state.assets = ["a", "b"].map { previewRouteAsset(id: $0, name: $0 + ".jpg", addedAt: 0) }
    state.selectedAssetIDs = ["a", "b"]
    state.showsAttributeFilterPanel = true
    header.refresh()
    try #require(await waitForLightboxState { header.filterPopover.isShown })

    state.showComparisonFromSelection()
    header.refresh()
    try #require(state.isComparing)
    #expect(!state.canShowAttributeFilterPanel)
    #expect(await waitForLightboxState(timeout: .seconds(2)) {
        !header.filterPopover.isShown && !state.showsAttributeFilterPanel
    })
    state.closeComparison()
    header.refresh()
    #expect(state.canShowAttributeFilterPanel)
    #expect(state.selectedAssetIDs == ["a", "b"])
}

@MainActor
@Test func nativeHeaderFitsSelectionBesideSearchAtMinimumWindowWidth() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    window.setContentSize(NSSize(width: 980, height: 680))
    header.frame = NSRect(x: 152, y: 610, width: 828, height: 52)
    state.sidebarCollapsed = false
    state.sidebarWidth = LightboxSettingsStore.sidebarWidthRange.upperBound
    state.focusSearch()
    header.refresh()
    let search = try #require(header.subviews.compactMap { $0 as? NSSearchField }.first)
    let filter = try #require(header.subviews.compactMap { $0 as? HeaderIconButton }
        .first { $0.accessibilityLabel() == FilterText(state.appLanguage).title })
    let panel = try #require(header.subviews.compactMap { $0 as? NSHostingView<NativeHeaderPanel> }
        .first { $0.rootView.kind == .selection })
    try #require(await waitForLightboxState { filter.frame.maxX == search.frame.minX && !search.isHidden })
    let searchFrame = search.frame
    state.selectedAssetIDs = ["a", "b"]
    header.refresh()
    header.layoutSubtreeIfNeeded()
    try #require(await waitForLightboxState { !panel.isHidden && panel.alphaValue == 1 })
    let minimum = NSHostingController(rootView: panel.rootView).sizeThatFits(in: NSSize(width: 0, height: 44))
    #expect(minimum.width > 0 && minimum.width <= panel.frame.width)
    #expect(panel.frame.maxX < filter.frame.minX)
    #expect(filter.frame.maxX == search.frame.minX)
    #expect(search.frame == searchFrame)
}

@MainActor
@Test(arguments: [true, false])
func nativeHeaderBlocksBackgroundCommandsDuringInspection(comparing: Bool) throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    state.assets = ["a", "b"].map { previewRouteAsset(id: $0, name: $0 + ".jpg", addedAt: 0) }
    state.selectedAssetIDs = ["a", "b"]
    if comparing {
        state.showComparisonFromSelection()
    } else {
        state.previewAssetID = "a"
        state.previewPhase = .open
    }
    try #require(state.hasActiveOverlay)
    header.refresh()
    let responder = window.firstResponder
    let folder = state.currentFolderURL
    let collapsed = state.sidebarCollapsed
    let search = state.searchFocusGeneration
    let path = state.goToFolderFocusGeneration
    state.focusSearch()
    state.focusGoToFolder()
    state.toggleSidebar()
    state.openParentFolder()
    header.refresh()
    #expect(!state.canOpenParentFolder)
    #expect(state.currentFolderURL == folder)
    #expect(state.sidebarCollapsed == collapsed)
    #expect(state.searchFocusGeneration == search)
    #expect(state.goToFolderFocusGeneration == path)
    #expect(window.firstResponder === responder)
    #expect(state.hasActiveOverlay)
}

@MainActor
@Test func nativeHeaderKeepsSelectionOnSearchAndReleasesEmptyFieldOnTabChange() async throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    state.assets = [previewRouteAsset(id: "a", name: "a.jpg", addedAt: 0)]
    state.replaceSelection(with: ["a"])
    header.refresh()
    state.focusSearch()
    header.refresh()
    let field = try #require(header.subviews.compactMap { $0 as? NSSearchField }.first)
    try #require(await waitForLightboxState { field.currentEditor() != nil && !field.isHidden })
    #expect(state.selectedAssetIDs == ["a"])
    let original = state.activeTabID
    state.duplicateTab(original)
    try #require(state.activeTabID != original)
    header.refresh()
    #expect(await waitForLightboxState { field.currentEditor() == nil && field.isHidden })
}

@MainActor
@Test func nativeHeaderDisablesPathEditingInTrash() throws {
    let (state, header, window) = try headerFixture()
    defer { window.close() }
    let title = try #require(headerDescendants(header).compactMap { $0 as? NSButton }.first { $0.title == "GR3X" })
    state.isApplyingTabState = true
    state.selectedFilter = .trash
    state.isApplyingTabState = false
    header.refresh()
    #expect(!title.isEnabled)
    #expect(title.menu == nil && title.toolTip == nil)
    let old = state.goToFolderFocusGeneration
    state.focusGoToFolder()
    #expect(state.goToFolderFocusGeneration == old)
}
