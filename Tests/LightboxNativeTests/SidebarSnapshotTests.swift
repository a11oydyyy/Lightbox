import AppKit
import SwiftUI
import Testing
@testable import LightboxNative

// Visual review of the sidebar alone, light and dark, with fixture folders.
// Opt-in: LIGHTBOX_UI_SNAPSHOT=1 swift test --filter sidebarSnapshot.
// Writes to .claude-preview/ui (git-excluded). Materials do not render offscreen.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTBOX_UI_SNAPSHOT"] == "1"))
@MainActor func sidebarSnapshot() async throws {
    let output = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".claude-preview/ui", isDirectory: true)
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxSidebarSnapshot-\(UUID())").standardizedFileURL
    defer { try? FileManager.default.removeItem(at: work) }
    func folder(_ path: String) throws -> URL {
        let url = work.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    let documents = try folder("Documents")
    for path in ["2025/春季", "2025/秋季", "2026/一月/婚禮", "2026/一月/人像", "2026/一月/街拍",
                 "2026/一月/風景", "2026/二月", "2026/三月", "帳單"] {
        _ = try folder("Documents/\(path)")
    }
    let current = try folder("Documents/2026/一月/婚禮")
    var directories: [SidebarLocationID: SidebarDirectoryIdentity] = [.documents: .init(url: documents)]
    for (location, name) in [(SidebarLocationID.desktop, "Desktop"), (.downloads, "Downloads"), (.pictures, "Pictures")] {
        directories[location] = .init(url: try folder(name))
    }
    let snapshot = SidebarDestinationSnapshot(
        locations: [.desktop, .documents, .downloads, .pictures],
        volumes: [.init(url: try folder("Archive SSD"), displayName: "Archive SSD")],
        locationDirectories: directories)

    let suite = "LightboxSidebarSnapshot-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let tabs = try ["旅行 2026", "婚禮精選", "產品照"].map { name in
        let url = try folder("Tabs/\(name)")
        return LightboxTab(source: LibrarySource(id: "snapshot-\(name)", name: name, rootURL: url, kind: .external), folderURL: url)
    }
    let pinned = try ["街拍", "京都 2025", "人像", "修圖待辦"].map { name in
        LibrarySource(id: "pinned-\(name)", name: name, rootURL: try folder("Pinned/\(name)"), kind: .external)
    }
    LightboxTabStore.save(tabs: tabs, activeTabID: tabs[0].id, defaults: defaults)
    LibrarySourceStore.saveExternalSources(pinned, defaults: defaults)

    let state = AppState(indexDatabaseURL: work.appendingPathComponent("index.sqlite"), libraryDefaults: defaults,
                         sidebarDestinationLoader: { _ in snapshot })
    state.appLanguage = .traditionalChinese
    state.sidebarVisibleLocationIDs.insert(.volumes)
    state.sidebarCollapsed = false
    let navigation = state.sidebarNavigation
    navigation.collapsedSections = []
    for _ in 0..<200 where state.libraryLoadingStatus != nil || state.sidebarVolumes.isEmpty {
        try await Task.sleep(for: .milliseconds(20))
    }
    // 2025 is open too, so an ancestor rail passes its grandchildren.
    navigation.expandedPaths = Set(["", "/2025", "/2026", "/2026/一月"].map { documents.path + $0 })
    state.openSidebarFolder(current)

    func sidebar(hovering: String? = nil) -> some View {
        ResidentSidebarHost(appState: state)
        .environment(\.sidebarHoverPreviewPath, hovering)
        .frame(width: state.sidebarWidth + SidebarMetrics.panelLeadingInset)
        .frame(maxHeight: .infinity)
        .padding(.trailing, 10)
        .background(LightboxColorTokens.canvas)
    }
    let host = NSHostingView(rootView: sidebar())
    let size = CGSize(width: state.sidebarWidth + SidebarMetrics.panelLeadingInset + 10, height: 900)
    let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    window.contentView = host
    window.orderFrontRegardless()
    defer { window.close() }

    func render(_ name: String) async throws {
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for _ in 0..<15 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(40))
            }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("\(name)-\(appearance == .aqua ? "light" : "dark").png"))
        }
    }
    try await render("polish-sidebar")
    // A nested row with guides passing beside and below it, drawn as hovered.
    host.rootView = sidebar(hovering: documents.path + "/2026/一月/人像")
    try await render("polish-hover")
    // A tab row offers the pin for its folder.
    host.rootView = sidebar(hovering: tabs[1].folderURL.path)
    try await render("polish-tab-hover")
    host.rootView = sidebar()

    // A short window scrolled to the middle shows both edge fades.
    func scrollView(in view: NSView) -> NSScrollView? {
        (view as? NSScrollView) ?? view.subviews.lazy.compactMap { scrollView(in: $0) }.first
    }
    window.setContentSize(CGSize(width: size.width, height: 520))
    try await Task.sleep(for: .milliseconds(200))
    if let scroll = scrollView(in: host) {
        scroll.contentView.scroll(to: CGPoint(x: 0, y: 150))
        scroll.reflectScrolledClipView(scroll.contentView)
    }
    try await render("polish-sidebar-scrolled")

    window.setContentSize(size)
    navigation.collapsedSections = [.pinned, .volumes]
    try await render("polish-sidebar-collapsed")
}
