import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test @MainActor func thumbnailScalingPublishesOneCompleteTabSnapshot() throws {
    let defaults = try #require(LightboxTestUserDefaults())
    let state = makeTestAppState(libraryDefaults: defaults)
    var snapshots: [LightboxTab] = []
    let subscription = state.tabSession.$tabs.dropFirst().sink { tabs in
        if let tab = tabs.first(where: { $0.id == state.activeTabID }) { snapshots.append(tab) }
    }
    state.thumbnailWidth = 248
    #expect(snapshots.count == 1)
    #expect(snapshots.first?.thumbnailWidth == 248)
    #expect(snapshots.first?.layoutMode == state.galleryLayoutMode)
    state.thumbnailWidth = 248
    #expect(snapshots.count == 1)
    state.newTab() // Flush the final scale value before leaving the active tab.
    let saved = try #require(LightboxTabStore.load(sources: state.sources, defaults: defaults))
    #expect(saved.tabs.first?.thumbnailWidth == 248)
    withExtendedLifetime(subscription) {}
}

// Pinning the folder being browsed keeps the folder, search, selection,
// focus and scroll position as they are.
@Test @MainActor func pinCurrentFolderPreservesBrowsingContext() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxPin-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data([1]).write(to: folder.appendingPathComponent("keep.jpg"))
    let state = makeTestAppState()
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    state.openSidebarFolder(folder)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.assets.count == 1 })
    // A real, matching image: selections of images that are not shown are
    // dropped once loading or searching settles.
    state.searchText = "keep"
    #expect(await waitForLightboxState { state.searchStatus?.isSearching == false && state.activeAssets.count == 1 })
    let image = try #require(state.activeAssets.first).id
    state.selectedAssetIDs = [image]
    state.galleryKeyboardFocusID = image
    let source = state.selectedSourceID
    let scroll = state.scrollRestoreGeneration
    state.pinCurrentPath()
    #expect(await waitForLightboxState { state.isFolderPinned(folder) })
    #expect(state.currentFolderURL == folder)
    #expect(state.selectedSourceID == source)
    #expect(state.searchText == "keep")
    #expect(state.selectedAssetIDs == [image])
    #expect(state.galleryKeyboardFocusID == image)
    #expect(state.scrollRestoreGeneration == scroll)
}

// A tab row pins the folder it shows, active or not, and only folders.
@Test @MainActor func tabRowPinsTheFolderItShows() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTabPin-\(UUID().uuidString)", isDirectory: true)
    let first = root.appendingPathComponent("first", isDirectory: true)
    let second = root.appendingPathComponent("second", isDirectory: true)
    for folder in [first, second] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    defer { try? FileManager.default.removeItem(at: root) }
    let state = makeTestAppState()
    state.openSidebarFolder(first)
    let firstTab = state.activeTabID
    state.openSidebarFolderInNewTab(second)
    #expect(state.tabs.count == 2)

    for (id, folder) in [(firstTab, first), (state.tabs[1].id, second)] {
        state.toggleTabFolderPin(id)
        #expect(await waitForLightboxState { state.isFolderPinned(folder) })
    }
    #expect(state.pinnedSidebarSources.count == 2)
    state.toggleTabFolderPin(firstTab)
    #expect(!state.isFolderPinned(first) && state.isFolderPinned(second))
    #expect(state.tabs.count == 2)

    state.newTab()
    let startPage = try #require(state.tabs.first { $0.isStartPage })
    #expect(!state.canPinTabFolder(startPage))
    var trash = state.tabs[0]
    trash.filter = .trash
    #expect(!state.canPinTabFolder(trash))
}

