import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func comparisonQualityUsesHigherResolutionThanPreview() async throws {
    #expect(ImageCacheQuality.comparison.maxPixelSize > ImageCacheQuality.preview.maxPixelSize)
    #expect(ImageCacheQuality.preview.maxPixelSize > ImageCacheQuality.thumbnail.maxPixelSize)
}

@Test func thumbnailQualityCoversTwoXMaximumGalleryTileWidth() async throws {
    #expect(ImageCacheQuality.thumbnail.maxPixelSize >= 1024)
}

@Test @MainActor func assetImageDisplayStateKeepsThumbnailDuringQualityUpgrade() throws {
    let assetID = "file:/tmp/lightbox-preview-upgrade.jpg"
    let thumbnail = try #require(makeTestImage(size: 8))
    var state = AssetImageDisplayState(assetID: assetID, image: thumbnail)

    state.prepare(for: assetID, seed: nil)
    #expect(state.image === thumbnail)

    state.applyDecoded(nil, for: assetID)
    #expect(state.image === thumbnail)
}

@Test @MainActor func imageCacheCoalescesDuplicateRequests() async throws {
    let decodeCounter = LockedCounter()
    let cache = ImageCache { _, _ in
        decodeCounter.increment()
        Thread.sleep(forTimeInterval: 0.05)
        return nil
    }
    let url = URL(fileURLWithPath: "/tmp/lightbox-cache-coalesce.jpg")
    var completionCount = 0

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let recordCompletion: @MainActor @Sendable (NSImage?) -> Void = { image in
            #expect(image == nil)
            completionCount += 1
            if completionCount == 2 {
                continuation.resume()
            }
        }

        _ = cache.image(for: url, quality: .thumbnail, completion: recordCompletion)
        _ = cache.image(for: url, quality: .thumbnail, completion: recordCompletion)
    }

    #expect(decodeCounter.value == 1)
}

@Test @MainActor func galleryScrollReusesSharperThumbnailWithoutDecodingAgain() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("photo.jpg")
    try Data("original".utf8).write(to: url)
    let signature = try #require(FileContentSignature(url: url))
    let image = try #require(makeTestImage(size: 64))
    let counter = LockedCounter()
    let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: root.appendingPathComponent("cache"))) { _, _ in
        counter.increment()
        return image
    }
    defer { cache.waitForPendingDiskWrites() }
    for quality in [ImageCacheQuality.thumbnail, .thumbnailFast, .thumbnailBalanced, .thumbnail] {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            _ = cache.image(for: url, quality: quality, knownFileSignature: signature) { result in
                #expect(result === image)
                continuation.resume()
            }
        }
    }
    #expect(counter.value == 1)
    // A same-path replacement must still invalidate every quality of the old image.
    try Data("replacement with new pixels".utf8).write(to: url, options: .atomic)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: url, quality: .thumbnailFast, knownFileSignature: signature) { _ in
            continuation.resume()
        }
    }
    #expect(counter.value == 2)
}

@Test @MainActor func galleryQualityUpgradeDoesNotTreatSmallCachedImageAsComplete() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("photo.jpg")
    try Data("source".utf8).write(to: url)
    let small = try #require(makeTestImage(size: 8))
    let sharp = try #require(makeTestImage(size: 64))
    let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: root.appendingPathComponent("cache"))) { _, quality in
        quality == .thumbnailFast ? small : sharp
    }
    defer { cache.waitForPendingDiskWrites() }
    for quality in [ImageCacheQuality.thumbnailFast, .thumbnail] {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            _ = cache.image(for: url, quality: quality) { result in
                #expect(result?.size.width == (quality == .thumbnailFast ? 8 : 64))
                continuation.resume()
            }
        }
    }
    #expect(cache.bestCachedImage(for: url, quality: .thumbnailFast,
        knownFileSignature: FileContentSignature(url: url)) === sharp)
}

@Test @MainActor func imageCacheReloadsFileReplacedAtSamePathWhenKnownSignatureIsStale() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg")
    try Data("first".utf8).write(to: sourceURL)
    let originalSignature = try #require(FileContentSignature(url: sourceURL))
    let firstImage = try #require(makeTestImage(size: 8))
    let replacementImage = try #require(makeTestImage(size: 16))
    let decodeCounter = LockedCounter()
    let cache = ImageCache { _, _ in
        decodeCounter.increment()
        return decodeCounter.value == 1 ? firstImage : replacementImage
    }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: originalSignature
        ) { image in
            #expect(image?.size.width == 8)
            continuation.resume()
        }
    }

    try Data("replacement-with-a-different-size".utf8).write(to: sourceURL)

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: originalSignature
        ) { image in
            #expect(image?.size.width == 16)
            continuation.resume()
        }
    }
    #expect(decodeCounter.value == 2)
}

