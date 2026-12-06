import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func localImageSourceRecognizesCommonRawFormats() async throws {
    let extensions = ["DNG", "CR2", "CR3", "NEF", "ARW", "RAF", "RW2", "ORF", "PEF", "SRW", "X3F", "IIQ", "FFF"]
    for pathExtension in extensions {
        let url = URL(fileURLWithPath: "/tmp/lightbox/raw-sample.\(pathExtension)")
        #expect(LocalImageSource.isSupportedImageURL(url))
    }
}

@Test func localImageSourceFastFolderSnapshotKeepsSortMetadata() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxSortMetadataTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let image = root.appendingPathComponent("rose.jpg")
    try Data("image".utf8).write(to: image)

    let source = LibrarySourceStore.makeExternalSource(rootURL: root)
    let snapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: source.id,
        rootURL: root,
        probeMetadata: false
    )

    let asset = try #require(snapshot.assets.first)
    #expect(asset.fileSize == 5)
    #expect(asset.addedAt != .distantPast)
}

@Test func localImageSourceShowsHiddenItemsOnlyWhenRequested() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxHiddenItemTests-\(UUID().uuidString)", isDirectory: true)
    let visibleFolder = root.appendingPathComponent("Visible", isDirectory: true)
    let hiddenFolder = root.appendingPathComponent(".codex", isDirectory: true)
    try FileManager.default.createDirectory(at: visibleFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: hiddenFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    try Data("visible".utf8).write(to: root.appendingPathComponent("visible.jpg"))
    try Data("hidden".utf8).write(to: root.appendingPathComponent(".hidden.jpg"))
    try Data("agent".utf8).write(to: hiddenFolder.appendingPathComponent("agent.jpg"))

    let hiddenSnapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: "source",
        rootURL: root,
        probeMetadata: false
    )
    let visibleSnapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: "source",
        rootURL: root,
        probeMetadata: false,
        showsHiddenItems: true
    )
    let hiddenSearch = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("agent"),
        recursive: true
    )
    let visibleSearch = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("agent"),
        recursive: true,
        showsHiddenItems: true
    )

    #expect(hiddenSnapshot.folders.map(\.name) == ["Visible"])
    #expect(hiddenSnapshot.assets.map(\.originalName) == ["visible.jpg"])
    #expect(visibleSnapshot.folders.map(\.name) == [".codex", "Visible"])
    #expect(Set(visibleSnapshot.assets.map(\.originalName)) == Set([".hidden.jpg", "visible.jpg"]))
    #expect(hiddenSearch.assets.isEmpty)
    #expect(visibleSearch.assets.map(\.originalName) == ["agent.jpg"])
}

@Test func localImageSourceCancelledFolderSnapshotStopsBeforeClassification() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxCancelledSnapshotTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    for index in 0..<8 {
        try Data("image-\(index)".utf8).write(
            to: root.appendingPathComponent("image-\(index).jpg")
        )
    }

    let task = Task.detached {
        try? await Task.sleep(for: .milliseconds(200))
        return LocalImageSource.loadFolderSnapshot(
            in: root,
            sourceID: "cancelled-source",
            rootURL: root,
            probeMetadata: false,
            initialMetadataLimit: 8
        )
    }
    task.cancel()

    let snapshot = await task.value
    #expect(snapshot.availability == .unavailable(.cancelled))
    #expect(snapshot.entryCount == 0)
    #expect(snapshot.folders.isEmpty)
    #expect(snapshot.assets.isEmpty)
}

@Test func localImageSourceDistinguishesEmptyAndOfflineFolders() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFolderAvailabilityTests-\(UUID().uuidString)", isDirectory: true)
    let emptyFolder = root.appendingPathComponent("empty", isDirectory: true)
    let offlineFolder = root.appendingPathComponent("offline", isDirectory: true)
    try FileManager.default.createDirectory(at: emptyFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let emptySnapshot = LocalImageSource.loadFolderSnapshot(
        in: emptyFolder,
        sourceID: "empty-source",
        rootURL: emptyFolder,
        probeMetadata: false
    )
    let offlineSnapshot = LocalImageSource.loadFolderSnapshot(
        in: offlineFolder,
        sourceID: "offline-source",
        rootURL: offlineFolder,
        probeMetadata: false
    )

    #expect(emptySnapshot.availability == .available)
    #expect(emptySnapshot.entryCount == 0)
    #expect(offlineSnapshot.availability == .unavailable(.sourceUnavailable))
}

