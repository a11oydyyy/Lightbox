import AppKit
import SwiftUI
import Testing
@testable import LightboxNative

@Test @MainActor func sidebarRevealWaitsForLoadedAncestorsAndRejectsMissingChildren() throws {
    let suite = "LightboxReveal-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let navigation = SidebarNavigationState(defaults: defaults)
    let root = SidebarTreeRowID(root: "/Volumes/SSD", path: "/Volumes/SSD")
    let parent = SidebarTreeRowID(root: root.root, path: "/Volumes/SSD/图库")
    let target = SidebarTreeRowID(root: root.root, path: "/Volumes/SSD/图库/B页")
    #expect(navigation.revealStep(for: target, available: []) == .scrollTo(root))
    #expect(navigation.revealStep(for: target, available: [root]) == .waitingForChildren)
    navigation.registerChildren([parent], of: root)
    #expect(navigation.revealStep(for: target, available: [root]) == .scrollTo(parent))
    #expect(navigation.revealStep(for: target, available: [root, parent]) == .waitingForChildren)
    navigation.registerChildren([target], of: parent)
    #expect(navigation.revealStep(for: target, available: [root, parent]) == .scrollTo(target))
    navigation.forgetChildren(of: parent)
    #expect(navigation.revealStep(for: target, available: [root, parent]) == .waitingForChildren)
    navigation.registerChildren([], of: parent)
    #expect(navigation.revealStep(for: target, available: [root, parent]) == .missing)
    #expect(navigation.revealStep(for: .init(root: root.root, path: "/Volumes/SSDBackup/B页"), available: []) == .missing)
    navigation.pendingReveal = target
    navigation.resetReveal()
    #expect(navigation.pendingReveal == nil)
    #expect(navigation.revealStep(for: target, available: [root]) == .waitingForChildren)
}

@Test @MainActor func sidebarCollapsedSectionsPersist() throws {
    let suite = "LightboxSections-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let navigation = SidebarNavigationState(defaults: defaults)
    #expect(navigation.collapsedSections.isEmpty)
    navigation.toggleSection(.locations)
    navigation.toggleSection(.tabs)
    #expect(SidebarNavigationState(defaults: defaults).collapsedSections == [.locations, .tabs])
    navigation.toggleSection(.tabs)
    navigation.expandSection(.locations)
    #expect(SidebarNavigationState(defaults: defaults).collapsedSections.isEmpty)
}

@Test @MainActor func newTabRevealsOnlyTheTabsSection() {
    let state = makeTestAppState()
    state.sidebarNavigation.collapsedSections = [.tabs, .locations]
    let count = state.tabs.count
    state.newTab()
    #expect(state.tabs.count == count + 1)
    #expect(state.sidebarNavigation.collapsedSections == [.locations])
}

@Test func sidebarTreeGuideMarksTheBranchToTheCurrentFolder() {
    #expect(SidebarTreeGuide.leads("/a/b", to: "/a/b/c"))
    #expect(SidebarTreeGuide.leads("/a/b", to: "/a/b"))
    #expect(!SidebarTreeGuide.leads("/a/b", to: "/a/bc"))
    #expect(!SidebarTreeGuide.leads("/a/b", to: nil))

    let root = SidebarTreeGuide()
    // Three children of a section root; the second leads to the current folder.
    let children = (0..<3).map { root.child(parentDepth: 0, index: $0, count: 3, activeIndex: 1) }
    #expect(children.map(\.branch) == [.passing, .target, .off])
    #expect(children.map(\.isLast) == [false, false, true])
    #expect(children.allSatisfy { $0.ancestors.isEmpty })
    // Under each: the rail passes on to the current branch, stays faint, or has ended.
    let grandchildren = children.map { $0.child(parentDepth: 1, index: 0, count: 1, activeIndex: nil) }
    #expect(grandchildren.map(\.ancestors) == [[.active], [.faint], [.none]])
    #expect(grandchildren.allSatisfy { $0.branch == .off && $0.isLast })
}

@Test func sidebarTreeGuideStaysOutOfHoverFills() {
    for depth in 1...14 {
        let fill = CGFloat(depth) * SidebarMetrics.treeIndent
        // The static endpoint also leaves space for the 5pt corner radius.
        let end = SidebarTreeGuide.elbowEnd(depth: depth)
        #expect(end == fill - 1)
        #expect(SidebarTreeGuide.railX(level: depth - 1) + 5 <= end)
    }
}