@Test @MainActor func imageCacheReloadsAtomicReplacementWithSameSizeAndModificationTime() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg")
    let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    try Data("first".utf8).write(to: sourceURL)
    try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: sourceURL.path)
    let originalSignature = try #require(FileContentSignature(url: sourceURL))
    let firstImage = try #require(makeTestImage(size: 8))
    let replacementImage = try #require(makeTestImage(size: 16))
    let decodeCounter = LockedCounter()
    let cache = ImageCache { _, _ in
        decodeCounter.increment()
        return decodeCounter.value == 1 ? firstImage : replacementImage
    }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: originalSignature
        ) { image in
            #expect(image?.size.width == 8)
            continuation.resume()
        }
    }

    try Data("other".utf8).write(to: sourceURL, options: .atomic)
    try FileManager.default.setAttributes([.modificationDate: fixedDate], ofItemAtPath: sourceURL.path)
    let replacementSignature = try #require(FileContentSignature(url: sourceURL))
    #expect(replacementSignature.fileSize == originalSignature.fileSize)
    #expect(replacementSignature.modificationTime == originalSignature.modificationTime)
    #expect(replacementSignature.cacheKeyComponent != originalSignature.cacheKeyComponent)

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: originalSignature
        ) { image in
            #expect(image?.size.width == 16)
            continuation.resume()
        }
    }
    #expect(decodeCounter.value == 2)
}

@Test @MainActor func imageCacheDoesNotCoalescePendingRequestsAcrossFileSignatures() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg")
    try Data("first".utf8).write(to: sourceURL)
    let image = try #require(makeTestImage())
    let decodeCounter = LockedCounter()
    let cache = ImageCache(
        decodeImage: { _, _ in
            decodeCounter.increment()
            Thread.sleep(forTimeInterval: 0.1)
            return image
        },
        fileSignature: { _ in nil }
    )
    let firstSignature = FileContentSignature(modificationTime: 100, fileSize: 5)
    let replacementSignature = FileContentSignature(modificationTime: 101, fileSize: 33)
    var completionCount = 0

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let completion: @MainActor @Sendable (NSImage?) -> Void = { decodedImage in
            #expect(decodedImage != nil)
            completionCount += 1
            if completionCount == 2 {
                continuation.resume()
            }
        }

        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: firstSignature,
            completion: completion
        )
        try? Data("replacement-with-a-different-size".utf8).write(to: sourceURL)
        _ = cache.image(
            for: sourceURL,
            quality: .preview,
            knownFileSignature: replacementSignature,
            completion: completion
        )
    }

    #expect(decodeCounter.value == 2)
}

@Test @MainActor func imageCacheValidatesKnownFileSignatureOffMainThread() async throws {
    let signatureResolveCounter = LockedCounter()
    let resolverRanOnMainThread = LockedFlag()
    let image = try #require(makeTestImage())
    let knownSignature = FileContentSignature(modificationTime: 100, fileSize: 200)
    let cache = ImageCache(
        decodeImage: { _, _ in image },
        fileSignature: { _ in
            signatureResolveCounter.increment()
            resolverRanOnMainThread.record(Thread.isMainThread)
            return knownSignature
        }
    )
    let missingURL = URL(fileURLWithPath: "/tmp/lightbox-known-signature-\(UUID().uuidString).jpg")

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: missingURL,
            quality: .preview,
            knownFileSignature: knownSignature
        ) { decodedImage in
            #expect(decodedImage != nil)
            continuation.resume()
        }
    }

    #expect(signatureResolveCounter.value == 1)
    #expect(!resolverRanOnMainThread.value)
    #expect(cache.bestCachedImage(
        for: missingURL,
        quality: .preview,
        knownFileSignature: knownSignature
    ) != nil)
    #expect(signatureResolveCounter.value == 1)

    #expect(cache.bestCachedImage(for: missingURL, quality: .preview) == nil)
    #expect(signatureResolveCounter.value == 1)
}