@Test @MainActor func duplicateInactiveTabPreservesItsBrowsingState() {
    let state = makeTestAppState()
    let originalID = state.activeTabID
    state.searchText = "original search"
    state.thumbnailWidth = 250
    state.selectedAssetIDs = ["test-selection"]
    state.selectedAssetID = "test-selection"
    state.newTab()
    let previousActiveID = state.activeTabID
    state.searchText = "other search"

    state.duplicateTab(originalID)

    #expect(state.tabs.count == 3)
    #expect(state.tabs[0].id == originalID)
    #expect(state.tabs[1].id == state.activeTabID)
    #expect(state.tabs[2].id == previousActiveID)
    #expect(state.searchText == "original search")
    #expect(state.thumbnailWidth == 250)
    #expect(state.selectedAssetIDs.isEmpty)
    #expect(state.tabs[0].selectedAssetIDs == ["test-selection"])
}

@Test @MainActor func closeOtherTabsKeepsInactiveTargetAndPersistsSession() {
    let defaults = LightboxTestUserDefaults()!
    let state = makeTestAppState(libraryDefaults: defaults)
    let targetID = state.activeTabID
    state.searchText = "kept search"
    state.newTab()
    state.newTab()

    state.closeOtherTabs(keeping: targetID)

    #expect(state.tabs.map(\.id) == [targetID])
    #expect(state.activeTabID == targetID)
    #expect(state.searchText == "kept search")
    let restored = LightboxTabStore.load(sources: state.sources, defaults: defaults)
    #expect(restored?.tabs.map(\.id) == [targetID])
    #expect(restored?.activeTabID == targetID)
    state.closeOtherTabs(keeping: UUID())
    #expect(state.tabs.map(\.id) == [targetID])
}

@Test @MainActor func closeFollowingTabsPreservesEarlierActiveTabAndOrder() {
    let state = makeTestAppState()
    let firstID = state.activeTabID
    state.newTab()
    let targetID = state.activeTabID
    state.newTab()
    #expect(state.canCloseTabsAfter(targetID))
    state.closeTabsAfter(targetID)
    #expect(state.tabs.map(\.id) == [firstID, targetID])
    #expect(state.activeTabID == targetID)
    #expect(!state.canCloseTabsAfter(targetID))

    state.newTab()
    state.selectTab(firstID)
    state.searchText = "active search"
    state.closeTabsAfter(targetID)
    #expect(state.tabs.map(\.id) == [firstID, targetID])
    #expect(state.activeTabID == firstID)
    #expect(state.searchText == "active search")
}

@Test func tabStoreRestoresOrderHistoryAndViewStateWithoutSelection() async throws {
    let defaults = try #require(LightboxTestUserDefaults())
    let source = LibrarySource(
        id: "tab-source",
        name: "Catalog",
        rootURL: URL(fileURLWithPath: "/tmp/catalog", isDirectory: true),
        kind: .external
    )
    let firstID = UUID()
    let secondID = UUID()
    let first = LightboxTab(
        id: firstID,
        source: source,
        folderURL: source.rootURL.appendingPathComponent("First", isDirectory: true),
        backHistory: [LightboxTabLocation(source: source, folderURL: source.rootURL, filter: .all)],
        searchText: "rose",
        filter: .tag("Red"),
        sortField: .fileName,
        sortDirection: .ascending,
        layoutMode: .recursive,
        thumbnailWidth: 248,
        selectedAssetIDs: ["selected"],
        selectedAssetID: "selected",
        scrollAnchorAssetID: "anchor"
    )
    let second = LightboxTab(
        id: secondID,
        source: source,
        folderURL: source.rootURL.appendingPathComponent("Second", isDirectory: true),
        isStartPage: true,
        backHistory: [LightboxTabLocation(source: source, folderURL: source.rootURL, filter: .all, isStartPage: true)]
    )

    LightboxTabStore.save(tabs: [first, second], activeTabID: secondID, defaults: defaults)
    let restored = try #require(LightboxTabStore.load(sources: [source], defaults: defaults))

    #expect(restored.tabs.map(\.id) == [firstID, secondID])
    #expect(restored.activeTabID == secondID)
    #expect(restored.tabs[1].isStartPage)
    #expect(restored.tabs[1].backHistory.first?.isStartPage == true)
    #expect(restored.tabs[0].backHistory.count == 1)
    #expect(restored.tabs[0].searchText == "rose")
    #expect(restored.tabs[0].filter == .tag("Red"))
    #expect(restored.tabs[0].sortField == .fileName)
    #expect(restored.tabs[0].sortDirection == .ascending)
    #expect(restored.tabs[0].layoutMode == .recursive)
    #expect(restored.tabs[0].thumbnailWidth == 248)
    #expect(restored.tabs[0].scrollAnchorAssetID == "anchor")
    #expect(restored.tabs[0].selectedAssetIDs.isEmpty)
    #expect(restored.tabs[0].selectedAssetID == nil)
    #expect(restored.tabs[0].preservesUnavailableFolder)
}

