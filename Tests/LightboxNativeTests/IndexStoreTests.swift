import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func indexStoreReturnsOnlyLoadedDimensions() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("loaded.jpg")
    try Data("loaded".utf8).write(to: imageURL)

    let source = LibrarySource.favorites(rootURL: root)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 321,
        height: 654,
        tags: [],
        sourceURL: imageURL,
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )

    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset])

    let cached = store.cachedDimensions(sourceID: source.id, parentPath: root.path)
    #expect(cached[imageURL.standardizedFileURL.path]?.width == 321)
    #expect(cached[imageURL.standardizedFileURL.path]?.height == 654)
}

// The size reader's saves land on that source's row for the file, found
// by its key, and never on the same path under another source.
@Test func indexStoreSavesReadMetadataOnTheSourcesOwnRow() throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let imageURL = root.appendingPathComponent("read.jpg")
    try Data("read".utf8).write(to: imageURL)

    let source = LibrarySource.favorites(rootURL: root)
    let other = LibrarySourceStore.makeExternalSource(rootURL: root)
    let asset = LightboxAsset(originalName: "read.jpg", width: 1, height: 1, tags: [], sourceURL: imageURL,
                              addedAt: .now, palette: MockPalette.imported[0], metadataLoaded: false)
    let store = LightboxIndexStore(databaseURL: root.appendingPathComponent("index.sqlite"))
    #expect(store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset]))
    #expect(store.replaceVisibleSnapshot(source: other, folderURL: root, folders: [], assets: [asset]))

    store.updateCachedMetadata(sourceID: source.id, updates: [
        IndexedAssetMetadata(url: imageURL, width: 6000, height: 4000, tags: ["Green"])
    ])
    let path = imageURL.standardizedFileURL.path
    let sizes = store.cachedDimensions(sourceID: source.id, parentPath: root.path)
    #expect(sizes[path]?.width == 6000 && sizes[path]?.height == 4000)
    #expect(store.cachedVisibleSnapshot(source: source, folderURL: root)?.assets.first?.tags == ["Green"])
    #expect(store.cachedDimensions(sourceID: other.id, parentPath: root.path).isEmpty)
    #expect(store.cachedVisibleSnapshot(source: other, folderURL: root)?.assets.first?.tags == [])
}

@Test func indexStoreReturnsVisibleSnapshotWithoutTrustingDimensions() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("cached.jpg")
    let folderURL = root.appendingPathComponent("Nested", isDirectory: true)
    try Data("cached".utf8).write(to: imageURL)
    try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)

    let source = LibrarySource.favorites(rootURL: root)
    let folder = LibraryFolderEntry(sourceID: source.id, url: folderURL, rootURL: root, tags: ["Red"])
    let addedAt = Date(timeIntervalSince1970: 1_600_000_123)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 321,
        height: 654,
        tags: ["Blue"],
        sourceURL: imageURL,
        addedAt: addedAt,
        fileSize: 6,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )

    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [folder], assets: [asset])

    let snapshot = try #require(store.cachedVisibleSnapshot(source: source, folderURL: root))
    #expect(snapshot.folders.map(\.url.standardizedFileURL.path) == [folderURL.standardizedFileURL.path])
    #expect(snapshot.folders.first?.tags == ["Red"])
    #expect(snapshot.assets.map(\.sourceURL?.standardizedFileURL.path) == [imageURL.standardizedFileURL.path])
    #expect(snapshot.assets.first?.width == 1)
    #expect(snapshot.assets.first?.height == 1)
    #expect(snapshot.assets.first?.tags == ["Blue"])
    #expect(snapshot.assets.first?.addedAt == addedAt)
    #expect(snapshot.assets.first?.metadataLoaded == false)
}

