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
@Test func selectingTagFilterLoadsTagsBeyondExternalBrowsingLimit() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxCompleteTagFilterTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let testImage = try #require(makeTestImage(size: 8))
    let bitmap = try #require(testImage.representations.first as? NSBitmapImageRep)
    let imageData = try #require(bitmap.representation(using: .png, properties: [:]))
    for index in 0..<13 {
        try imageData.write(
            to: root.appendingPathComponent("image-\(index).png")
        )
    }

    let source = LibrarySourceStore.makeExternalSource(rootURL: root)
    let initialSnapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: source.id,
        rootURL: root,
        probeMetadata: false
    )
    let taggedAsset = try #require(initialSnapshot.assets.dropFirst(12).first)
    let taggedURL = try #require(taggedAsset.sourceURL)
    #expect(FinderTagStore.setColorTags(["Red"], for: taggedURL))

    let appState = makeTestAppState()
    appState.openSource(source)
    #expect(await waitForLightboxState { appState.assets.count == 13 })
    #expect(appState.assets.first { $0.id == taggedAsset.id }?.tags.isEmpty == true)

    appState.selectedFilter = .tag("Red")

    #expect(await waitForLightboxState {
        appState.activeAssets.map(\.id) == [taggedAsset.id]
            && appState.assets.allSatisfy(\.metadataLoaded)
    })
}

@MainActor
@Test func removingCurrentFilterTagFromAllVisibleAssetsClearsFilter() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTagFilterTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let firstURL = root.appendingPathComponent("first.jpg")
    let secondURL = root.appendingPathComponent("second.jpg")
    try Data("first".utf8).write(to: firstURL)
    try Data("second".utf8).write(to: secondURL)
    try writeFinderTags(["Red\n6"], to: firstURL)
    try writeFinderTags(["Red\n6"], to: secondURL)

    let first = LightboxAsset(
        originalName: "first.jpg",
        width: 100,
        height: 100,
        tags: ["Red"],
        sourceURL: firstURL,
        addedAt: Date(timeIntervalSince1970: 10),
        palette: MockPalette.imported[0]
    )
    let second = LightboxAsset(
        originalName: "second.jpg",
        width: 100,
        height: 100,
        tags: ["Red"],
        sourceURL: secondURL,
        addedAt: Date(timeIntervalSince1970: 20),
        palette: MockPalette.imported[1]
    )
    let appState = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState {
        Set(appState.assets.map(\.id)) == Set([first.id, second.id])
            && appState.assets.allSatisfy { $0.tags == ["Red"] }
            && appState.libraryLoadingStatus == nil
    })
    appState.selectedFilter = .tag("Red")

    appState.selectedAssetIDs = [first.id]
    appState.selectedAssetID = first.id
    appState.toggleTagForSelection("Red")
    #expect(await waitForLightboxState {
        appState.selectedFilter == .tag("Red")
            && appState.activeAssets.map(\.id) == [second.id]
    })

    appState.selectedAssetIDs = [second.id]
    appState.selectedAssetID = second.id
    appState.toggleTagForSelection("Red")
    #expect(await waitForLightboxState {
        appState.selectedFilter == .all
            && Set(appState.activeAssets.map(\.id)) == Set([first.id, second.id])
            && appState.activeAssets.allSatisfy { !$0.tags.contains("Red") }
    })
}