@MainActor
@Test func scrollingDoesNotPublishTabsAndPreservesAnchor() async throws {
    let defaults = LightboxTestUserDefaults()!
    let state = makeTestAppState(libraryDefaults: defaults)
    state.newTab()
    let originalTabID = state.activeTabID
    var updates = 0
    let subscription = state.tabSession.$tabs.dropFirst().sink { _ in updates += 1 }
    for index in 0..<100 {
        state.updateActiveTabScrollAnchor("scroll-\(index)")
    }
    #expect(updates == 0)
    #expect(state.activeTabScrollAnchorAssetID == "scroll-99")
    subscription.cancel()

    #expect(await waitForLightboxState {
        LightboxTabStore.load(sources: state.sources, defaults: defaults)?
            .tabs.first(where: { $0.id == originalTabID })?.scrollAnchorAssetID == "scroll-99"
    })
    state.newTab()
    state.selectTab(originalTabID)
    #expect(state.activeTabScrollAnchorAssetID == "scroll-99")
    state.updateActiveTabScrollAnchor(nil)
    #expect(await waitForLightboxState {
        LightboxTabStore.load(sources: state.sources, defaults: defaults)?
            .tabs.first(where: { $0.id == originalTabID })?.scrollAnchorAssetID == nil
    })
}

@MainActor
@Test func newTabStartsIndependentlyAndRestoresPreviousSelection() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTabSelectionTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("a".utf8).write(to: root.appendingPathComponent("a.jpg"))
    try Data("b".utf8).write(to: root.appendingPathComponent("b.jpg"))
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let appState = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState { appState.assets.count == 2 && appState.libraryLoadingStatus == nil })
    let first = try #require(appState.assets.first { $0.originalName == "a.jpg" })
    let second = try #require(appState.assets.first { $0.originalName == "b.jpg" })
    appState.searchText = "a"
    appState.selectedFilter = .tag("Red")
    appState.sortField = .fileName
    appState.sortDirection = .ascending
    appState.galleryLayoutMode = .recursive
    appState.thumbnailWidth = 252
    appState.replaceSelection(with: [first.id])
    let originalTabID = appState.activeTabID

    appState.newTab()

    #expect(appState.tabs.count == 2)
    #expect(appState.activeTabID != originalTabID)
    #expect(appState.searchText.isEmpty)
    #expect(appState.selectedAssetIDs.isEmpty)
    #expect(appState.isShowingStartPage)
    #expect(appState.assets.isEmpty)
    #expect(appState.libraryLoadingStatus == nil)
    #expect(!appState.canReceiveFileDrop(on: appState.activeTabID))
    #expect(appState.selectedFilter == .all)
    #expect(appState.sortField == .fileName)
    #expect(appState.sortDirection == .ascending)
    #expect(appState.galleryLayoutMode == .recursive)
    #expect(appState.thumbnailWidth == 252)

    appState.openSidebarFolder(root)
    #expect(!appState.isShowingStartPage)
    #expect(await waitForLightboxState { appState.assets.count == 2 && appState.libraryLoadingStatus == nil })
    appState.replaceSelection(with: [second.id])
    let duplicatedTabID = appState.activeTabID
    appState.selectTab(originalTabID)
    #expect(appState.searchText == "a")
    #expect(appState.selectedAssetIDs == [first.id])

    appState.selectTab(duplicatedTabID)
    #expect(appState.searchText.isEmpty)
    #expect(appState.selectedAssetIDs == [second.id])
    appState.goBack()
    #expect(appState.isShowingStartPage)
    appState.goForward()
    #expect(!appState.isShowingStartPage)
    #expect(appState.currentFolderURL == root.standardizedFileURL)
}