@Test func indexStoreFallsBackToModificationTimeForLegacyAddedDate() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreLegacyTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("legacy.jpg")
    let modificationTime: TimeInterval = 1_650_000_321
    try Data("legacy".utf8).write(to: imageURL)
    let source = LibrarySource.favorites(rootURL: root)

    var database: OpaquePointer?
    #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
    let createSQL = """
    CREATE TABLE items (
        id TEXT PRIMARY KEY,
        source_id TEXT NOT NULL,
        path TEXT NOT NULL,
        relative_path TEXT NOT NULL,
        parent_path TEXT NOT NULL,
        is_directory INTEGER NOT NULL,
        mtime REAL,
        file_size INTEGER,
        width REAL,
        height REAL,
        tags TEXT NOT NULL DEFAULT '',
        metadata_loaded INTEGER NOT NULL DEFAULT 0,
        dimension_version INTEGER NOT NULL DEFAULT 0,
        indexed_at REAL NOT NULL
    );
    INSERT INTO items (
        id, source_id, path, relative_path, parent_path, is_directory,
        mtime, file_size, width, height, tags, metadata_loaded, dimension_version, indexed_at
    ) VALUES (
        'legacy-item', '\(source.id)', '\(imageURL.path)', 'legacy.jpg', '\(root.path)', 0,
        \(modificationTime), 6, NULL, NULL, '', 0, 0, \(modificationTime)
    );
    """
    #expect(sqlite3_exec(database, createSQL, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(database)

    let store = LightboxIndexStore(databaseURL: databaseURL)
    let snapshot = try #require(store.cachedVisibleSnapshot(source: source, folderURL: root))
    #expect(snapshot.assets.first?.addedAt == Date(timeIntervalSince1970: modificationTime))
}

@Test func indexStoreDoesNotReturnFallbackDimensions() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("fallback.jpg")
    try Data("fallback".utf8).write(to: imageURL)

    let source = LibrarySource.favorites(rootURL: root)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 999,
        height: 999,
        tags: [],
        sourceURL: imageURL,
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: false
    )

    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset])

    let cached = store.cachedDimensions(sourceID: source.id, parentPath: root.path)
    #expect(cached[imageURL.standardizedFileURL.path] == nil)
}

@Test func indexStoreIgnoresLegacyDimensionCacheVersions() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("rotated-portrait.jpg")
    try Data("rotated".utf8).write(to: imageURL)

    let source = LibrarySource.favorites(rootURL: root)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 3000,
        height: 2000,
        tags: [],
        sourceURL: imageURL,
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )

    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset])
    #expect(store.cachedDimensions(sourceID: source.id, parentPath: root.path).count == 1)

    var database: OpaquePointer?
    #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
    sqlite3_exec(database, "UPDATE items SET dimension_version = 1;", nil, nil, nil)
    sqlite3_close(database)

    #expect(store.cachedDimensions(sourceID: source.id, parentPath: root.path).isEmpty)
}

@Test func indexStoreIgnoresDimensionsAfterFileModificationTimeChanges() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("modified.jpg")
    let originalModificationDate = Date(timeIntervalSince1970: 1_700_000_000)
    try Data("same-size".utf8).write(to: imageURL)
    try FileManager.default.setAttributes(
        [.modificationDate: originalModificationDate],
        ofItemAtPath: imageURL.path
    )

    let source = LibrarySource.favorites(rootURL: root)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 1200,
        height: 800,
        tags: [],
        sourceURL: imageURL,
        addedAt: originalModificationDate,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )
    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset])

    try FileManager.default.setAttributes(
        [.modificationDate: originalModificationDate.addingTimeInterval(60)],
        ofItemAtPath: imageURL.path
    )

    #expect(store.cachedDimensions(sourceID: source.id, parentPath: root.path).isEmpty)
    let snapshot = try #require(store.cachedVisibleSnapshot(source: source, folderURL: root))
    #expect(snapshot.assets.first?.metadataLoaded == false)
    #expect(snapshot.assets.first?.width == 1)
    #expect(snapshot.assets.first?.height == 1)
}

@Test func indexStoreIgnoresDimensionsAfterFileSizeChanges() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let imageURL = root.appendingPathComponent("replaced.jpg")
    let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
    try Data("small".utf8).write(to: imageURL)
    try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: imageURL.path)

    let source = LibrarySource.favorites(rootURL: root)
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 3000,
        height: 2000,
        tags: [],
        sourceURL: imageURL,
        addedAt: modificationDate,
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )
    let store = LightboxIndexStore(databaseURL: databaseURL)
    store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset])

    try Data("replacement-with-a-different-size".utf8).write(to: imageURL)
    try FileManager.default.setAttributes([.modificationDate: modificationDate], ofItemAtPath: imageURL.path)

    #expect(store.cachedDimensions(sourceID: source.id, parentPath: root.path).isEmpty)
}