@MainActor
@Test func delayedTagMutationClearsOnlyItsOriginTabFilter() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxCrossTabTagTests-\(UUID().uuidString)", isDirectory: true)
    let firstFolder = root.appendingPathComponent("First", isDirectory: true)
    let secondFolder = root.appendingPathComponent("Second", isDirectory: true)
    try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
    let imageURL = firstFolder.appendingPathComponent("tagged.jpg")
    try Data("image".utf8).write(to: imageURL)
    #expect(FinderTagStore.setColorTags(["Red"], for: imageURL))
    defer { try? FileManager.default.removeItem(at: root) }
    let writerStarted = TestCounter()
    let writerRelease = DispatchSemaphore(value: 0)
    let appState = makeTestAppState(finderTagWriter: { tags, url in
        writerStarted.increment()
        writerRelease.wait()
        return FinderTagStore.setColorTags(tags, for: url)
    })
    let source = LibrarySource.favorites(rootURL: firstFolder)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState {
        appState.assets.contains(where: { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL })
            && appState.libraryLoadingStatus == nil
    })
    let asset = try #require(appState.assets.first { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL })
    appState.assets = [
        LightboxAsset(
            id: asset.id,
            originalName: asset.originalName,
            width: asset.width,
            height: asset.height,
            tags: ["Red"],
            sourceURL: imageURL,
            addedAt: asset.addedAt,
            contentModifiedAt: asset.contentModifiedAt,
            fileSize: asset.fileSize,
            palette: asset.palette,
            metadataLoaded: true
        )
    ]
    appState.selectedFilter = .tag("Red")
    appState.replaceSelection(with: [asset.id])
    let originTabID = appState.activeTabID
    appState.toggleTagForSelection("Red")
    #expect(await waitForLightboxState { writerStarted.count == 1 })

    appState.openSidebarFolderInNewTab(secondFolder)
    let secondTabID = appState.activeTabID
    #expect(secondTabID != originTabID)
    #expect(appState.selectedFilter == .all)
    writerRelease.signal()

    #expect(await waitForLightboxState {
        appState.tabs.first(where: { $0.id == originTabID })?.filter == .all
    })
    #expect(appState.activeTabID == secondTabID)
    #expect(appState.selectedFilter == .all)
}

@MainActor
@Test func delayedTagMutationDoesNotOverwriteNewFilterOnOriginTab() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxStaleTagContextTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let imageURL = root.appendingPathComponent("tagged.jpg")
    try Data("image".utf8).write(to: imageURL)
    #expect(FinderTagStore.setColorTags(["Red"], for: imageURL))
    defer { try? FileManager.default.removeItem(at: root) }
    let writerStarted = TestCounter()
    let writerRelease = DispatchSemaphore(value: 0)
    let appState = makeTestAppState(finderTagWriter: { tags, url in
        writerStarted.increment()
        writerRelease.wait()
        return FinderTagStore.setColorTags(tags, for: url)
    })
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState {
        appState.assets.contains(where: { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL })
            && appState.libraryLoadingStatus == nil
    })
    let asset = try #require(appState.assets.first { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL })
    appState.assets = [
        LightboxAsset(
            id: asset.id,
            originalName: asset.originalName,
            width: asset.width,
            height: asset.height,
            tags: ["Red"],
            sourceURL: imageURL,
            addedAt: asset.addedAt,
            contentModifiedAt: asset.contentModifiedAt,
            fileSize: asset.fileSize,
            palette: asset.palette,
            metadataLoaded: true
        )
    ]
    appState.selectedFilter = .tag("Red")
    appState.replaceSelection(with: [asset.id])
    appState.toggleTagForSelection("Red")
    #expect(await waitForLightboxState { writerStarted.count == 1 })

    appState.selectedFilter = .tag("Blue")
    writerRelease.signal()

    #expect(await waitForLightboxState {
        appState.assets.first(where: { $0.id == asset.id })?.tags.isEmpty == true
    })
    #expect(appState.selectedFilter == .tag("Blue"))
}