@MainActor
@Test func startPageSurvivesSessionRestoreWithoutLoadingPlaceholderFolder() throws {
    let defaults = try #require(LightboxTestUserDefaults())
    let state = makeTestAppState(libraryDefaults: defaults)
    state.newTab()
    state.galleryLayoutMode = .recursive
    state.searchText = "saved query"
    state.thumbnailWidth = 248
    let id = state.activeTabID
    LightboxTabStore.save(tabs: state.tabs, activeTabID: id, defaults: defaults)
    let restored = makeTestAppState(libraryDefaults: defaults)
    #expect(restored.activeTabID == id)
    #expect(restored.isShowingStartPage)
    #expect(restored.assets.isEmpty)
    #expect(restored.libraryLoadingStatus == nil)
    #expect(restored.galleryLayoutMode == .recursive)
    #expect(restored.searchText == "saved query")
    #expect(restored.thumbnailWidth == 248)
    #expect(restored.tabs.first(where: { $0.id == id })?.thumbnailWidth == 248)
    #expect(!restored.canOpenParentFolder)
    #expect(!restored.canPinCurrentPath)
    #expect(!restored.canReceiveFileDrop(on: id))
}

@MainActor
@Test func switchingTabsPreservesRecursiveSearchSelectionUntilResultsReturn() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTabSearchSelectionTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Child", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try Data("image".utf8).write(to: child.appendingPathComponent("needle.jpg"))
    defer { try? FileManager.default.removeItem(at: root) }

    let appState = makeTestAppState()
    appState.galleryLayoutMode = .recursive
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    appState.searchText = "needle"
    #expect(await waitForLightboxState {
        appState.activeAssets.contains(where: { $0.originalName == "needle.jpg" })
    })
    let asset = try #require(appState.activeAssets.first { $0.originalName == "needle.jpg" })
    appState.select(asset)
    let searchTabID = appState.activeTabID

    appState.newTab()
    appState.selectTab(searchTabID)

    #expect(await waitForLightboxState {
        appState.activeAssets.contains(where: { $0.id == asset.id })
    })
    #expect(appState.selectedAssetIDs == [asset.id])
    #expect(appState.selectedAssetID == asset.id)
}

@MainActor
@Test func folderSortPersistsAcrossNavigationTabsAndRestart() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFolderSort-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Child", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = LightboxTestUserDefaults()!
    let state = makeTestAppState(libraryDefaults: defaults)
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.sortField = .fileName
    state.sortDirection = .ascending
    state.openSidebarFolder(child)
    #expect(state.sortField == .time)
    #expect(state.sortDirection == .descending)
    state.sortField = .size
    state.goBack()
    #expect(state.currentFolderURL == root.standardizedFileURL)
    #expect(state.sortField == .fileName)
    #expect(state.sortDirection == .ascending)
    state.goForward()
    #expect(state.sortField == .size)
    #expect(state.sortDirection == .descending)

    let firstTab = state.activeTabID
    state.openSidebarFolderInNewTab(child)
    #expect(state.sortField == .size)
    state.sortField = .type
    state.sortDirection = .ascending
    state.selectTab(firstTab)
    #expect(state.sortField == .type)
    #expect(state.sortDirection == .ascending)

    let restored = makeTestAppState(libraryDefaults: defaults)
    restored.openSidebarFolder(root)
    #expect(restored.sortField == .fileName)
    #expect(restored.sortDirection == .ascending)
    restored.openSidebarFolder(child)
    #expect(restored.sortField == .type)
    #expect(restored.sortDirection == .ascending)

    let unconfigured = root.appendingPathComponent("Unconfigured", isDirectory: true)
    try FileManager.default.createDirectory(at: unconfigured, withIntermediateDirectories: true)
    restored.openSidebarFolderInNewTab(unconfigured)
    #expect(restored.sortField == .time)
    #expect(restored.sortDirection == .descending)
}

