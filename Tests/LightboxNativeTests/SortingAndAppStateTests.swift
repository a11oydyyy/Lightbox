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
@Test func compareTrayMetadataLoadRunsOffMainThread() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("compare-tray.jpg")
    let appState = makeTestAppState(compareTrayAssetLoader: { url, _, palette in
        #expect(!Thread.isMainThread)
        return LightboxAsset(
            originalName: url.lastPathComponent,
            width: 432,
            height: 321,
            tags: ["Red"],
            sourceURL: url,
            addedAt: Date(timeIntervalSince1970: 123),
            fileSize: 42,
            palette: palette
        )
    })

    await appState.addCompareTrayItem(for: url)

    let asset = try #require(appState.compareTrayAssets.first)
    #expect(asset.sourceURL == url)
    #expect(asset.width == 432)
    #expect(asset.tags == ["Red"])
    #expect(asset.fileSize == 42)
}

@Test func gallerySorterSupportsRequestedFields() async throws {
    let older = LightboxAsset(
        originalName: "b.png",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/b.png"),
        addedAt: Date(timeIntervalSince1970: 10),
        fileSize: 200,
        palette: MockPalette.imported[0]
    )
    let newer = LightboxAsset(
        originalName: "a.jpg",
        width: 100,
        height: 100,
        tags: ["Blue"],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/a.jpg"),
        addedAt: Date(timeIntervalSince1970: 20),
        fileSize: 100,
        palette: MockPalette.imported[1]
    )
    let taggedFirst = LightboxAsset(
        originalName: "c.raw",
        width: 100,
        height: 100,
        tags: ["Red"],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/c.raw"),
        addedAt: Date(timeIntervalSince1970: 15),
        fileSize: 300,
        palette: MockPalette.imported[2]
    )
    let assets = [older, newer, taggedFirst]

    #expect(GalleryAssetSorter.sorted(assets, field: .time, direction: .descending).map(\.originalName) == ["a.jpg", "c.raw", "b.png"])
    #expect(GalleryAssetSorter.sorted(assets, field: .size, direction: .ascending).map(\.originalName) == ["a.jpg", "b.png", "c.raw"])
    #expect(GalleryAssetSorter.sorted(assets, field: .tag, direction: .ascending).map(\.originalName) == ["c.raw", "a.jpg", "b.png"])
    #expect(GalleryAssetSorter.sorted(assets, field: .tag, direction: .descending).map(\.originalName) == ["b.png", "a.jpg", "c.raw"])
    #expect(GalleryAssetSorter.sorted(assets, field: .type, direction: .ascending).map(\.originalName) == ["a.jpg", "b.png", "c.raw"])

    let equalTimeAssets = assets.map {
        LightboxAsset(
            originalName: $0.originalName,
            width: $0.width,
            height: $0.height,
            tags: $0.tags,
            sourceURL: $0.sourceURL,
            addedAt: Date(timeIntervalSince1970: 10),
            fileSize: $0.fileSize,
            palette: $0.palette
        )
    }
    #expect(GalleryAssetSorter.sorted(equalTimeAssets, field: .time, direction: .ascending).map(\.originalName) == ["a.jpg", "b.png", "c.raw"])
    #expect(GalleryAssetSorter.sorted(equalTimeAssets, field: .time, direction: .descending).map(\.originalName) == ["c.raw", "b.png", "a.jpg"])
}

@Test func galleryTypeSortPreservesURLPrecedenceFallbackAndNaturalTieBreaks() {
    func asset(_ id: String, _ name: String, _ path: String? = nil) -> LightboxAsset {
        LightboxAsset(id: id, originalName: name, width: 100, height: 100, tags: [],
            sourceURL: path.map { URL(fileURLWithPath: $0) }, addedAt: .distantPast,
            palette: MockPalette.imported[0])
    }
    let items = [
        asset("png-url", "0.jpg", "/tmp/穿搭 素材/图片.png"),
        asset("asset10", "img2.JPG"),
        asset("name10", "img10.jpg", "/tmp/穿搭 素材/图片.JpG"),
        asset("empty", "README"),
        asset("jpeg-fallback", "backup.JPEG", "/tmp/no-extension"),
        asset("asset2", "img2.JPG"),
        asset("jpg-url", "z.png", "/tmp/穿搭 素材/图片.JPG")
    ]
    let ascending = ["empty", "jpeg-fallback", "asset2", "asset10", "name10", "jpg-url", "png-url"]
    #expect(GalleryAssetSorter.sorted(items, field: .type, direction: .ascending).map(\.id) == ascending)
    #expect(GalleryAssetSorter.sorted(items, field: .type, direction: .descending).map(\.id) == ascending.reversed())
    var renamed = items[0]
    renamed.sourceURL = URL(fileURLWithPath: "/tmp/图片.gif")
    #expect(GalleryAssetSorter.sorted([items[1], renamed], field: .type, direction: .ascending).first?.id == "png-url")
}