@MainActor
@Test func tagMutationsRunOffMainActorAndRemainSerialized() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTagMutationTests-\(UUID().uuidString)", isDirectory: true)
    let imageURL = root.appendingPathComponent("image.jpg")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("image".utf8).write(to: imageURL)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let writeCounter = LockedCounter()
    let appState = makeTestAppState(finderTagWriter: { tags, url in
        writeCounter.increment()
        Thread.sleep(forTimeInterval: 0.12)
        return FinderTagStore.setColorTags(tags, for: url)
    })
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState {
        appState.assets.contains { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL }
            && appState.libraryLoadingStatus == nil
    })
    let asset = try #require(appState.assets.first { $0.sourceURL?.standardizedFileURL == imageURL.standardizedFileURL })

    let startedAt = Date()
    appState.toggleTag("Red", to: asset)
    appState.toggleTag("Red", to: asset)
    #expect(Date().timeIntervalSince(startedAt) < 0.08)
    #expect(await waitForLightboxState {
        writeCounter.value == 2
            && appState.assets.first(where: { $0.id == asset.id })?.tags.isEmpty == true
    })
}

@Test func finderColorTagsPreserveCustomNamesWithColorCodes() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFinderTagTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)
    try writeFinderTags(["\u{5ba2}\u{6237}A\n6", "Blue\n4"], to: image)

    #expect(FinderTagStore.colorTags(for: image) == ["Red", "Blue"])
    #expect(FinderTagStore.setColorTags(["Red"], for: image))
    #expect(try readFinderTags(from: image) == ["\u{5ba2}\u{6237}A\n6"])

    #expect(FinderTagStore.setColorTags([], for: image))
    #expect(try readFinderTags(from: image) == ["\u{5ba2}\u{6237}A\n0"])
    #expect(FinderTagStore.colorTags(for: image).isEmpty)
}

@Test func finderColorTagsUseFinderConfiguredNames() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxLocalizedFinderTagTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)
    let favoriteTagNames = ["", "红色", "橙色", "黄色", "绿色", "蓝色", "紫色", "灰色"]

    #expect(FinderTagStore.setColorTags(["Red"], for: image, favoriteTagNames: favoriteTagNames))
    #expect(try readFinderTags(from: image) == ["红色\n6"])
    #expect(FinderTagStore.colorTags(for: image) == ["Red"])
}

@Test func finderColorTagRemovalReportsErrorsExceptMissingAttribute() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFinderTagRemovalTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)

    #expect(FinderTagStore.setColorTags([], for: image))
    #expect(!FinderTagStore.setColorTags([], for: root.appendingPathComponent("missing.jpg")))
}

@Test func localImageSourceLoadsFolderTagsWithoutAssetMetadataProbe() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFolderTagTests-\(UUID().uuidString)", isDirectory: true)
    let taggedFolder = root.appendingPathComponent("RoseMorning", isDirectory: true)
    try FileManager.default.createDirectory(at: taggedFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    #expect(FinderTagStore.setColorTags(["Red"], for: taggedFolder))

    let source = LibrarySourceStore.makeExternalSource(rootURL: root)
    let snapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: source.id,
        rootURL: root,
        probeMetadata: false
    )

    let folder = try #require(snapshot.folders.first { $0.url == taggedFolder.standardizedFileURL })
    #expect(folder.tags == ["Red"])
    #expect(snapshot.assets.isEmpty)
}

@Test func sidebarFolderTagCacheReadsAndStoresFolderTags() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxSidebarTagCacheTests-\(UUID().uuidString)", isDirectory: true)
    let taggedFolder = root.appendingPathComponent("RoseMorning", isDirectory: true)
    try FileManager.default.createDirectory(at: taggedFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    #expect(FinderTagStore.setColorTags(["Red"], for: taggedFolder))

    let cache = SidebarFolderTagCache()
    #expect(await cache.tags(for: taggedFolder) == ["Red"])

    cache.store(["Blue"], for: taggedFolder)
    #expect(cache.cachedTags(for: taggedFolder) == ["Blue"])
}