@Test(arguments: [GalleryLayoutMode.masonry, .recursive])
@MainActor func folderAndHistoryNavigationClearOldSnapshotAndRestoreDestinationSort(mode: GalleryLayoutMode) async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxNavigationSnapshot-\(UUID())")
    let first = work.appendingPathComponent("A")
    let second = work.appendingPathComponent("B")
    let nested = first.appendingPathComponent("Child")
    for folder in [first, second, nested] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = folder.appendingPathComponent("needle.jpg")
        try Data().write(to: image)
        #expect(FinderTagStore.setColorTags(["Red"], for: image))
    }
    defer { try? FileManager.default.removeItem(at: work) }
    let defaults = LightboxTestUserDefaults()!
    let state = makeTestAppState(libraryDefaults: defaults, searchDimensionProbe: { _ in CGSize(width: 40, height: 60) })
    let source = LibrarySource.favorites(rootURL: work)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.folderEntries.count == 2 })
    state.openSidebarFolder(first)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.assets.count == 1 })
    state.galleryLayoutMode = mode
    state.searchText = "needle"
    // Recursive results load Finder tags in the background; filter by tag
    // only once they are in.
    #expect(await waitForLightboxState { state.searchStatus?.isSearching == false
        && state.searchStatus?.isLoadingMetadata == false
        && !state.activeAssets.isEmpty && state.activeAssets.allSatisfy { $0.tags.contains("Red") } })
    state.selectedFilter = .tag("Red")
    #expect(!state.activeAssets.isEmpty)
    state.sortField = .fileName
    state.sortDirection = .ascending
    state.replaceSelection(with: [try #require(state.activeAssets.first).id])
    state.galleryKeyboardFocusID = state.activeAssets.first?.id
    defaults.set(["field": GallerySortField.size.rawValue, "direction": GallerySortDirection.descending.rawValue],
        forKey: "Lightbox.folderSort.v1.folder:" + second.standardizedFileURL.path)

    state.openParentFolder()
    #expect(state.currentFolderURL == work.standardizedFileURL)
    #expect(state.assets.isEmpty && state.folderEntries.isEmpty && state.searchAssetGroups.isEmpty)
    #expect(state.activeAssets.isEmpty && state.activeFolderEntries.isEmpty)
    #expect(state.searchText.isEmpty && state.selectedFilter == .all && state.selectedAssetIDs.isEmpty)
    #expect(state.galleryKeyboardFocusID == nil)
    state.goBack()
    #expect(state.currentFolderURL == first.standardizedFileURL)
    #expect(state.assets.isEmpty && state.activeAssets.isEmpty && state.folderEntries.isEmpty)
    #expect(state.sortField == .fileName && state.sortDirection == .ascending)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && !state.activeAssets.isEmpty
        && state.searchStatus?.isSearching != true && state.searchStatus?.isLoadingMetadata != true })
    state.openSidebarFolder(second)
    #expect(state.assets.isEmpty && state.activeAssets.isEmpty && state.folderEntries.isEmpty)
    #expect(state.sortField == .size && state.sortDirection == .descending)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.activeAssets.count == 1
        && state.searchStatus?.isSearching != true && state.searchStatus?.isLoadingMetadata != true })
    #expect(state.activeAssets.allSatisfy { $0.sourceURL?.deletingLastPathComponent().standardizedFileURL == second.standardizedFileURL })
    state.newTab()
}