@Test func localImageSourcePreservesAccessDeniedStatus() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFolderDeniedTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    let snapshot = LocalImageSource.loadFolderSnapshot(
        in: root,
        sourceID: "denied-source",
        rootURL: root,
        probeMetadata: false
    )

    #expect(snapshot.availability == .unavailable(.accessDenied))
}

@Test func localImageSourceSearchAssetsSupportsRecursiveFolderSearch() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxSearchTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("child", isDirectory: true)
    let nestedFolder = child.appendingPathComponent("rose-picks", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let nestedMatch = child.appendingPathComponent("rose-red.jpg")
    let nestedMiss = child.appendingPathComponent("rose-blue.png")
    let ignored = child.appendingPathComponent("notes.txt")
    try Data("image".utf8).write(to: nestedMatch)
    try Data("image".utf8).write(to: nestedMiss)
    try Data("notes".utf8).write(to: ignored)

    let recursiveResult = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("rose-red"),
        recursive: true
    )
    let currentFolderResult = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("rose-red"),
        recursive: false
    )
    let folderResult = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("rose-picks"),
        recursive: true
    )
    let folderPreviewResult = LocalImageSource.searchFolders(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("rose-picks"),
        recursive: true
    )

    #expect(recursiveResult.assets.map(\.originalName) == ["rose-red.jpg"])
    #expect(recursiveResult.visitedCount > 0)
    #expect(!recursiveResult.limitReached)
    #expect(currentFolderResult.assets.isEmpty)
    #expect(folderResult.folders.map(\.name) == ["rose-picks"])
    #expect(folderResult.assets.isEmpty)
    #expect(folderPreviewResult.folders.map(\.name) == ["rose-picks"])
    #expect(folderPreviewResult.assets.isEmpty)
}

@Test func localImageSourceSearchAssetsKeepsTagsAndContinuesAfterFolderLimit() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxSearchLimitTests-\(UUID().uuidString)", isDirectory: true)
    let matchingFolder = root.appendingPathComponent("rose-folder", isDirectory: true)
    let nested = root.appendingPathComponent("nested", isDirectory: true)
    try FileManager.default.createDirectory(at: matchingFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let image = nested.appendingPathComponent("rose-photo.jpg")
    try Data("image".utf8).write(to: image)
    #expect(FinderTagStore.setColorTags(["Red"], for: image))

    let result = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("rose"),
        recursive: true,
        maxResults: 10,
        maxFolderResults: 0
    )

    #expect(result.limitReached)
    #expect(result.folders.isEmpty)
    #expect(result.assets.map(\.originalName) == ["rose-photo.jpg"])
    #expect(result.assets.first?.tags == ["Red"])
    #expect(result.assets.first?.fileSize == 5)
    #expect(result.assets.first?.addedAt != .distantPast)
}

@Test func localImageSourceSearchMarksUnreadableSubfoldersAsIncomplete() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxUnreadableSearchTests-\(UUID().uuidString)", isDirectory: true)
    let unreadable = root.appendingPathComponent("Blocked", isDirectory: true)
    try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
    try Data("image".utf8).write(to: unreadable.appendingPathComponent("hidden.jpg"))
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: unreadable.path)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path)
        try? FileManager.default.removeItem(at: root)
    }

    let result = LocalImageSource.searchAssets(
        in: root,
        sourceID: "source",
        rootURL: root,
        query: LightboxSearchQuery.parse("hidden"),
        recursive: true
    )

    #expect(result.assets.isEmpty)
    #expect(result.limitReached)
}

@Test func localImageSourceLoadsSystemTrashImagesFromFolders() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxSystemTrashTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let imageURL = root.appendingPathComponent("trashed.jpg")
    let ignoredURL = root.appendingPathComponent("archive.zip")
    try Data("not-real-image-but-supported-extension".utf8).write(to: imageURL)
    try Data("zip".utf8).write(to: ignoredURL)

    let assets = LocalImageSource.loadSystemTrashAssets(in: [root])
    let allAssetsAreDeleted = assets.allSatisfy { $0.isDeleted }

    #expect(assets.map(\.originalName) == ["trashed.jpg"])
    #expect(allAssetsAreDeleted)
}
