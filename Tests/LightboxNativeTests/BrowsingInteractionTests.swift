import AppKit
import SwiftUI
import Testing
@testable import LightboxNative

@MainActor
private func browsingState() async throws -> (AppState, URL) {
    let defaults = try #require(LightboxTestUserDefaults())
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxBrowsing-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let tab = LightboxTab(source: LibrarySource(id: "test", name: "Test", rootURL: root, kind: .external), folderURL: root)
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = makeTestAppState(libraryDefaults: defaults)
    await waitWhile { state.libraryLoadingStatus != nil }
    state.assets = (0..<60).map { previewRouteAsset(id: "photo-\($0)", name: "\($0).jpg", addedAt: Double($0)) }
    return (state, root)
}

@MainActor
private func findTable(_ view: NSView) -> FileListTableView? {
    if let table = view as? FileListTableView { return table }
    return view.subviews.lazy.compactMap { findTable($0) }.first
}

@Test @MainActor func browsingBottomRowsReceiveClicks() async throws {
    let (state, root) = try await browsingState()
    defer { try? FileManager.default.removeItem(at: root) }
    state.galleryViewMode = .list
    state.appLanguage = .traditionalChinese
    let host = NSHostingView(rootView: GalleryListView().environmentObject(state))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 732),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    host.layoutSubtreeIfNeeded()
    try await Task.sleep(for: .milliseconds(80))
    host.layoutSubtreeIfNeeded()
    let table = try #require(findTable(host))
    #expect(table.numberOfRows == state.activeFolderEntries.count + 60)
    let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("date"))
    let date = try #require((table.view(atColumn: column, row: 0, makeIfNecessary: true) as? NSTableCellView)?.textField)
    #expect(date.intrinsicContentSize.width <= date.bounds.width)
    let scroll = try #require(table.enclosingScrollView)
    let parent = try #require(scroll.superview)
    for y in [90, 68, 42, 16] {
        let point = CGPoint(x: 90, y: y)
        let hit = try #require(scroll.hitTest(parent.convert(point, from: nil)))
        #expect(table.row(at: table.convert(point, from: nil)) >= 0)
        #expect(hit === table || hit.isDescendant(of: table))
    }
    table.scrollRowToVisible(48)
    let firstVisible = try #require(state.previewSpaceAssetFrames.filter { $0.value.midY >= 52 }.min { $0.value.minY < $1.value.minY }?.key)
    state.galleryViewMode = .grid
    #expect(state.activeTabScrollAnchorAssetID == firstVisible)
    #expect(!state.hasExplicitSelection)
}

@Test @MainActor func browsingSelectionSurvivesComparisonAndViewSwitch() async throws {
    let (state, root) = try await browsingState()
    defer { try? FileManager.default.removeItem(at: root) }
    state.galleryViewMode = .list
    let last = try #require(state.activeAssets.last?.id)
    let pair = Set(state.activeAssets.suffix(2).map(\.id))
    state.replaceSelection(with: pair, primary: last, anchor: last)
    state.galleryKeyboardFocusID = last
    state.galleryViewMode = .grid
    #expect(state.activeTabScrollAnchorAssetID == last)
    state.showComparisonFromSelection()
    try #require(state.isComparing)
    state.closeComparison()
    #expect(state.selectedAssetIDs == pair)
    #expect(state.selectedAssetID == last)
    #expect(state.selectionAnchorID == last)
}

@Test @MainActor func browsingLoupeMarginsClickButDragDoesNotDismiss() throws {
    _ = NSApplication.shared
    let loupe = PreviewLoupeView(frame: CGRect(x: 0, y: 0, width: 800, height: 600))
    var dismissals = 0
    loupe.onDismiss = { dismissals += 1 }
    loupe.layoutSubtreeIfNeeded()
    let target = try #require(loupe.hitTest(CGPoint(x: 120, y: 120)))
    func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: 120), modifierFlags: [],
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
    }
    target.mouseDown(with: try event(.leftMouseDown, 120))
    target.mouseDragged(with: try event(.leftMouseDragged, 145))
    target.mouseUp(with: try event(.leftMouseUp, 145))
    #expect(dismissals == 0)
    target.mouseDown(with: try event(.leftMouseDown, 120))
    target.mouseUp(with: try event(.leftMouseUp, 120))
    #expect(dismissals == 1)
}

@Test func browsingComparisonPanUsesRelativePositions() {
    let start = ComparisonZoom()
    let left = start.translated(by: CGSize(width: 100, height: -50), in: CGSize(width: 400, height: 200))
    let right = start.translated(by: CGSize(width: 50, height: -50), in: CGSize(width: 200, height: 200))
    #expect(left == right)
    #expect(left.anchor == UnitPoint(x: 0.25, y: 0.75))
    #expect(left.translated(by: CGSize(width: 800, height: -400), in: CGSize(width: 400, height: 200)).anchor == .bottomLeading)
    #expect(left.translated(by: .zero, in: .zero) == left)
}

