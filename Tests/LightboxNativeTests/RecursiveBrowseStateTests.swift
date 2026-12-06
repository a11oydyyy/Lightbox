import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@MainActor
@Test func recursiveBrowseScopeSearchAndCancellationStayConsistent() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxRecursiveState-\(UUID().uuidString)")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data().write(to: root.appendingPathComponent("cover.jpg"))
    try Data().write(to: child.appendingPathComponent("nested.jpg"))
    let state = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.assets.count == 1 && state.libraryLoadingStatus == nil })
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState { state.activeAssets.count == 2 && state.searchStatus?.isSearching == false })
    #expect(state.searchAssetGroups.count == 2)
    state.searchText = "nested"
    #expect(await waitForLightboxState { state.activeAssets.map(\.originalName) == ["nested.jpg"] && state.searchStatus?.isSearching == false })
    state.galleryLayoutMode = .masonry
    #expect(await waitForLightboxState { state.activeAssets.isEmpty && state.searchStatus?.isSearching == false })
    state.searchText = ""
    state.galleryLayoutMode = .recursive
    state.galleryLayoutMode = .masonry
    try await Task.sleep(for: .milliseconds(500))
    #expect(state.activeAssets.map(\.originalName) == ["cover.jpg"])
    #expect(state.searchStatus == nil)
}

@MainActor
@Test func recursiveGroupsAndVisibleIDsUpdateWithResults() {
    let state = makeTestAppState()
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxGroupedResults-\(UUID().uuidString)")
    let first = previewRouteAsset(
        id: "first", name: "first.jpg", addedAt: 1,
        sourceURL: root.appendingPathComponent("A/first.jpg")
    )
    let second = previewRouteAsset(
        id: "second", name: "second.jpg", addedAt: 2,
        sourceURL: root.appendingPathComponent("B/second.jpg")
    )

    // The groups subfolder and search results show (worked out only there).
    func groups() -> [SearchAssetGroup] { state.makeSearchAssetGroups(for: state.activeAssets) }
    state.assets = [first, second]
    #expect(groups().count == 2)
    #expect(state.activeAssetIDs == Set(["first", "second"]))
    #expect(Set(state.activeAssetIDList) == state.activeAssetIDs)

    state.assets = [second]
    #expect(groups().map(\.id) == [root.appendingPathComponent("B").path])
    #expect(state.activeAssetIDs == ["second"])
    #expect(state.activeAssetIDList == ["second"])
}

@MainActor
@Test func recursiveTabKeepsCachedResultsWhileRefreshingExternalChanges() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxRecursiveTab-\(UUID())")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let removed = child.appendingPathComponent("old.jpg")
    try Data().write(to: removed)
    try Data().write(to: root.appendingPathComponent("cover.jpg"))
    let state = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState { state.activeAssets.count == 2 && state.searchStatus?.isSearching == false })
    let libraryTab = state.activeTabID
    let oldIDs = state.activeAssetIDList
    state.newTab()
    try FileManager.default.removeItem(at: removed)
    try Data().write(to: child.appendingPathComponent("new.jpg"))
    state.selectTab(libraryTab)
    #expect(state.activeAssetIDList == oldIDs)
    #expect(state.searchAssetGroups.count == 2)
    // Revalidation must not blank the restored grid before publishing its replacement.
    var sawEmptyGrid = false
    #expect(await waitForLightboxState {
        sawEmptyGrid = sawEmptyGrid || state.activeAssets.isEmpty
        return Set(state.activeAssets.map(\.originalName)) == ["cover.jpg", "new.jpg"]
            && state.searchStatus?.isSearching == false
    })
    #expect(!sawEmptyGrid)
    state.newTab()
}

@MainActor
@Test func deletingRecursiveSearchResultKeepsCachedIDsAndKeyboardNavigationInSync() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxDeletedSearch-\(UUID())")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for index in 0..<3 { try Data().write(to: child.appendingPathComponent("image-\(index).jpg")) }
    let state = makeTestAppState(systemTrashMover: { _ in true })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState { state.activeAssets.count == 3 && state.searchStatus?.isSearching == false })
    let deleted = try #require(state.activeAssets.first)
    let remainingIDs = state.activeAssetIDList.filter { $0 != deleted.id }
    state.markDeleted(deleted)
    #expect(await waitForLightboxState { state.activeAssets.count == 2 })
    try #require(state.activeAssetIDList == remainingIDs)
    #expect(state.activeAssetIDs == Set(remainingIDs))
    #expect(state.searchAssetGroups.flatMap(\.assets).map(\.id) == remainingIDs)
    state.handleGalleryKey(124, modifiers: [], from: remainingIDs[0])
    #expect(state.selectedAssetIDs == [remainingIDs[1]])
    #expect(state.galleryKeyboardFocusID == remainingIDs[1])
}

