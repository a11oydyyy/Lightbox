import AppKit
import SwiftUI
import Testing
@testable import LightboxNative

// Visual review of Sort & Filter alone, light and dark, at rest and filtering.
// Opt-in: LIGHTBOX_UI_SNAPSHOT=1 swift test --filter filterPanelSnapshot.
// Writes to .claude-preview/ui (git-excluded). Materials do not render offscreen.
@Test(.enabled(if: ProcessInfo.processInfo.environment["LIGHTBOX_UI_SNAPSHOT"] == "1"))
@MainActor func filterPanelSnapshot() async throws {
    let output = lightboxSnapshotFolder
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxFilterSnapshot-\(UUID())")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    let suite = "LightboxFilterSnapshot-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: work) }
    let source = LibrarySource(id: "filter-snapshot", name: "Filter", rootURL: work, kind: .external)
    let tab = LightboxTab(source: source, folderURL: work)
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = AppState(indexDatabaseURL: work.appendingPathComponent("index.sqlite"), libraryDefaults: defaults,
                         sidebarDestinationLoader: { _ in .init(locations: [], volumes: []) })
    for _ in 0..<200 where state.libraryLoadingStatus != nil { try await Task.sleep(for: .milliseconds(20)) }
    // No square image and nothing over 50 MB: those choices are dimmed.
    var assets: [LightboxAsset] = []
    for index in 0..<342 {
        let isPortrait = index % 4 == 0
        let name = "IMG_\(index)." + (index % 3 == 0 ? "CR3" : "jpg")
        let added = Date().addingTimeInterval(-Double(index % 40) * 86_400)
        var asset = LightboxAsset(
            id: "f\(index)", originalName: name, width: isPortrait ? 4000 : 6000, height: isPortrait ? 6000 : 4000,
            tags: index % 6 == 0 ? ["Red"] : [], sourceURL: work.appendingPathComponent(name), addedAt: added,
            fileSize: Int64(index % 45) * 1_000_000, palette: MockPalette.imported[0],
            metadataLoaded: true)
        asset.hasCameraRawSettings = index % 5 == 0
        assets.append(asset)
    }
    state.assets = assets

    for (name, language, filter) in [
        ("rest", LightboxLanguage.traditionalChinese, GalleryAttributeFilter()),
        ("active", .traditionalChinese, GalleryAttributeFilter(kind: .raw, orientation: .landscape, addedDate: .thisMonth)),
        ("english", .english, GalleryAttributeFilter(orientation: .portrait)),
        ("japanese", .japanese, GalleryAttributeFilter(cameraRaw: .edited)),
        ("tag", .traditionalChinese, GalleryAttributeFilter(kind: .raw)),
        ("range", .traditionalChinese, GalleryAttributeFilter.added(in: DateInterval(
            start: Calendar.current.startOfDay(for: Date().addingTimeInterval(-24 * 86_400)),
            end: Calendar.current.startOfDay(for: Date().addingTimeInterval(-11 * 86_400)))))
    ] {
        state.appLanguage = language
        state.attributeFilter = filter
        state.selectedFilter = name == "tag" ? .tag("Red") : .all
        // 樣本只有記憶體中的標籤，避免背景回讀不存在的檔案把紅標清掉。
        if name == "tag" { state.assetMetadata.cancel() }
        state.sortField = name == "tag" ? .tag : .time
        let host = NSHostingView(rootView: AttributeFilterPanel().environmentObject(state)
            .tint(LightboxColorTokens.accent))
        host.frame.size = host.fittingSize
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            window.appearance = NSAppearance(named: appearance)
            for _ in 0..<12 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(40))
            }
            if name == "tag" { #expect(state.activeAssets.count == 57) }
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            let data = try #require(rep.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent("filter-\(name)-\(appearance == .aqua ? "light" : "dark").png"))
        }
    }
}
