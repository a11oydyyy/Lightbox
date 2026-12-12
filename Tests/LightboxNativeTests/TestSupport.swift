import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

// Foundation 不一定採用 TMPDIR。只收回此測試程序建立的索引目錄。
private let testIndexRoot: URL = {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTestIndexes-\(UUID())", isDirectory: true)
    atexit { try? FileManager.default.removeItem(at: testIndexRoot) }
    return root
}()

final class LightboxTestUserDefaults: UserDefaults {
    private let storageLock = NSLock()
    private var storage: [String: Any] = [:]

    init?(testSuiteName: String = "LightboxTests-\(UUID().uuidString)") {
        super.init(suiteName: testSuiteName)
    }

    override func object(forKey defaultName: String) -> Any? {
        storageLock.withLock { storage[defaultName] }
    }

    override func string(forKey defaultName: String) -> String? {
        object(forKey: defaultName) as? String
    }

    override func data(forKey defaultName: String) -> Data? {
        object(forKey: defaultName) as? Data
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        storageLock.withLock {
            storage[defaultName] = value
        }
    }

    override func removeObject(forKey defaultName: String) {
        _ = storageLock.withLock {
            storage.removeValue(forKey: defaultName)
        }
    }
}

@MainActor
func makeTestAppState(
    indexDatabaseURL: URL? = nil,
    libraryDefaults: UserDefaults? = nil,
    previewDimensionProbe: @escaping @Sendable (URL) -> CGSize? = {
        ImageProbe.dimensions(for: $0)
    },
    searchDimensionProbe: @escaping @Sendable (URL) -> CGSize? = {
        ImageProbe.dimensions(for: $0)
    },
    systemTrashMover: @escaping @Sendable (URL) -> Bool = {
        LightboxLibraryStore.moveToSystemTrash($0) != nil
    },
    finderTagWriter: @escaping @Sendable ([String], URL) -> Bool = {
        FinderTagStore.setColorTags($0, for: $1)
    },
    compareTrayAssetLoader: @escaping @Sendable (URL, CGSize, MockPalette) -> LightboxAsset = { url, fallbackSize, palette in
        let size = ImageProbe.dimensions(for: url) ?? fallbackSize
        return LightboxAsset(
            originalName: url.lastPathComponent,
            width: size.width,
            height: size.height,
            tags: FinderTagStore.colorTags(for: url),
            sourceURL: url,
            addedAt: LocalImageSource.addedDate(for: url) ?? .now,
            contentModifiedAt: LocalImageSource.contentModifiedDate(for: url),
            fileSize: LocalImageSource.fileSize(for: url),
            palette: palette,
            metadataLoaded: true
        )
    },
    fileTransferExecutor: @escaping @Sendable (
        FileTransferRequest,
        @escaping @Sendable (FileTransferProgressUpdate) -> Void
    ) -> FileTransferResult = { request, progress in
        FileTransferService.perform(request, progress: progress)
    }
) -> AppState {
    let databaseURL = indexDatabaseURL ?? testIndexRoot
        .appendingPathComponent("LightboxAppStateTests-\(UUID().uuidString)", isDirectory: true)
        .appendingPathComponent("index.sqlite")
    let defaults = libraryDefaults ?? LightboxTestUserDefaults()!
    return AppState(
        indexDatabaseURL: databaseURL,
        libraryDefaults: defaults,
        previewDimensionProbe: previewDimensionProbe,
        searchDimensionProbe: searchDimensionProbe,
        // These tests only care whether the move happened.
        systemTrashMover: { systemTrashMover($0) ? $0 : nil },
        finderTagWriter: finderTagWriter,
        compareTrayAssetLoader: compareTrayAssetLoader,
        fileTransferExecutor: fileTransferExecutor
    )
}

func previewRouteAsset(
    id: String,
    name: String,
    addedAt: TimeInterval,
    sourceURL: URL? = nil
) -> LightboxAsset {
    LightboxAsset(
        id: id,
        originalName: name,
        width: 120,
        height: 160,
        tags: [],
        sourceURL: sourceURL,
        addedAt: Date(timeIntervalSince1970: addedAt),
        palette: MockPalette.imported[0]
    )
}

func makeTestImage(size: Int = 8) -> NSImage? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return nil
    }

    let image = NSImage(size: NSSize(width: size, height: size))
    image.addRepresentation(bitmap)
    return image
}

final class TestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func increment() {
        lock.lock()
        value += 1
        lock.unlock()
    }
}

@MainActor
func waitForLightboxState(
    timeout: Duration = .seconds(30),
    condition: () -> Bool
) async -> Bool {
    await waitWhile(timeout: timeout) { !condition() }
}

final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = 0

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func increment() {
        lock.lock()
        storedValue += 1
        lock.unlock()
    }
}