@Test func indexStoreStopsSignatureValidationAfterCancellation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let modificationDate = Date(timeIntervalSince1970: 1_700_000_000)
    let imageURLs = try (0..<3).map { index in
        let url = root.appendingPathComponent("cancel-\(index).jpg")
        try Data(repeating: UInt8(index), count: 8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: modificationDate],
            ofItemAtPath: url.path
        )
        return url
    }
    let source = LibrarySource.favorites(rootURL: root)
    let assets = imageURLs.enumerated().map { index, url in
        LightboxAsset(
            originalName: url.lastPathComponent,
            width: CGFloat(100 + index),
            height: CGFloat(200 + index),
            tags: [],
            sourceURL: url,
            addedAt: modificationDate,
            palette: MockPalette.imported[index % MockPalette.imported.count],
            metadataLoaded: true
        )
    }
    do {
        let seedStore = LightboxIndexStore(databaseURL: databaseURL)
        seedStore.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: assets)
    }

    let expectedSignature = FileContentSignature(
        modificationTime: modificationDate.timeIntervalSince1970,
        fileSize: 8
    )
    let cancelledBeforeReadCounter = TestCounter()
    let cancelledBeforeRead = await Task.detached {
        let store = LightboxIndexStore(
            databaseURL: databaseURL,
            fileSignatureResolver: { _ in
                cancelledBeforeReadCounter.increment()
                return expectedSignature
            }
        )
        withUnsafeCurrentTask { task in
            task?.cancel()
        }
        return store.cachedDimensions(sourceID: source.id, parentPath: root.path)
    }.value

    #expect(cancelledBeforeRead.isEmpty)
    #expect(cancelledBeforeReadCounter.count == 0)

    let cancelledDuringReadCounter = TestCounter()
    let cancelledDuringRead = await Task.detached {
        let store = LightboxIndexStore(
            databaseURL: databaseURL,
            fileSignatureResolver: { _ in
                cancelledDuringReadCounter.increment()
                if cancelledDuringReadCounter.count == 1 {
                    withUnsafeCurrentTask { task in
                        task?.cancel()
                    }
                }
                return expectedSignature
            }
        )
        return store.cachedDimensions(sourceID: source.id, parentPath: root.path)
    }.value

    #expect(cancelledDuringRead.isEmpty)
    #expect(cancelledDuringReadCounter.count == 1)
}

@Test func indexStoreUsesWALJournalMode() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxIndexStoreTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let databaseURL = root.appendingPathComponent("index.sqlite")
    let store = LightboxIndexStore(databaseURL: databaseURL)

    var database: OpaquePointer?
    #expect(sqlite3_open(databaseURL.path, &database) == SQLITE_OK)
    defer {
        sqlite3_close(database)
    }

    var statement: OpaquePointer?
    #expect(sqlite3_prepare_v2(database, "PRAGMA journal_mode;", -1, &statement, nil) == SQLITE_OK)
    defer {
        sqlite3_finalize(statement)
    }

    #expect(sqlite3_step(statement) == SQLITE_ROW)
    let mode = sqlite3_column_text(statement, 0).map { String(cString: $0).lowercased() }
    #expect(mode == "wal")
    _ = store
}

@Test func folderScanValidatesCachedDimensionsAgainstItsOwnListing() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("a.jpg")
    try Data([1]).write(to: url)
    let source = LibrarySource.favorites(rootURL: root)
    let probes = TestCounter()
    let store = LightboxIndexStore(databaseURL: root.appendingPathComponent("index.sqlite")) {
        probes.increment()
        return FileContentSignature(url: $0)
    }
    func scan(_ cached: [String: StoredImageDimensions]) throws -> LightboxAsset {
        let snapshot = LocalImageSource.loadFolderSnapshot(in: root, sourceID: source.id, rootURL: root,
                                                            probeMetadata: false, cachedDimensions: cached)
        return try #require(snapshot.assets.first)
    }
    var asset = try scan([:])
    asset.width = 60
    asset.height = 40
    asset.metadataLoaded = true
    #expect(store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset]))
    let cached = store.cachedDimensions(sourceID: source.id, parentPath: root.path, validateDuringScan: true)
    #expect(probes.count == 0)
    let reused = try scan(cached)
    #expect(reused.metadataLoaded && reused.width == 60 && reused.height == 40)
    try Data([2, 3]).write(to: url)
    #expect(try !scan(cached).metadataLoaded)
    #expect(store.replaceVisibleSnapshot(source: source, folderURL: root, folders: [], assets: [asset]))
    #expect(store.cachedDimensions(sourceID: source.id, parentPath: root.path).isEmpty)
}