@MainActor
@Test func recursiveGalleryAppearsWhileDimensionReaderIsBlocked() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxDeferred-\(UUID())")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: child.appendingPathComponent("portrait.jpg"))
    let readerGate = DispatchSemaphore(value: 0)
    defer { readerGate.signal() }
    let state = makeTestAppState(searchDimensionProbe: { _ in
        _ = readerGate.wait(timeout: .now() + 10)
        return CGSize(width: 40, height: 60)
    })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState {
        state.activeAssets.count == 1 && state.searchStatus?.isSearching == false
    })
    let pending = try #require(state.activeAssets.first)
    #expect(!pending.metadataLoaded && pending.width == 1 && pending.height == 1)
    readerGate.signal()
    #expect(await waitForLightboxState { state.activeAssets.first?.metadataLoaded == true })
    #expect(state.activeAssets.first?.width == 40 && state.activeAssets.first?.height == 60)
    state.galleryLayoutMode = .masonry
}

@MainActor
@Test func cancelledDimensionReaderCannotOverwriteNewFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxCancelReader-\(UUID())")
    let first = root.appendingPathComponent("first/child")
    let second = root.appendingPathComponent("second/child")
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try Data([1]).write(to: first.appendingPathComponent("old.jpg"))
    try Data([1]).write(to: second.appendingPathComponent("new.jpg"))
    let readerStarted = DispatchSemaphore(value: 0)
    let readerGate = DispatchSemaphore(value: 0)
    defer { readerGate.signal() }
    let state = makeTestAppState(searchDimensionProbe: { url in
        if url.lastPathComponent == "old.jpg" {
            readerStarted.signal()
            _ = readerGate.wait(timeout: .now() + 10)
        }
        return CGSize(width: 40, height: 60)
    })
    let source = LibrarySource.favorites(rootURL: root.appendingPathComponent("first"))
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState { readerStarted.wait(timeout: .now()) == .success })
    #expect(await state.openFolderPath(root.appendingPathComponent("second").path) == .opened)
    #expect(await waitForLightboxState { state.activeAssets.map(\.originalName) == ["new.jpg"] })
    readerGate.signal()
    try await Task.sleep(for: .milliseconds(400))
    #expect(state.activeAssets.map(\.originalName) == ["new.jpg"])
    #expect(state.searchStatus?.isSearching == false)
    state.galleryLayoutMode = .masonry
}

@MainActor
@Test func recursiveMetadataKeepsGroupIdentityAndNavigationOrder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxGroupMetadata-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["first", "second"] {
        let folder = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for index in 0..<3 { try Data([1]).write(to: folder.appendingPathComponent("\(name)-\(index).jpg")) }
    }
    let readerGate = DispatchSemaphore(value: 0)
    defer { readerGate.signal() }
    let state = makeTestAppState(searchDimensionProbe: { _ in
        _ = readerGate.wait(timeout: .now() + 5)
        readerGate.signal()
        return CGSize(width: 40, height: 60)
    })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState { state.activeAssets.count == 6 && state.searchStatus?.metadataTotal == 6 })
    let ids = state.activeAssetIDList
    let groups = state.searchAssetGroups
    let revision = state.activeAssetsRevision
    #expect(groups.count == 2)
    readerGate.signal()
    #expect(await waitForLightboxState { state.searchStatus?.metadataProcessed == 6 })
    #expect(state.activeAssetIDList == ids)
    #expect(state.activeAssetIDs == Set(ids))
    #expect(state.activeAssetsRevision > revision)
    #expect(state.searchAssetGroups.map(\.id) == groups.map(\.id))
    #expect(state.searchAssetGroups.map(\.title) == groups.map(\.title))
    #expect(state.searchAssetGroups.map { $0.assets.map(\.id) } == groups.map { $0.assets.map(\.id) })
    #expect(state.searchAssetGroups.flatMap(\.assets) == state.activeAssets)
    #expect(state.activeAssets.allSatisfy { $0.metadataLoaded && $0.width == 40 && $0.height == 60 })
    state.openParentFolder()
    #expect(state.currentFolderURL == root.deletingLastPathComponent())
    state.galleryLayoutMode = .masonry
    state.newTab()
}

