import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func libraryStoreRestoreDestinationRoundTrips() async throws {
    let defaults = try #require(LightboxTestUserDefaults())

    let originalURL = URL(fileURLWithPath: "/tmp/lightbox/original/photo.jpg")
    let trashURL = URL(fileURLWithPath: "/tmp/lightbox/.Trash/photo.jpg")

    LightboxLibraryStore.recordRestoreDestination(
        originalURL: originalURL,
        trashURL: trashURL,
        defaults: defaults
    )

    #expect(LightboxLibraryStore.restoreDestination(forTrashURL: trashURL, defaults: defaults) == originalURL)

    LightboxLibraryStore.clearRestoreDestination(forTrashURL: trashURL, defaults: defaults)
    #expect(LightboxLibraryStore.restoreDestination(forTrashURL: trashURL, defaults: defaults) == nil)
}

@Test func libraryStoreRestoresFromRecordedDestination() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxRestoreTests-\(UUID().uuidString)", isDirectory: true)
    let originalFolder = root.appendingPathComponent("original", isDirectory: true)
    let fakeTrashFolder = root.appendingPathComponent(".Trash", isDirectory: true)
    try FileManager.default.createDirectory(at: originalFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: fakeTrashFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let defaults = try #require(LightboxTestUserDefaults())

    let originalURL = originalFolder.appendingPathComponent("photo.jpg")
    let trashURL = fakeTrashFolder.appendingPathComponent("photo.jpg")
    try Data("image".utf8).write(to: trashURL)

    LightboxLibraryStore.recordRestoreDestination(
        originalURL: originalURL,
        trashURL: trashURL,
        defaults: defaults
    )

    #expect(LightboxLibraryStore.restoreFromRecordedDestination(trashURL, defaults: defaults) == originalURL)
    #expect(FileManager.default.fileExists(atPath: originalURL.path))
    #expect(!FileManager.default.fileExists(atPath: trashURL.path))
    #expect(LightboxLibraryStore.restoreDestination(forTrashURL: trashURL, defaults: defaults) == nil)
}

@Test func librarySourceStorePersistsLastSessionFolder() async throws {
    let defaults = try #require(LightboxTestUserDefaults())

    let sourceRoot = URL(fileURLWithPath: "/tmp/lightbox/source", isDirectory: true)
    let folderURL = sourceRoot.appendingPathComponent("nested/folder", isDirectory: true)
    let source = LibrarySource(
        id: "external-source",
        name: "Source",
        rootURL: sourceRoot,
        kind: .external
    )

    LibrarySourceStore.saveLastSession(source: source, folderURL: folderURL, defaults: defaults)
    let loaded = try #require(LibrarySourceStore.loadLastSession(defaults: defaults))

    #expect(loaded.sourceID == source.id)
    #expect(loaded.sourceName == source.displayName)
    #expect(loaded.sourceKind == .external)
    #expect(loaded.sourceRootURL == sourceRoot.standardizedFileURL)
    #expect(loaded.folderURL == folderURL.standardizedFileURL)
}

@Test func librarySourceStoreDoesNotInjectLegacyFavoritesSource() async throws {
    let defaults = try #require(LightboxTestUserDefaults())

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxExternalSourceTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let external = LibrarySourceStore.makeExternalSource(rootURL: root)
    LibrarySourceStore.saveExternalSources(
        [LibrarySource.favorites(rootURL: root), external],
        defaults: defaults
    )

    let loaded = LibrarySourceStore.loadSources(defaults: defaults)

    #expect(loaded == [external])
    #expect(!loaded.contains { $0.kind == .favorites })
}

@Test func librarySourceStoreKeepsOfflineExternalSources() async throws {
    let defaults = try #require(LightboxTestUserDefaults())

    let offlineRoot = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxOfflineSource-\(UUID().uuidString)", isDirectory: true)
    let source = LibrarySource(
        id: "offline-source",
        name: "Offline NAS",
        rootURL: offlineRoot,
        kind: .external
    )

    LibrarySourceStore.saveExternalSources([source], defaults: defaults)

    #expect(LibrarySourceStore.loadSources(defaults: defaults) == [source])
}