@Test @MainActor func browsingListHandsSpaceToRevealedGridCard() async throws {
    let (state, root) = try await browsingState()
    defer { try? FileManager.default.removeItem(at: root) }
    state.galleryViewMode = .list
    let host = NSHostingView(rootView: RootShellView().environmentObject(state))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 732),
                          styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderBack(nil)
    defer { state.closePreview(); window.close() }
    try #require(await waitForLightboxState(timeout: .seconds(5)) {
        host.layoutSubtreeIfNeeded()
        return findTable(host)?.numberOfRows == state.activeAssets.count
    })
    let table = try #require(findTable(host))
    let row = table.numberOfRows - 3
    table.scrollRowToVisible(row)
    table.selectRowIndexes([row], byExtendingSelection: false)
    window.makeFirstResponder(table)
    let selected = try #require(state.selectedAssetID)
    withAnimation(MotionTokens.standard) { state.galleryViewMode = .grid }
    try #require(await waitForLightboxState(timeout: .seconds(5)) {
        host.layoutSubtreeIfNeeded()
        return window.firstResponder is AssetInteractionView
            && state.previewSpaceFrame(for: selected)?.intersects(host.bounds) == true
    })
    let card = try #require(window.firstResponder as? AssetInteractionView, "responder: \(String(describing: window.firstResponder))")
    let frame = try #require(state.previewSpaceFrame(for: selected))
    #expect(frame.intersects(host.bounds))
    let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    card.keyDown(with: space)
    #expect(state.previewAssetID == selected)
}

// AppKit 送出按下事件時，縮圖會同步讀取放開事件，預覽則直接處理按下。
// 只在測試視窗供應這兩個事件，不移動系統指標，也不碰其他視窗的事件佇列。
@MainActor private final class BrowsingClickWindow: NSWindow {
    private var down: NSEvent?
    private var up: NSEvent?
    override var currentEvent: NSEvent? { down ?? super.currentEvent }
    var dragRequests = 0
    override func performDrag(with event: NSEvent) { dragRequests += 1 }

    func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, count: Int = 1) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
            context: nil, eventNumber: count, clickCount: count, pressure: 1))
    }

    func target(at point: NSPoint, in view: NSView) throws -> NSView? {
        down = try mouseEvent(.leftMouseDown, at: point)
        defer { down = nil }
        return view.hitTest(point)
    }

    override func nextEvent(matching mask: NSEvent.EventTypeMask, until expiration: Date?,
                            inMode mode: RunLoop.Mode, dequeue deqFlag: Bool) -> NSEvent? {
        if let up, mask.contains(.leftMouseUp) {
            if deqFlag { self.up = nil }
            return up
        }
        return super.nextEvent(matching: mask, until: expiration, inMode: mode, dequeue: deqFlag)
    }

    func click(at point: NSPoint, count: Int, releaseAt: NSPoint? = nil) throws {
        let press = try mouseEvent(.leftMouseDown, at: point, count: count)
        up = try mouseEvent(.leftMouseUp, at: releaseAt ?? point, count: count)
        down = press
        NSApp.sendEvent(press)
        down = nil
        if let up { self.up = nil; NSApp.sendEvent(up) }
    }
}