@MainActor
@Test func appStateRebuildsActiveAssetsWhenSortChanges() async throws {
    let appState = makeTestAppState()
    let older = LightboxAsset(
        originalName: "b.png",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/b.png"),
        addedAt: Date(timeIntervalSince1970: 10),
        fileSize: 200,
        palette: MockPalette.imported[0]
    )
    let newer = LightboxAsset(
        originalName: "a.jpg",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/a.jpg"),
        addedAt: Date(timeIntervalSince1970: 20),
        fileSize: 100,
        palette: MockPalette.imported[1]
    )
    let middle = LightboxAsset(
        originalName: "c.raw",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/c.raw"),
        addedAt: Date(timeIntervalSince1970: 15),
        fileSize: 300,
        palette: MockPalette.imported[2]
    )

    appState.assets = [older, newer, middle]

    #expect(appState.activeAssets.map(\.originalName) == ["a.jpg", "c.raw", "b.png"])

    appState.setSortField(.fileName)
    #expect(appState.activeAssets.map(\.originalName) == ["c.raw", "b.png", "a.jpg"])

    appState.toggleSortDirection()
    #expect(appState.activeAssets.map(\.originalName) == ["a.jpg", "b.png", "c.raw"])
}

@MainActor
@Test func appStateSortsActiveFoldersWhenSortDirectionChanges() async throws {
    let appState = makeTestAppState()
    let root = URL(fileURLWithPath: "/tmp/lightbox/source", isDirectory: true)
    appState.folderEntries = [
        LibraryFolderEntry(
            sourceID: "source",
            url: root.appendingPathComponent("Beta", isDirectory: true),
            rootURL: root
        ),
        LibraryFolderEntry(
            sourceID: "source",
            url: root.appendingPathComponent("Alpha", isDirectory: true),
            rootURL: root
        )
    ]

    appState.sortField = .fileName
    appState.sortDirection = .ascending
    #expect(appState.activeFolderEntries.map(\.name) == ["Alpha", "Beta"])

    appState.toggleSortDirection()
    #expect(appState.activeFolderEntries.map(\.name) == ["Beta", "Alpha"])
}

@MainActor
@Test func appStateRefreshesCachedLibraryColorTagsWhenAssetsChange() async throws {
    let appState = makeTestAppState()
    appState.assets = [
        LightboxAsset(
            originalName: "tagged.jpg",
            width: 100,
            height: 100,
            tags: ["Red", "Blue"],
            addedAt: .now,
            palette: MockPalette.imported[0]
        )
    ]

    #expect(appState.libraryColorTags.map(\.name) == ["Red", "Blue"])

    appState.assets = []
    #expect(appState.libraryColorTags.isEmpty)
}

@MainActor
@Test func appStateActiveAssetRevisionChangesOnlyWhenPresentationChanges() async throws {
    let appState = makeTestAppState()
    let asset = LightboxAsset(
        originalName: "asset.jpg",
        width: 100,
        height: 100,
        tags: [],
        addedAt: .now,
        palette: MockPalette.imported[0]
    )

    appState.assets = [asset]
    let loadedRevision = appState.activeAssetsRevision
    appState.assets = [asset]
    #expect(appState.activeAssetsRevision == loadedRevision)

    appState.assets = []
    #expect(appState.activeAssetsRevision == loadedRevision + 1)
}

@MainActor
@Test func filteredSortSnapshotInvalidatesAfterFileTagAndOrderChanges() {
    let state = makeTestAppState()
    state.sortField = .fileName
    state.sortDirection = .ascending
    var a = previewRouteAsset(id: "a", name: "A.jpg", addedAt: 1)
    var b = previewRouteAsset(id: "b", name: "B.jpg", addedAt: 2)
    let c = previewRouteAsset(id: "c", name: "C.jpg", addedAt: 3)
    a.tags = ["Red"]
    state.assets = [c, b, a]
    #expect(state.activeAssetIDList == ["a", "b", "c"])
    state.selectedFilter = .tag("Red")
    #expect(state.activeAssetIDList == ["a"])
    state.selectedFilter = .all
    #expect(state.activeAssetIDList == ["a", "b", "c"])
    b.originalName = "0.jpg"
    b.tags = ["Red"]
    state.assets = [c, b, a]
    #expect(state.activeAssetIDList == ["b", "a", "c"])
    state.selectedFilter = .tag("Red")
    #expect(state.activeAssetIDList == ["b", "a"])
    state.sortDirection = .descending
    #expect(state.activeAssetIDList == ["a", "b"])
    state.selectedFilter = .all
    #expect(state.activeAssetIDList == ["c", "a", "b"])
}