@MainActor
@Test func sidebarOpenKeepsTemporarySourceWhenEnteringChildFolder() async throws {
    let defaults = try #require(LightboxTestUserDefaults())

    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTemporarySourceTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Nested", isDirectory: true)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let appState = makeTestAppState(libraryDefaults: defaults)
    appState.sources = []
    appState.openSidebarFolder(root)
    let temporarySourceID = try #require(appState.selectedSource?.id)

    appState.openSidebarFolder(child)

    #expect(appState.selectedSource?.id == temporarySourceID)
    #expect(appState.selectedSource?.rootURL == root.standardizedFileURL)
    #expect(appState.currentFolderURL == child.standardizedFileURL)
}

@MainActor
@Test func missingCurrentFolderFallbackRebindsDirectoryMonitor() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxMonitorFallbackTests-\(UUID().uuidString)", isDirectory: true)
    let child = root.appendingPathComponent("Nested", isDirectory: true)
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

    try FileManager.default.removeItem(at: child)
    appState.refreshLibrary()
    #expect(await waitForLightboxState {
        appState.currentFolderURL == root.standardizedFileURL && appState.libraryLoadingStatus == nil
    })
    try? await Task.sleep(for: .milliseconds(700))

    let newImage = root.appendingPathComponent("after-fallback.jpg")
    try Data("new-image".utf8).write(to: newImage)

    #expect(await waitForLightboxState {
        appState.assets.contains { $0.sourceURL?.standardizedFileURL == newImage.standardizedFileURL }
    })
}

@Test func directoryMonitorDoesNotCreateMissingDirectory() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxDirectoryMonitorTests-\(UUID().uuidString)", isDirectory: true)
    let missing = root.appendingPathComponent("Missing", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let monitor = DirectoryChangeMonitor(url: missing)
    monitor.start {}
    defer {
        monitor.stop()
    }

    #expect(!FileManager.default.fileExists(atPath: missing.path))
}

@MainActor
@Test func offlineExternalRootPreservesCurrentChildFolderAndCache() async throws {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxOfflineChildTests-\(UUID().uuidString)", isDirectory: true)
    let root = container.appendingPathComponent("source", isDirectory: true)
    let child = root.appendingPathComponent("Nested", isDirectory: true)
    let imageURL = child.appendingPathComponent("cached.jpg")
    let databaseURL = container.appendingPathComponent("index.sqlite")
    let defaults = try #require(LightboxTestUserDefaults())
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    try Data("cached-image".utf8).write(to: imageURL)
    defer {
        try? FileManager.default.removeItem(at: container)
    }

    let source = LibrarySourceStore.makeExternalSource(rootURL: root)
    LibrarySourceStore.saveExternalSources([source], defaults: defaults)
    LibrarySourceStore.saveSelectedSourceID(source.id, defaults: defaults)
    let appState = makeTestAppState(
        indexDatabaseURL: databaseURL,
        libraryDefaults: defaults
    )
    appState.openFolder(LibraryFolderEntry(sourceID: source.id, url: child, rootURL: root))
    #expect(await waitForLightboxState {
        appState.currentFolderURL == child.standardizedFileURL
            && appState.assets.map(\.sourceURL) == [imageURL]
            && appState.libraryLoadingStatus == nil
    })
    #expect(await waitForLightboxState {
        LightboxIndexStore(databaseURL: databaseURL)
            .cachedVisibleSnapshot(source: source, folderURL: child)?
            .assets.count == 1
    })

    try FileManager.default.removeItem(at: root)
    appState.refreshLibrary()

    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    #expect(appState.currentFolderURL == child.standardizedFileURL)
    #expect(appState.assets.map(\.sourceURL) == [imageURL])
    #expect(LibrarySourceStore.loadLastSession(defaults: defaults)?.folderURL == child.standardizedFileURL)
    #expect(
        LightboxIndexStore(databaseURL: databaseURL)
            .cachedVisibleSnapshot(source: source, folderURL: child)?
            .assets.count == 1
    )
}

@MainActor
@Test func startupRestoresLastChildFolderWhenExternalRootIsOffline() async throws {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxOfflineStartupTests-\(UUID().uuidString)", isDirectory: true)
    let root = container.appendingPathComponent("source", isDirectory: true)
    let child = root.appendingPathComponent("Nested", isDirectory: true)
    let defaults = try #require(LightboxTestUserDefaults())
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: container)
    }

    let source = LibrarySourceStore.makeExternalSource(rootURL: root)
    LibrarySourceStore.saveExternalSources([source], defaults: defaults)
    LibrarySourceStore.saveSelectedSourceID(source.id, defaults: defaults)
    LibrarySourceStore.saveLastSession(source: source, folderURL: child, defaults: defaults)
    try FileManager.default.removeItem(at: root)

    let appState = makeTestAppState(libraryDefaults: defaults)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    #expect(appState.selectedSourceID == source.id)
    #expect(appState.currentFolderURL == child.standardizedFileURL)
    #expect(LibrarySourceStore.loadLastSession(defaults: defaults)?.folderURL == child.standardizedFileURL)
}