@Test func sidebarTreeGuidePreservesFolderNamesAtEveryWidth() {
    #expect(SidebarMetrics.treeIndent == 16)
    #expect(SidebarTreeGuide.visibleDepth(3, sidebarWidth: 188) == 3)
    #expect(SidebarTreeGuide.visibleDepth(6, sidebarWidth: 236) == 6)
    for width in stride(from: CGFloat(188), through: 360, by: 1) {
        for depth in [0, 1, 2, 3, 4, 6, 8, 14, 40] {
            let visible = SidebarTreeGuide.visibleDepth(depth, sidebarWidth: width)
            let row = width - 2 * SidebarMetrics.horizontalInset - CGFloat(visible) * SidebarMetrics.treeIndent
            #expect(visible <= depth)
            #expect(row - SidebarMetrics.folderChromeWidth >= 32)
        }
    }
}

@Test func sidebarTreeGuideContinuesThroughLevelsSharingTheLastColumn() {
    let guide = SidebarTreeGuide(ancestors: [.faint, .active, .none])
    #expect(guide.continuation(at: 2, childRail: .none) == .active)
    #expect(guide.continuation(at: 3, childRail: .faint) == .faint)
    #expect(guide.continuation(at: 3, childRail: .active) == .active)
    #expect(guide.continuation(at: 3, childRail: .none) == .none)
    #expect(guide.continuation(at: 4, childRail: .none) == .none)
}

// Exercise the actual nested lazy stacks and ScrollViewProxy, not just a route model.
@Test @MainActor func sidebarLazilyRevealsLastAndDeepRowsAfterCollapseAndReload() async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxSidebarLazy-\(UUID())").standardizedFileURL
    let suite = "LightboxSidebarLazy-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: work) }
    for index in 0..<449 {
        try FileManager.default.createDirectory(at: work.appendingPathComponent(String(format: "%03d", index)), withIntermediateDirectories: true)
    }
    let lastFolder = work.appendingPathComponent("448")
    let deepFolder = lastFolder.appendingPathComponent("第一层/第二层/目标")
    try FileManager.default.createDirectory(at: deepFolder, withIntermediateDirectories: true)
    let source = LibrarySource(id: "sidebar-lazy", name: "Sidebar", rootURL: work, kind: .external)
    let tab = LightboxTab(source: source, folderURL: work)
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = AppState(indexDatabaseURL: work.appendingPathComponent("index.sqlite"), libraryDefaults: defaults,
        sidebarDestinationLoader: { _ in .init(locations: [], volumes: [.init(url: work, displayName: "Fixture")]) })
    let navigation = state.sidebarNavigation
    // A fixture root still appears under Volumes, independently of user settings.
    let originalLocations = LightboxSettingsStore.loadSidebarVisibleLocationIDs()
    defer { LightboxSettingsStore.saveSidebarVisibleLocationIDs(originalLocations) }
    state.sidebarVisibleLocationIDs.insert(.volumes)
    navigation.expandedPaths.insert(work.path)
    let originalCollapsed = LightboxSettingsStore.loadSidebarCollapsed()
    defer { LightboxSettingsStore.saveSidebarCollapsed(originalCollapsed) }
    state.sidebarCollapsed = false
    let host = NSHostingView(rootView: ResidentSidebarHost(appState: state)
        .frame(width: state.sidebarWidth + 10).frame(maxHeight: .infinity))
    let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 300, height: 600),
        styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    func wait(_ condition: () -> Bool) async throws {
        await waitWhile {
            host.layoutSubtreeIfNeeded()
            return !condition()
        }
        try #require(condition())
    }
    try await wait { state.libraryLoadingStatus == nil && navigation.availableRows.count > 2 }
    #expect(navigation.availableRows.count < 80)
    let last = SidebarTreeRowID(root: work.path, path: lastFolder.path)
    #expect(!navigation.availableRows.contains(last))
    navigation.pendingReveal = last
    try await wait { navigation.pendingReveal == nil && navigation.availableRows.contains(last) }
    #expect(navigation.availableRows.count < 80)
    let plan = try #require(SidebarTreeRevealPlan(folder: deepFolder, roots: [work], showsHiddenItems: false))
    navigation.expandedPaths.formUnion(plan.ancestors)
    navigation.pendingReveal = plan.row
    try await wait { navigation.pendingReveal == nil && navigation.availableRows.contains(plan.row) }
    #expect(navigation.availableRows.count < 80)
    navigation.expandedPaths.removeAll()
    try await wait { navigation.availableRows.count == 1 }
    navigation.expandedPaths.formUnion(plan.ancestors)
    navigation.pendingReveal = plan.row
    try await wait { navigation.pendingReveal == nil && navigation.availableRows.contains(plan.row) }
    // Re-reading a subtree must not leave an impossible reveal waiting forever.
    navigation.expandedPaths.removeAll()
    try await wait { navigation.availableRows.count == 1 }
    try FileManager.default.removeItem(at: deepFolder)
    navigation.expandedPaths.formUnion(plan.ancestors)
    navigation.pendingReveal = plan.row
    try await wait { navigation.pendingReveal == nil }
    #expect(!navigation.availableRows.contains(plan.row))
}
