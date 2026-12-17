import AppKit
import Testing
@testable import LightboxNative

@MainActor
private final class PreviewClickTarget: NSView {
    var enabled = true
    var clicks: [Int] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        enabled ? super.hitTest(point) : nil
    }

    override func mouseDown(with event: NSEvent) {
        clicks.append(event.clickCount)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// 必須經過 AppKit 分派。直接呼叫 mouseDown 或預覽動作無法重現連點送回舊視圖。
@Test @MainActor func previewStationaryClicksFollowTheVisibleLayer() throws {
    _ = NSApplication.shared
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 500, height: 400),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.orderFrontRegardless()
    defer { window.close() }

    let state = makeTestAppState()
    let host = try #require(window.contentView)
    let card = PreviewClickTarget(frame: host.bounds)
    let preview = PreviewClickTarget(frame: host.bounds)
    let catcher = PreviewRootClickCatcherView(frame: host.bounds)
    catcher.appState = state
    host.addSubview(card)
    host.addSubview(catcher)

    func click(_ count: Int) throws {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = try #require(NSEvent.mouseEvent(
                with: type, location: CGPoint(x: 180, y: 250), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: count, clickCount: count, pressure: 1
            ))
            NSApp.sendEvent(event)
        }
    }

    try click(1)
    try #require(card.clicks == [1])
    state.showPreview(for: previewRouteAsset(id: "click", name: "click.jpg", addedAt: 0))
    state.markPreviewInteractionLayerReady(true)
    card.enabled = false
    host.addSubview(preview)
    try click(2)
    try #require(state.beginPreviewClose())
    try click(3)
    #expect(card.clicks == [1])
    #expect(preview.clicks.count == 2)

    // 關閉後舊預覽可能仍在視圖樹中，下一下必須回到縮圖。
    state.closePreview()
    preview.enabled = false
    card.enabled = true
    try click(4)
    #expect(card.clicks.count == 2)
    #expect(preview.clicks.count == 2)

    // 純圖庫操作仍收到原生雙擊。
    try click(1)
    try click(2)
    #expect(Array(card.clicks.suffix(2)) == [1, 2])
}