@Test @MainActor func imageCacheKeepsDecodedThumbnailReachableThroughKnownSignature() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }
    let image = try #require(makeTestImage(size: 12))
    let knownSignature = FileContentSignature(modificationTime: 100, fileSize: 200)
    let resolvedSignature = FileContentSignature(
        modificationTime: 100,
        fileSize: 200,
        fileSystemIdentifier: "1:2",
        statusChangeTime: 101
    )
    let cache = ImageCache(
        diskCache: ThumbnailDiskCache(folder: root.appendingPathComponent("thumbnails", isDirectory: true)),
        decodeImage: { _, _ in image },
        fileSignature: { _ in resolvedSignature }
    )
    defer { cache.waitForPendingDiskWrites() }
    let url = root.appendingPathComponent("source.jpg")

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(
            for: url,
            quality: .thumbnail,
            knownFileSignature: knownSignature
        ) { decodedImage in
            #expect(decodedImage?.size.width == 12)
            continuation.resume()
        }
    }

    #expect(cache.bestCachedImage(
        for: url,
        quality: .preview,
        knownFileSignature: knownSignature
    )?.size.width == 12)
}

@Test @MainActor func assetImageRequestIdentityUsesContentModificationTimeInsteadOfAddedDate() async throws {
    let addedAt = Date(timeIntervalSince1970: 50)
    let sourceURL = URL(fileURLWithPath: "/tmp/lightbox-same-path.jpg")
    let original = LightboxAsset(
        originalName: sourceURL.lastPathComponent,
        width: 100,
        height: 100,
        tags: [],
        sourceURL: sourceURL,
        addedAt: addedAt,
        contentModifiedAt: Date(timeIntervalSince1970: 100),
        fileSize: 200,
        palette: MockPalette.imported[0]
    )
    var replacement = original
    replacement.contentModifiedAt = Date(timeIntervalSince1970: 101)

    #expect(replacement.addedAt == original.addedAt)
    #expect(replacement.fileSize == original.fileSize)
    #expect(AssetImageView.knownFileSignature(for: replacement) != AssetImageView.knownFileSignature(for: original))
    #expect(
        AssetImageView.imageRequestIdentity(for: replacement, quality: .preview, loadsImage: true)
            != AssetImageView.imageRequestIdentity(for: original, quality: .preview, loadsImage: true)
    )
}

@Test func imageCacheThumbnailPromotionRulesExcludePreviewAndComparison() async throws {
    #expect(ImageCache.shouldAttach(requested: .thumbnailFast, toPending: .thumbnail))
    #expect(ImageCache.shouldAttach(requested: .thumbnailBalanced, toPending: .thumbnail))
    #expect(!ImageCache.shouldAttach(requested: .thumbnail, toPending: .thumbnailFast))

    #expect(ImageCache.shouldPromote(pending: .thumbnailFast, to: .thumbnail))
    #expect(ImageCache.shouldPromote(pending: .thumbnailBalanced, to: .thumbnail))
    #expect(!ImageCache.shouldPromote(pending: .thumbnail, to: .thumbnailFast))

    #expect(!ImageCache.shouldAttach(requested: .thumbnail, toPending: .preview))
    #expect(!ImageCache.shouldPromote(pending: .thumbnail, to: .preview))
    #expect(!ImageCache.shouldPromote(pending: .preview, to: .comparison))
}

@Test func thumbnailDiskCacheKeysIncludeFileSignatureAndQuality() async throws {
    let url = URL(fileURLWithPath: "/tmp/lightbox-cache-source.jpg")
    let original = FileContentSignature(modificationTime: 100, fileSize: 20)
    let changedSize = FileContentSignature(modificationTime: 100, fileSize: 21)
    let changedTime = FileContentSignature(modificationTime: 101, fileSize: 20)

    let originalKey = ThumbnailDiskCache.cacheKey(for: url, quality: .thumbnailFast, signature: original)

    #expect(originalKey == ThumbnailDiskCache.cacheKey(for: url, quality: .thumbnailFast, signature: original))
    #expect(originalKey != ThumbnailDiskCache.cacheKey(for: url, quality: .thumbnailBalanced, signature: original))
    #expect(originalKey != ThumbnailDiskCache.cacheKey(for: url, quality: .thumbnailFast, signature: changedSize))
    #expect(originalKey != ThumbnailDiskCache.cacheKey(for: url, quality: .thumbnailFast, signature: changedTime))
}

@Test func thumbnailDiskCacheStoresOnlyThumbnailQualities() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg", isDirectory: false)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("source".utf8).write(to: sourceURL)

    let cache = ThumbnailDiskCache(folder: root.appendingPathComponent("thumbnails", isDirectory: true))
    let image = try #require(makeTestImage())

    cache.store(image, for: sourceURL, quality: .thumbnailFast)

    #expect(cache.image(for: sourceURL, quality: .thumbnailFast) != nil)
    #expect(cache.cacheURL(for: sourceURL, quality: .preview) == nil)
}