@MainActor
@Test func unavailableFolderRefreshPreservesVisibleCacheAndIndex() async throws {
    let container = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxUnavailableRefreshTests-\(UUID().uuidString)", isDirectory: true)
    let sourceRoot = container.appendingPathComponent("source", isDirectory: true)
    let databaseURL = container.appendingPathComponent("index.sqlite")
    try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: container)
    }

    let imageURL = sourceRoot.appendingPathComponent("cached.jpg")
    try Data("cached-image".utf8).write(to: imageURL)
    let source = LibrarySourceStore.makeExternalSource(rootURL: sourceRoot)
    let appState = makeTestAppState(indexDatabaseURL: databaseURL)
    appState.sources = [source]
    appState.chooseSource(source.id)

    #expect(await waitForLightboxState {
        appState.assets.map(\.sourceURL) == [imageURL]
            && appState.libraryLoadingStatus == nil
    })
    #expect(await waitForLightboxState {
        LightboxIndexStore(databaseURL: databaseURL)
            .cachedVisibleSnapshot(source: source, folderURL: sourceRoot)?
            .assets.count == 1
    })

    try FileManager.default.removeItem(at: sourceRoot)
    appState.refreshLibrary()

    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    #expect(appState.assets.map(\.sourceURL) == [imageURL])
    #expect(
        LightboxIndexStore(databaseURL: databaseURL)
            .cachedVisibleSnapshot(source: source, folderURL: sourceRoot)?
            .assets.count == 1
    )

    try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
    appState.refreshLibrary()

    #expect(await waitForLightboxState {
        appState.assets.isEmpty && appState.libraryLoadingStatus == nil
    })
    #expect(await waitForLightboxState {
        let indexedSnapshot = LightboxIndexStore(databaseURL: databaseURL)
            .cachedVisibleSnapshot(source: source, folderURL: sourceRoot)
        return indexedSnapshot?.assets.isEmpty ?? true
    })
}

@Test func sidebarSettingsClampWidthAndPersistVisibleLocations() async throws {
    #expect(LightboxSettingsStore.clampSidebarWidth(120) == LightboxSettingsStore.sidebarWidthRange.lowerBound)
    #expect(LightboxSettingsStore.clampSidebarWidth(420) == LightboxSettingsStore.sidebarWidthRange.upperBound)

    // A private store: tests never touch the shared defaults.
    let defaults = try #require(LightboxTestUserDefaults())
    #expect(LightboxSettingsStore.loadShowFolderCards(defaults: defaults) == LightboxSettingsStore.defaultShowFolderCards)

    let ids: Set<SidebarLocationID> = [.desktop, .pictures]
    LightboxSettingsStore.saveSidebarVisibleLocationIDs(ids, defaults: defaults)
    LightboxSettingsStore.saveShowFolderCards(false, defaults: defaults)

    #expect(LightboxSettingsStore.loadSidebarVisibleLocationIDs(defaults: defaults) == ids)
    #expect(LightboxSettingsStore.loadShowFolderCards(defaults: defaults) == false)
}

@Test func sidebarLocationIDsCoverFinderStyleFolders() async throws {
    #expect(SidebarLocationID.allCases == [
        .applications,
        .desktop,
        .documents,
        .downloads,
        .movies,
        .music,
        .pictures,
        .iCloudDrive,
        .volumes
    ])

    #expect(SidebarLocationID.applications.defaultURL?.path == "/Applications")
    #expect(SidebarLocationID.volumes.defaultURL?.path == "/Volumes")
    #expect(SidebarLocationID.documents.defaultURL?.lastPathComponent == "Documents")
    #expect(SidebarLocationID.movies.systemImage == "film")
    #expect(SidebarLocationID.music.systemImage == "music.note")
}

@Test func folderDisclosureStateLocalizationIsComplete() {
    for (language, expanded, collapsed) in [(LightboxLanguage.english, "Expanded", "Collapsed"), (.simplifiedChinese, "已展开", "已收起"), (.japanese, "展開済み", "折りたたみ")] {
        #expect(LightboxLocalization.text(.expandedState, language: language) == expanded)
        #expect(LightboxLocalization.text(.collapsedState, language: language) == collapsed)
    }
}