@MainActor
@Test func tabHistoryNavigatesBackAndForwardAcrossFolders() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTabHistoryTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Child", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let source = LibrarySource.favorites(rootURL: root)
    let appState = makeTestAppState()
    appState.sources = [source]
    appState.chooseSource(source.id)
    appState.openFolder(LibraryFolderEntry(sourceID: source.id, url: child, rootURL: root))
    #expect(appState.currentFolderURL == child.standardizedFileURL)
    #expect(appState.canGoBack)

    appState.goBack()
    #expect(appState.currentFolderURL == root.standardizedFileURL)
    #expect(appState.canGoForward)

    appState.goForward()
    #expect(appState.currentFolderURL == child.standardizedFileURL)
}

@MainActor
@Test func closingActiveTabChoosesRightNeighborAndLastTabResets() async throws {
    let appState = makeTestAppState()
    let firstID = appState.activeTabID
    appState.newTab()
    let secondID = appState.activeTabID
    appState.newTab()
    let thirdID = appState.activeTabID

    appState.selectTab(secondID)
    appState.closeActiveTab()

    #expect(appState.tabs.map(\.id) == [firstID, thirdID])
    #expect(appState.activeTabID == thirdID)

    appState.closeTab(firstID)
    appState.closeActiveTab()

    #expect(appState.tabs.count == 1)
    #expect(appState.activeTabID != thirdID)
    #expect(appState.currentFolderURL == LibrarySource.defaultStartupSource().rootURL)
}

@MainActor
@Test func restoredMissingTabFolderIsRetainedWithoutRecreation() async throws {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxMissingTabRestoreTests-\(UUID().uuidString)", isDirectory: true)
    let root = container.appendingPathComponent("Source", isDirectory: true)
    let missing = root.appendingPathComponent("Missing", isDirectory: true)
    let defaults = try #require(LightboxTestUserDefaults())
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: container)
    }

    let source = LibrarySource.favorites(rootURL: root)
    let tab = LightboxTab(source: source, folderURL: missing)
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)

    let appState = makeTestAppState(libraryDefaults: defaults)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    #expect(appState.currentFolderURL == missing.standardizedFileURL)
    #expect(!FileManager.default.fileExists(atPath: missing.path))
}

@MainActor
@Test func largeTabRestoresImmediatelyAcrossRapidRepeatedSwitches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTabCache-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let state = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    state.assets = (0..<10_000).map { index in
        previewRouteAsset(id: "large-\(index)", name: "\(index).jpg", addedAt: Double(index),
            sourceURL: root.appendingPathComponent("\(index).jpg"))
    }
    let expectedIDs = state.activeAssetIDList
    let libraryTab = state.activeTabID
    state.updateActiveTabScrollAnchor(expectedIDs[5_000])
    state.newTab()
    let emptyTab = state.activeTabID
    var milliseconds: [Double] = []
    for _ in 0..<3 {
        let start = Date()
        state.selectTab(libraryTab)
        milliseconds.append(Date().timeIntervalSince(start) * 1_000)
        // No await: content must exist before any disk or scan task can finish.
        #expect(state.activeAssetIDList == expectedIDs)
        #expect(state.activeTabScrollAnchorAssetID == expectedIDs[5_000])
        state.selectTab(emptyTab)
        #expect(state.activeAssets.isEmpty)
    }
    print("10k tab restore main-actor milliseconds: \(milliseconds)")
}

@Test @MainActor func nativeTabReorderKeepsActiveSelection() {
    let appState = makeTestAppState()
    appState.newTab()
    appState.newTab()
    let initial = appState.tabs.map(\.id)
    let active = appState.activeTabID
    appState.reorderTabs([initial[0]], before: nil)
    #expect(appState.tabs.map(\.id) == Array(initial.dropFirst()) + [initial[0]])
    #expect(appState.activeTabID == active)
}