@MainActor
@Test func recursiveSearchFiltersCompletedSnapshotAndRefreshFindsNewImages() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxSearchReuse-\(UUID())")
    let child = root.appendingPathComponent("nested/folder-match")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["alpha.jpg", "beta.jpg"] { try Data([1]).write(to: child.appendingPathComponent(name)) }
    let state = makeTestAppState(searchDimensionProbe: { _ in CGSize(width: 20, height: 30) })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState {
        state.activeAssets.count == 2 && state.searchStatus?.isSearching == false
    })
    for term in ["alpha", "beta", "alpha", "missing"] {
        state.searchText = term
        #expect(state.searchStatus?.isSearching == false)
        #expect(state.activeAssets.map(\.originalName) == (term == "missing" ? [] : ["\(term).jpg"]))
    }
    state.searchText = "folder-match"
    #expect(state.activeFolderEntries.map(\.name) == ["folder-match"])
    state.searchText = "missing"
    #expect(state.activeFolderEntries.isEmpty)
    state.searchText = ""
    #expect(state.activeAssets.count == 2)
    #expect(state.searchStatus?.discoveredCount == 2)
    try Data([2]).write(to: child.appendingPathComponent("gamma.jpg"))
    state.refreshLibrary(preservingVisibleSnapshot: true)
    #expect(await waitForLightboxState {
        state.activeAssets.count == 3 && state.searchStatus?.isSearching == false
    })
    state.searchText = "gamma"
    #expect(state.activeAssets.map(\.originalName) == ["gamma.jpg"])
    #expect(state.searchStatus?.isSearching == false)
    state.galleryLayoutMode = .masonry
}

@MainActor
@Test func recursiveRefreshKeepsKnownDimensionsButReloadsChangedFilesAndFinderTags() async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxRefreshDimensions-\(UUID())")
    let child = work.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    let unchanged = child.appendingPathComponent("unchanged.jpg")
    let changed = child.appendingPathComponent("changed.jpg")
    for url in [unchanged, changed] { try Data([1]).write(to: url) }
    #expect(FinderTagStore.setColorTags(["Red"], for: unchanged))
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let state = makeTestAppState(searchDimensionProbe: { url in
        if (try? Data(contentsOf: url).count) == 2 {
            _ = gate.wait(timeout: .now() + 5)
            return CGSize(width: 80, height: 90)
        }
        return CGSize(width: 40, height: 60)
    })
    let source = LibrarySource.favorites(rootURL: work)
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    // Between listing and the metadata pass the status briefly reads "not
    // loading"; wait for the metadata itself.
    #expect(await waitForLightboxState { state.activeAssets.count == 2
        && state.searchStatus?.isSearching == false && state.searchStatus?.isLoadingMetadata == false
        && state.activeAssets.allSatisfy(\.metadataLoaded) })
    #expect(state.activeAssets.allSatisfy { $0.metadataLoaded && $0.width == 40 })
    let unchangedID = LightboxAsset.stableID(originalName: "unchanged.jpg", sourceURL: unchanged)
    state.replaceSelection(with: [unchangedID])
    let groupIDs = state.searchAssetGroups.map(\.id)
    #expect(FinderTagStore.setColorTags(["Blue"], for: unchanged))
    try Data([1, 2]).write(to: changed)
    state.refreshLibrary(preservingVisibleSnapshot: true)
    #expect(await waitForLightboxState { state.searchStatus?.isSearching == false
        && state.searchStatus?.metadataTotal == 2 && state.searchStatus?.isLoadingMetadata == true })
    let known = try #require(state.activeAssets.first { $0.id == unchangedID })
    #expect(known.metadataLoaded && known.width == 40 && known.height == 60)
    #expect(state.activeAssets.first { $0.sourceURL == changed }?.metadataLoaded == false)
    #expect(state.selectedAssetIDs.contains(unchangedID) && state.searchAssetGroups.map(\.id) == groupIDs)
    gate.signal()
    // The writes above can start a watcher refresh that cancels this pass; while
    // it scans, isLoadingMetadata already reads false, so wait for the scan too.
    #expect(await waitForLightboxState { state.searchStatus?.isSearching == false
        && state.searchStatus?.isLoadingMetadata == false
        && state.activeAssets.first { $0.sourceURL == changed }?.width == 80 })
    #expect(state.activeAssets.first { $0.id == unchangedID }?.tags == ["Blue"])
    state.newTab()
}