@Test func sidebarFolderTagCacheEvictsOldEntriesAndClears() async throws {
    let cache = SidebarFolderTagCache(maxEntries: 2)
    let first = URL(fileURLWithPath: "/tmp/lightbox-sidebar-tags-first", isDirectory: true)
    let second = URL(fileURLWithPath: "/tmp/lightbox-sidebar-tags-second", isDirectory: true)
    let third = URL(fileURLWithPath: "/tmp/lightbox-sidebar-tags-third", isDirectory: true)

    cache.store(["Red"], for: first)
    cache.store(["Blue"], for: second)
    cache.store(["Green"], for: third)

    #expect(cache.cachedTags(for: first) == nil)
    #expect(cache.cachedTags(for: second) == ["Blue"])
    #expect(cache.cachedTags(for: third) == ["Green"])

    cache.clear()

    #expect(cache.cachedTags(for: second) == nil)
    #expect(cache.cachedTags(for: third) == nil)
}

private let finderUserTagsAttribute = "com.apple.metadata:_kMDItemUserTags"

private func writeFinderTags(_ tags: [String], to url: URL) throws {
    let data = try PropertyListSerialization.data(
        fromPropertyList: tags,
        format: .binary,
        options: 0
    )
    let result = data.withUnsafeBytes { buffer in
        setxattr(url.path, finderUserTagsAttribute, buffer.baseAddress, data.count, 0, 0)
    }
    guard result == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private func readFinderTags(from url: URL) throws -> [String] {
    let size = getxattr(url.path, finderUserTagsAttribute, nil, 0, 0, 0)
    guard size >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    var data = Data(count: size)
    let readSize = data.withUnsafeMutableBytes { buffer in
        getxattr(url.path, finderUserTagsAttribute, buffer.baseAddress, size, 0, 0)
    }
    guard readSize >= 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    if readSize < data.count {
        data.removeSubrange(readSize..<data.count)
    }

    return try #require(
        PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String]
    )
}

@MainActor
@Test func tagMutationsReadDiskInsteadOfDeferredOrStaleGalleryTags() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxFreshTags-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)
    try writeFinderTags(["Green\n2", "Customer A\n0"], to: image)
    let appState = makeTestAppState()
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState { appState.assets.count == 1 && appState.libraryLoadingStatus == nil })
    var asset = try #require(appState.assets.first)
    asset.tags = [] // Represents a card outside the external metadata preload limit.
    appState.assets = [asset]
    appState.applyTag("Red", to: asset)
    #expect(await waitForLightboxState { appState.assets.first?.tags.contains("Red") == true })
    #expect(Set(try FinderTagStore.readColorTags(for: image)) == Set(["Red", "Green"]))
    #expect(try readFinderTags(from: image).contains("Customer A\n0"))

    // A Finder edit after display must also participate in a toggle decision.
    try writeFinderTags(["Blue\n4", "Green\n2", "Customer A\n0"], to: image)
    appState.toggleTag("Blue", to: asset)
    #expect(await waitForLightboxState { appState.assets.first?.tags == ["Green"] })
    #expect(try FinderTagStore.readColorTags(for: image) == ["Green"])
    #expect(try readFinderTags(from: image).contains("Customer A\n0"))
}

@Test func finderTagWritesPreserveUnreadableMetadata() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxCorruptTags-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)
    let attribute = "com.apple.metadata:_kMDItemUserTags"
    for data in [Data(), Data("invalid plist".utf8), try PropertyListSerialization.data(
        fromPropertyList: ["unexpected": "dictionary"], format: .binary, options: 0
    )] {
        let written = data.withUnsafeBytes { setxattr(image.path, attribute, $0.baseAddress, data.count, 0, 0) }
        #expect(written == 0)
        #expect(throws: (any Error).self) { try FinderTagStore.readColorTags(for: image) }
        #expect(!FinderTagStore.setColorTags(["Red"], for: image))
        var actual = Data(count: data.count)
        let count = actual.withUnsafeMutableBytes { getxattr(image.path, attribute, $0.baseAddress, data.count, 0, 0) }
        #expect(count == data.count)
        #expect(actual == data)
    }
}