@Test func thumbnailDiskCachePrunesOldestFilesWhenOverLimit() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let oldestURL = root.appendingPathComponent("oldest.jpg")
    let middleURL = root.appendingPathComponent("middle.jpg")
    let newestURL = root.appendingPathComponent("newest.jpg")
    let files = [oldestURL, middleURL, newestURL]
    let futureDate = Date().addingTimeInterval(600)
    for (index, url) in files.enumerated() {
        try Data(repeating: UInt8(index), count: 60).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: futureDate.addingTimeInterval(TimeInterval(index))],
            ofItemAtPath: url.path
        )
    }

    let cache = ThumbnailDiskCache(
        folder: root,
        maxDiskBytes: 100,
        pruneInterval: 3600
    )
    cache.pruneIfNeeded(force: true)

    #expect(!FileManager.default.fileExists(atPath: oldestURL.path))
    #expect(!FileManager.default.fileExists(atPath: middleURL.path))
    #expect(FileManager.default.fileExists(atPath: newestURL.path))
}

@Test @MainActor func imageCacheMemoryResetKeepsThumbnailDiskCache() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg", isDirectory: false)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("source".utf8).write(to: sourceURL)

    let diskCache = ThumbnailDiskCache(folder: root.appendingPathComponent("thumbnails", isDirectory: true))
    let image = try #require(makeTestImage())
    let cache = ImageCache(diskCache: diskCache) { _, _ in image }
    defer { cache.waitForPendingDiskWrites() }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .thumbnailFast) { decodedImage in
            #expect(decodedImage != nil)
            continuation.resume()
        }
    }
    await Task.detached { cache.waitForPendingDiskWrites() }.value
    #expect(diskCache.image(for: sourceURL, quality: .thumbnailFast) != nil)

    cache.removeMemoryObjects(reason: "test")

    #expect(diskCache.image(for: sourceURL, quality: .thumbnailFast) != nil)
}

@Test @MainActor func imageCacheThumbnailMemoryResetKeepsPreviewAndComparisonCaches() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg", isDirectory: false)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("source".utf8).write(to: sourceURL)
    let sourceSignature = try #require(FileContentSignature(url: sourceURL))

    let thumbnailImage = try #require(makeTestImage(size: 8))
    let previewImage = try #require(makeTestImage(size: 24))
    let comparisonImage = try #require(makeTestImage(size: 16))
    let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: root.appendingPathComponent("thumbnails", isDirectory: true))) { _, quality in
        switch quality {
        case .preview:
            previewImage
        case .comparison:
            comparisonImage
        default:
            thumbnailImage
        }
    }
    defer { cache.waitForPendingDiskWrites() }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .thumbnailFast) { decodedImage in
            #expect(decodedImage?.size.width == 8)
            continuation.resume()
        }
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .preview) { decodedImage in
            #expect(decodedImage?.size.width == 24)
            continuation.resume()
        }
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .comparison) { decodedImage in
            #expect(decodedImage?.size.width == 16)
            continuation.resume()
        }
    }

    cache.removeThumbnailMemoryObjects(reason: "test")

    #expect(cache.bestCachedImage(
        for: sourceURL,
        quality: .thumbnailFast,
        knownFileSignature: sourceSignature
    ) == nil)
    #expect(cache.bestCachedImage(
        for: sourceURL,
        quality: .preview,
        knownFileSignature: sourceSignature
    )?.size.width == 24)
    #expect(cache.bestCachedImage(
        for: sourceURL,
        quality: .comparison,
        knownFileSignature: sourceSignature
    )?.size.width == 16)
}

@Test @MainActor func imageCacheSourceMemoryResetClearsComparisonButKeepsPreviewCache() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let sourceURL = root.appendingPathComponent("source.jpg", isDirectory: false)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data("source".utf8).write(to: sourceURL)
    let sourceSignature = try #require(FileContentSignature(url: sourceURL))

    let thumbnailImage = try #require(makeTestImage(size: 8))
    let previewImage = try #require(makeTestImage(size: 24))
    let comparisonImage = try #require(makeTestImage(size: 16))
    let comparisonDecodeCount = TestCounter()
    let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: root.appendingPathComponent("thumbnails", isDirectory: true))) { _, quality in
        switch quality {
        case .preview:
            return previewImage
        case .comparison:
            comparisonDecodeCount.increment()
            return comparisonImage
        default:
            return thumbnailImage
        }
    }
    defer { cache.waitForPendingDiskWrites() }

    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .thumbnailFast) { decodedImage in
            #expect(decodedImage?.size.width == 8)
            continuation.resume()
        }
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .preview) { decodedImage in
            #expect(decodedImage?.size.width == 24)
            continuation.resume()
        }
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .comparison) { decodedImage in
            #expect(decodedImage?.size.width == 16)
            continuation.resume()
        }
    }
    #expect(comparisonDecodeCount.count == 1)

    cache.removeSourceMemoryObjects(reason: "test")

    #expect(cache.bestCachedImage(
        for: sourceURL,
        quality: .thumbnailFast,
        knownFileSignature: sourceSignature
    ) == nil)
    #expect(cache.bestCachedImage(
        for: sourceURL,
        quality: .preview,
        knownFileSignature: sourceSignature
    )?.size.width == 24)
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        _ = cache.image(for: sourceURL, quality: .comparison) { decodedImage in
            #expect(decodedImage?.size.width == 16)
            continuation.resume()
        }
    }
    #expect(comparisonDecodeCount.count == 2)
}