@Test(arguments: [true, false]) @MainActor func browsingHeaderDoesNotOpenCoveredPhoto(sidebarCollapsed: Bool) async throws {
    let (state, root) = try await browsingState()
    defer { try? FileManager.default.removeItem(at: root) }
    state.sidebarCollapsed = sidebarCollapsed
    let host = NSHostingView(rootView: RootShellView().environmentObject(state))
    let window = BrowsingClickWindow(contentRect: CGRect(x: 0, y: 0, width: 1080, height: 732),
        styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderBack(nil)
    defer { state.closePreview(); window.close() }
    func card(_ v: NSView) -> AssetInteractionView? {
        if let c = v as? AssetInteractionView, c.debugSurface == "gallery-card" { return c }
        return v.subviews.lazy.compactMap(card).first
    }
    await waitWhile {
        host.layoutSubtreeIfNeeded()
        return card(host)?.enclosingScrollView == nil
    }
    let scroll = try #require(card(host)?.enclosingScrollView)
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 104))
    scroll.reflectScrolledClipView(scroll.contentView)
    await waitWhile {
        host.layoutSubtreeIfNeeded()
        return !state.previewSpaceAssetFrames.values.contains { $0.minY < 0 && $0.maxY > 70 }
    }
    let pair = try #require(state.previewSpaceAssetFrames.first {
        $0.value.minY < 0 && $0.value.maxY > 70 && $0.value.midX > 210 && $0.value.midX < 530
    })
    func point(_ y: CGFloat) -> NSPoint { NSPoint(x: pair.value.midX, y: host.bounds.height - y) }
    // 模擬原生工具列還未鋪滿整個標頭。縮圖仍在下方，邊界之上的事件屬於視窗。
    let edge = LightboxControlMetrics.headerHeight
    for y in [CGFloat(5), 28, edge - 1] {
        let target = try window.target(at: point(y), in: host)
        #expect(target is TitlebarInteractionView)
    }
    let dragArea = try #require(window.target(at: point(edge - 1), in: host) as? TitlebarInteractionView)
    #expect(dragArea.mouseDownCanMoveWindow)
    dragArea.mouseDown(with: try window.mouseEvent(.leftMouseDown, at: point(edge - 1)))
    #expect(window.dragRequests == 1)
    try window.click(at: point(edge - 1), count: 1)
    try #require(state.previewAssetID == nil)

    // 從可見照片按下，越界放開，再快速點第二下。AppKit 可能沿用第一次的接收者。
    try window.click(at: point(edge + 2), count: 1, releaseAt: point(edge - 1))
    try #require(state.previewAssetID == nil)
    try window.click(at: point(edge - 1), count: 2)
    try #require(state.previewAssetID == nil)
    try window.click(at: point(edge + 1), count: 1)
    try #require(state.previewAssetID == pair.key)
    await waitWhile(timeout: .seconds(2)) { state.previewPhase != .open }
    try #require(state.previewPhase == .open)
    let openTarget = try window.target(at: point(edge - 1), in: host)
    #expect(!(openTarget is TitlebarInteractionView))
    try #require(state.beginPreviewClose(after: .seconds(3)))
    await waitWhile(timeout: .seconds(1)) {
        host.layoutSubtreeIfNeeded()
        return !((try? window.target(at: point(edge - 1), in: host)) is TitlebarInteractionView)
    }
    let closingTarget = try window.target(at: point(edge - 1), in: host)
    try #require(closingTarget is TitlebarInteractionView)
    try window.click(at: point(edge - 1), count: 1)
    #expect(state.previewPhase == .closing)
    #expect(state.previewAssetID == pair.key)

    // 裝上正式工具列後，路徑仍由原生控制項接收，拖曳區只接手空隙。
    state.closePreview()
    let coordinator = WindowConfigurator.Coordinator(appState: state)
    coordinator.configureIfNeeded(from: host)
    defer { withExtendedLifetime(coordinator) {} }
    let frameView = try #require(host.superview)
    func breadcrumb(in view: NSView) -> BreadcrumbPathControl? {
        if let path = view as? BreadcrumbPathControl { return path }
        return view.subviews.lazy.compactMap(breadcrumb).first
    }
    await waitWhile(timeout: .seconds(2)) {
        frameView.layoutSubtreeIfNeeded()
        guard let path = breadcrumb(in: frameView) else { return true }
        return path.isHiddenOrHasHiddenAncestor || path.bounds.isEmpty
    }
    let path = try #require(breadcrumb(in: frameView))
    let center = path.convert(NSPoint(x: path.bounds.midX, y: path.bounds.midY), to: nil)
    let pathTarget = try #require(try window.target(at: center, in: frameView))
    #expect(pathTarget === path || pathTarget.isDescendant(of: path))
}

@Test @MainActor func browsingStationaryClicksAlternateInRealGallery() async throws {
    let (state, root) = try await browsingState()
    defer { try? FileManager.default.removeItem(at: root) }
    let host = NSHostingView(rootView: RootShellView().environmentObject(state))
    let window = BrowsingClickWindow(contentRect: CGRect(x: 0, y: 0, width: 980, height: 732),
                                     styleMask: .borderless, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderBack(nil)
    defer { state.closePreview(); window.close() }
    let first = try #require(state.activeAssets.first)
    await waitWhile(timeout: .seconds(3)) {
        host.layoutSubtreeIfNeeded()
        return state.previewSpaceFrame(for: first.id) == nil
    }
    let frame = try #require(state.previewSpaceFrame(for: first.id))
    let point = NSPoint(x: frame.midX, y: host.bounds.height - frame.midY)
    for count in 1...8 {
        try window.click(at: point, count: count)
        try await Task.sleep(for: .milliseconds(80))
        host.layoutSubtreeIfNeeded()
        let showing = state.isPreviewPresented && !state.isPreviewClosing
        #expect(showing == !count.isMultiple(of: 2), "click \(count)")
        if showing { #expect(state.previewAssetID == first.id) }
    }
}