@MainActor
@Test func recursiveSearchChangesKeepMetadataWorkAndTagsSurviveDecodeFailure() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxSearchMetadata-\(UUID())")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = child.appendingPathComponent("tagged.jpg")
    try Data([1]).write(to: image)
    #expect(FinderTagStore.setColorTags(["Red"], for: image))
    let gate = DispatchSemaphore(value: 0)
    defer { gate.signal() }
    let state = makeTestAppState(searchDimensionProbe: { _ in
        _ = gate.wait(timeout: .now() + 10)
        return nil
    })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.galleryLayoutMode = .recursive
    #expect(await waitForLightboxState {
        state.activeAssets.count == 1 && state.searchStatus?.isLoadingMetadata == true
    })
    state.searchText = "missing"
    #expect(state.activeAssets.isEmpty && state.searchStatus?.isSearching == false)
    state.searchText = "tagged"
    #expect(state.activeAssets.count == 1 && state.searchStatus?.isSearching == false)
    gate.signal()
    #expect(await waitForLightboxState { state.searchStatus?.metadataProcessed == 1 })
    #expect(state.searchStatus?.isLoadingMetadata == false)
    #expect(state.activeAssets.first?.tags == ["Red"])
    #expect(state.activeAssets.first?.metadataLoaded == false)
    state.selectedFilter = .tag("Red")
    #expect(state.activeAssets.count == 1)
    state.galleryLayoutMode = .masonry
}

// A plain folder shows no groups, so none are worked out on its rebuilds.
@MainActor
@Test func folderGroupsAreWorkedOutOnlyForGroupedResults() {
    let state = makeTestAppState()
    let root = URL(fileURLWithPath: "/LightboxGroupFixture")
    state.assets = [
        previewRouteAsset(id: "a", name: "a.jpg", addedAt: 1, sourceURL: root.appendingPathComponent("A/a.jpg")),
        previewRouteAsset(id: "b", name: "b.jpg", addedAt: 2, sourceURL: root.appendingPathComponent("B/b.jpg"))
    ]
    #expect(state.activeAssets.count == 2 && state.searchAssetGroups.isEmpty)
    #expect(state.makeSearchAssetGroups(for: state.activeAssets).count == 2)
}

@MainActor
@Test func recursiveGroupTitlesUseClosestCurrentSourceWithoutPrefixCollisions() {
    let state = makeTestAppState()
    let root = URL(fileURLWithPath: "/LightboxTitleFixture/图库")
    let nested = root.appendingPathComponent("人物")
    state.sources = [
        LibrarySource(id: "outer", name: "外层", rootURL: root, kind: .external),
        LibrarySource(id: "nested", name: "人物库", rootURL: nested, kind: .external)
    ]
    state.assets = [
        previewRouteAsset(id: "a", name: "a.jpg", addedAt: 1, sourceURL: root.appendingPathComponent("a.jpg")),
        previewRouteAsset(id: "b", name: "b.jpg", addedAt: 2, sourceURL: nested.appendingPathComponent("b.jpg")),
        previewRouteAsset(id: "c", name: "c.jpg", addedAt: 3, sourceURL: nested.appendingPathComponent("子组/c.jpg")),
        previewRouteAsset(id: "d", name: "d.jpg", addedAt: 4, sourceURL: root.appendingPathComponent("../图库备份/d.jpg"))
    ]
    let titles = Dictionary(uniqueKeysWithValues: state.makeSearchAssetGroups(for: state.activeAssets).map { ($0.id, $0.title) })
    #expect(titles[root.path] == "外层")
    #expect(titles[nested.path] == "人物库")
    #expect(titles[nested.appendingPathComponent("子组").path] == "子组")
    #expect(titles[root.deletingLastPathComponent().appendingPathComponent("图库备份").path] == "图库备份")
    state.sources[1].name = "重命名"
    // Force a new ordering so the existing unchanged-assets fast path does not
    // intentionally skip this rebuild.
    state.toggleSortDirection()
    #expect(state.makeSearchAssetGroups(for: state.activeAssets).first(where: { $0.id == nested.path })?.title == "重命名")
}