@Test func imageCacheTelemetrySummarizesThumbnailHitRate() async throws {
    let telemetry = ImageCacheTelemetry(summaryInterval: 2)

    #expect(telemetry.record(.memoryHit, quality: .preview) == nil)

    let first = try #require(telemetry.record(.memoryHit, quality: .thumbnailFast))
    #expect(first.total == 1)
    #expect(first.memoryHits == 1)
    #expect(abs(first.hitRate - 1.0) < 0.001)

    let second = try #require(telemetry.record(.decoded, quality: .thumbnailFast))
    #expect(second.total == 2)
    #expect(second.decoded == 1)
    #expect(abs(second.hitRate - 0.5) < 0.001)
}

@Test func imageDecodePriorityMapsLowPriorityWorkToUtilityQoS() async throws {
    #expect(ImageDecodePriority.high.qualityOfService == .userInitiated)
    #expect(ImageDecodePriority.normal.qualityOfService == .userInitiated)
    #expect(ImageDecodePriority.low.qualityOfService == .utility)
}

@Test func imageProbeSwapsDimensionsForRotatedOrientations() async throws {
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 5) == CGSize(width: 2000, height: 3000))
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 6) == CGSize(width: 2000, height: 3000))
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 7) == CGSize(width: 2000, height: 3000))
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 8) == CGSize(width: 2000, height: 3000))
}

@Test func imageProbeKeepsDimensionsForNonRotatedOrientations() async throws {
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: nil) == CGSize(width: 3000, height: 2000))
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 1) == CGSize(width: 3000, height: 2000))
    #expect(ImageProbe.displaySize(pixelWidth: 3000, pixelHeight: 2000, orientation: 3) == CGSize(width: 3000, height: 2000))
}

@Test func fastThumbnailOptionsPreferEmbeddedPreviews() async throws {
    let options = ImageCache.thumbnailCreationOptions(
        maxPixelSize: 512,
        prefersEmbeddedPreview: ImageCacheQuality.thumbnailFast.prefersEmbeddedPreview
    )

    #expect(options[kCGImageSourceCreateThumbnailFromImageIfAbsent] as? Bool == true)
    #expect(options[kCGImageSourceCreateThumbnailFromImageAlways] == nil)
    #expect(options[kCGImageSourceThumbnailMaxPixelSize] as? Int == 512)
    #expect(options[kCGImageSourceShouldCache] as? Bool == false)
    #expect(options[kCGImageSourceShouldCacheImmediately] as? Bool == true)
}

@Test func visibleThumbnailOptionsForceFullImageDownsample() async throws {
    let options = ImageCache.thumbnailCreationOptions(
        maxPixelSize: 1024,
        prefersEmbeddedPreview: ImageCacheQuality.thumbnail.prefersEmbeddedPreview
    )

    #expect(options[kCGImageSourceCreateThumbnailFromImageAlways] as? Bool == true)
    #expect(options[kCGImageSourceCreateThumbnailFromImageIfAbsent] == nil)
    #expect(options[kCGImageSourceThumbnailMaxPixelSize] as? Int == 1024)
    #expect(options[kCGImageSourceShouldCache] as? Bool == false)
    #expect(options[kCGImageSourceShouldCacheImmediately] as? Bool == true)
}

@Test func imageSourceOptionsAvoidImageIOPersistentCache() async throws {
    let options = ImageCache.imageSourceOptions()

    #expect(options[kCGImageSourceShouldCache] as? Bool == false)
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue = false

    var value: Bool {
        lock.lock()
        defer { lock.unlock() }
        return storedValue
    }

    func record(_ value: Bool) {
        lock.lock()
        storedValue = storedValue || value
        lock.unlock()
    }
}
