import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func searchQueryMatchesNamesOnly() async throws {
    let asset = LightboxAsset(
        originalName: "R0000305.JPG",
        width: 6_000,
        height: 4_000,
        tags: ["Red"],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/R0000305.JPG"),
        addedAt: .now,
        fileSize: 12 * 1024 * 1024,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )

    let query = LightboxSearchQuery.parse("r000")

    #expect(query.matches(asset))
    #expect(!LightboxSearchQuery.parse("kind:jpg").matches(asset))
    #expect(!LightboxSearchQuery.parse("tag:红色").matches(asset))
}

@Test func searchQueryFallsBackToFilenameForUnknownTokens() async throws {
    let asset = LightboxAsset(
        originalName: "camera:fuji-rose.jpg",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/camera:fuji-rose.jpg"),
        addedAt: .now,
        palette: MockPalette.imported[0]
    )

    #expect(LightboxSearchQuery.parse("camera:fuji").matches(asset))
    #expect(!LightboxSearchQuery.parse("lens:canon").matches(asset))
}

@Test func searchQueryTreatsColonTokensAsNameTerms() async throws {
    let query = LightboxSearchQuery.parse("rose tag:red camera:fuji width:>3000")
    let asset = LightboxAsset(
        originalName: "rose tag:red camera:fuji width:>3000.jpg",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: URL(fileURLWithPath: "/tmp/lightbox/rose tag:red camera:fuji width:>3000.jpg"),
        addedAt: .now,
        palette: MockPalette.imported[0]
    )

    #expect(query.matches(asset))
}

@Test func searchStatusDefaultsToCompleteResults() async throws {
    #expect(!LightboxSearchStatus(isSearching: false).limitReached)
}

@Test func searchQueryMatchesFolderNamesOnly() async throws {
    let root = URL(fileURLWithPath: "/tmp/lightbox/source", isDirectory: true)
    let folder = LibraryFolderEntry(
        sourceID: "source",
        url: root.appendingPathComponent("Trips/Rose Picks", isDirectory: true),
        rootURL: root,
        tags: ["Green"]
    )

    #expect(LightboxSearchQuery.parse("rose").matches(folder))
    #expect(!LightboxSearchQuery.parse("trips").matches(folder))
    #expect(!LightboxSearchQuery.parse("green").matches(folder))
    #expect(!LightboxSearchQuery.parse("tag:green").matches(folder))
}

@Test func goToFolderPathResolutionSupportsFinderStylePaths() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxPathResolutionTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Agent Files", isDirectory: true)
    let file = root.appendingPathComponent("not-a-folder.txt")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try Data("file".utf8).write(to: file)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    #expect(await AppState.resolvedFolderURL(from: "Agent Files", relativeTo: root) == child.standardizedFileURL)
    #expect(await AppState.resolvedFolderURL(from: child.path, relativeTo: root) == child.standardizedFileURL)
    #expect(await AppState.resolvedFolderURL(from: child.absoluteString, relativeTo: root) == child.standardizedFileURL)
    #expect(await AppState.resolvedFolderURL(from: "~", relativeTo: root)?.path == FileManager.default.homeDirectoryForCurrentUser.path)
    #expect(await AppState.resolvedFolderURL(from: file.path, relativeTo: root) == nil)
    #expect(await AppState.resolvedFolderURL(from: "missing", relativeTo: root) == nil)
}

@Test func fileTransferNameSearchCanBeCancelled() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxNameCancel-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("rose.jpg")
    try Data("original".utf8).write(to: source)
    let checks = TestCounter()
    #expect(throws: CancellationError.self) {
        try FileTransferService.availableDestinationURL(for: source, in: root, operation: .copy) {
            checks.increment()
            return checks.count >= 2
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["rose.jpg"])
}

@MainActor
@Test func searchMetadataPublishesWholeBatchesInsteadOfIndividualFields() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxMetadataBatch-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = try #require(makeTestImage(size: 24))
    let representation = try #require(image.representations.first as? NSBitmapImageRep)
    let data = try #require(representation.representation(using: .png, properties: [:]))
    for index in 0..<96 {
        try data.write(to: root.appendingPathComponent("batch-\(index).png"))
    }
    let state = makeTestAppState()
    let source = LibrarySource(id: "metadata-batch", name: "Batch", rootURL: root, kind: .external)
    state.sources = [source]
    state.chooseSource(source.id)
    #expect(await waitForLightboxState { state.assets.count == 96 && state.libraryLoadingStatus == nil })
    // Local volumes prefetch the first page's dimensions. Both that snapshot
    // and later metadata batches must publish complete width/height pairs.
    #expect(state.assets.allSatisfy {
        $0.metadataLoaded ? ($0.width == 24 && $0.height == 24) : ($0.width == 1 && $0.height == 1)
    })

    var publications = 0
    var partialMetadataWasPublished = false
    let subscription = state.$assets.dropFirst().sink { assets in
        publications += 1
        if assets.contains(where: { !$0.metadataLoaded && ($0.width != 1 || $0.height != 1) }) {
            partialMetadataWasPublished = true
        }
    }
    state.searchText = "batch"
    #expect(await waitForLightboxState {
        state.searchStatus?.isSearching == false && state.activeAssets.count == 96
            && state.activeAssets.allSatisfy { $0.metadataLoaded && $0.width == 24 && $0.height == 24 }
    })
    subscription.cancel()
    #expect(!partialMetadataWasPublished)
    // Whole batches: the search snapshot plus one or a few metadata batches
    // (batches also close on a time interval, so a busy machine splits more),
    // never one publication per image.
    #expect((2...6).contains(publications))
    #expect(state.assets.allSatisfy { $0.metadataLoaded && $0.width == 24 && $0.height == 24 })
    print("96-image search metadata asset publications: \(publications)")
    state.searchText = ""
    #expect(state.activeAssets.allSatisfy { $0.metadataLoaded && $0.width == 24 && $0.height == 24 })
}

@MainActor
@Test func nameSearchKeepsOnlyVisibleSelectionAfterScan() async throws {
    let work = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxSelection-\(UUID())")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: work) }
    for name in ["rose.png", "leaf.png"] { try Data([1]).write(to: work.appendingPathComponent(name)) }
    let source = LibrarySource.favorites(rootURL: work)
    let tab = LightboxTab(source: source, folderURL: work)
    let defaults = try #require(LightboxTestUserDefaults())
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = makeTestAppState(libraryDefaults: defaults)
    await state.libraryLoadTask?.value
    let leaf = try #require(state.activeAssets.first { $0.originalName == "leaf.png" })
    let rose = try #require(state.activeAssets.first { $0.originalName == "rose.png" })
    state.replaceSelection(with: [leaf.id, rose.id], primary: leaf.id, anchor: leaf.id)
    state.galleryKeyboardFocusID = leaf.id
    state.searchText = "rose"
    await state.searchTask?.value
    #expect(state.selectedAssetIDs == [rose.id])
    #expect(state.selectedAssetID == rose.id)
    #expect(state.selectionAnchorID == rose.id)
    #expect(state.galleryKeyboardFocusID == nil)
    state.searchText = "zzz"
    await state.searchTask?.value
    #expect(state.selectedAssetIDs.isEmpty)
    #expect(state.selectedAssetID == nil)
    #expect(state.selectionAnchorID == nil)
}
