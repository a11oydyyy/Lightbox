@preconcurrency import Foundation
@preconcurrency import AppKit
import CryptoKit
import ImageIO
import OSLog

final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()
    private nonisolated static let logger = Logger(subsystem: "io.github.a11oydyyy.Lightbox", category: "ImageDecode")

    private let cache = NSCache<NSString, CachedImageEntry>()
    private let previewCache = NSCache<NSString, CachedImageEntry>()
    private let comparisonCache = NSCache<NSString, CachedImageEntry>()
    private var decodeQueue: OperationQueue
    private let previewDecodeQueue: OperationQueue
    private let memoryProfile: ImageCacheMemoryProfile
    private let generationLock = NSLock()
    private let requestLock = NSLock()
    private var generation = 0
    private var requestSerial = 0
    private var signatureResolutionSerial = 0
    private var pendingDecodes: [String: PendingDecode] = [:]
    private let diskCache: ThumbnailDiskCache
    private let diskWriter: ThumbnailWriteScheduler
    private let telemetry = ImageCacheTelemetry()
    private let fileSignature: @Sendable (URL) -> FileContentSignature?
    private let decodeImage: @Sendable (URL, ImageCacheQuality) -> NSImage?

    init(
        diskCache: ThumbnailDiskCache = ThumbnailDiskCache(),
        diskWriter: ThumbnailWriteScheduler? = nil,
        memoryProfile: ImageCacheMemoryProfile = .current,
        decodeImage: @escaping @Sendable (URL, ImageCacheQuality) -> NSImage? = ImageCache.downsampledImage,
        fileSignature: @escaping @Sendable (URL) -> FileContentSignature? = { FileContentSignature(url: $0) }
    ) {
        self.diskCache = diskCache
        self.diskWriter = diskWriter ?? ThumbnailWriteScheduler(
            store: { image, url, quality, signature in
                diskCache.store(image, for: url, quality: quality, signature: signature)
            },
            removeAll: { diskCache.removeAll() }
        )
        self.decodeImage = decodeImage
        self.fileSignature = fileSignature
        self.memoryProfile = memoryProfile
        decodeQueue = Self.makeDecodeQueue(memoryProfile: memoryProfile)
        previewDecodeQueue = OperationQueue()
        previewDecodeQueue.name = "Lightbox.PreviewDecode"
        previewDecodeQueue.qualityOfService = .userInitiated
        previewDecodeQueue.maxConcurrentOperationCount = memoryProfile.previewDecodeConcurrency
        cache.countLimit = memoryProfile.thumbnailCountLimit
        cache.totalCostLimit = memoryProfile.thumbnailTotalCostLimit
        previewCache.countLimit = memoryProfile.previewCountLimit
        previewCache.totalCostLimit = memoryProfile.previewTotalCostLimit
        comparisonCache.countLimit = memoryProfile.comparisonCountLimit
        comparisonCache.totalCostLimit = memoryProfile.comparisonTotalCostLimit
    }

    func removeAll() {
        let (nextGeneration, pending) = resetDecodeQueue()
        cache.removeAllObjects()
        previewCache.removeAllObjects()
        comparisonCache.removeAllObjects()
        diskWriter.removeAll()
        telemetry.reset()
        Self.logger.info("cache clear generation=\(nextGeneration) cancelledPending=\(pending)")
    }

    // Use only when the caller explicitly needs completed disk persistence.
    func waitForPendingDiskWrites() {
        diskWriter.waitUntilIdle()
    }

    func removeMemoryObjects(reason: String) {
        let (nextGeneration, pending) = resetDecodeQueue()
        cache.removeAllObjects()
        previewCache.removeAllObjects()
        comparisonCache.removeAllObjects()
        telemetry.reset()
        Self.logger.info("memory cache clear reason=\(reason, privacy: .public) generation=\(nextGeneration) cancelledPending=\(pending)")
    }

    func removeThumbnailMemoryObjects(reason: String) {
        let (nextGeneration, pending) = resetDecodeQueue()
        cache.removeAllObjects()
        telemetry.reset()
        Self.logger.info("thumbnail memory cache clear reason=\(reason, privacy: .public) generation=\(nextGeneration) cancelledPending=\(pending)")
    }

    func removeSourceMemoryObjects(reason: String) {
        let (nextGeneration, pending) = resetDecodeQueue()
        cache.removeAllObjects()
        comparisonCache.removeAllObjects()
        telemetry.reset()
        Self.logger.info("source memory cache clear reason=\(reason, privacy: .public) generation=\(nextGeneration) cancelledPending=\(pending)")
    }

    func cancelOutstandingRequests(reason: String) {
        let (nextGeneration, pending) = resetDecodeQueue()
        Self.logger.info("decode queue reset reason=\(reason, privacy: .public) generation=\(nextGeneration) cancelledPending=\(pending)")
    }

    private func resetDecodeQueue() -> (generation: Int, pending: Int) {
        generationLock.lock()
        generation += 1
        let nextGeneration = generation
        generationLock.unlock()
        requestLock.lock()
        let pendingSubscriberCount = pendingDecodes.values.reduce(0) { $0 + $1.completions.count }
        pendingDecodes.removeAll()
        requestLock.unlock()
        let pending = max(decodeQueue.operationCount + previewDecodeQueue.operationCount, pendingSubscriberCount)
        decodeQueue.cancelAllOperations()
        previewDecodeQueue.cancelAllOperations()
        return (nextGeneration, pending)
    }

    private static func makeDecodeQueue(memoryProfile: ImageCacheMemoryProfile = .current) -> OperationQueue {
        let queue = OperationQueue()
        queue.name = "Lightbox.ImageDecode"
        queue.qualityOfService = .default
        // Reserve two bounded slots for preview I/O, including rapid switches.
        // Cancelling a thumbnail cannot interrupt an ImageIO call already
        // blocked on a slow volume. Total decode concurrency stays unchanged.
        queue.maxConcurrentOperationCount = memoryProfile.thumbnailDecodeConcurrency
        return queue
    }

    @MainActor
    @discardableResult
    func image(
        for url: URL,
        quality: ImageCacheQuality,
        knownFileSignature: FileContentSignature? = nil,
        priority: ImageDecodePriority = .normal,
        completion: @escaping @MainActor @Sendable (NSImage?) -> Void
    ) -> ImageCacheRequest? {
        // Asset metadata is a hint. The current signature is resolved on the decode queue so
        // external volumes can detect same-path replacements without blocking the main actor.
        let pendingKey = cacheKey(for: url, quality: quality, signature: knownFileSignature)

        let requestGeneration = currentGeneration()
        let diskWriteGeneration = diskWriter.currentGeneration
        let requestID = nextRequestID()
        let subscriberID = UUID()
        let filePath = url.standardizedFileURL.path
        var inheritedCompletions: [UUID: @MainActor @Sendable (NSImage?) -> Void] = [:]
        var operationsToCancel: [Operation] = []
        var effectivePriority = priority
        requestLock.lock()
        if var pendingDecode = pendingDecodes[pendingKey],
           pendingDecode.generation == requestGeneration {
            pendingDecode.completions[subscriberID] = completion
            promotePendingDecode(&pendingDecode, to: priority)
            let subscriberCount = pendingDecode.completions.count
            pendingDecodes[pendingKey] = pendingDecode
            requestLock.unlock()
            if requestID <= 8 || subscriberCount >= 4 {
                Self.logger.info("decode coalesced id=\(requestID) generation=\(requestGeneration) quality=\(quality.rawValue, privacy: .public) subscribers=\(subscriberCount) file=\(url.lastPathComponent, privacy: .public)")
            }
            return requestHandle(for: subscriberID)
        }

        if let preferred = pendingDecodes.first(where: { _, pending in
            pending.generation == requestGeneration
                && pending.filePath == filePath
                && pending.fileSignature == knownFileSignature
                && Self.shouldAttach(requested: quality, toPending: pending.quality)
        }) {
            var pendingDecode = preferred.value
            pendingDecode.completions[subscriberID] = completion
            promotePendingDecode(&pendingDecode, to: priority)
            let subscriberCount = pendingDecode.completions.count
            pendingDecodes[preferred.key] = pendingDecode
            requestLock.unlock()
            if requestID <= 8 || subscriberCount >= 4 {
                Self.logger.info("decode coalesced-up id=\(requestID) generation=\(requestGeneration) requested=\(quality.rawValue, privacy: .public) pending=\(pendingDecode.quality.rawValue, privacy: .public) subscribers=\(subscriberCount) file=\(url.lastPathComponent, privacy: .public)")
            }
            return requestHandle(for: subscriberID)
        }

        let promotionKeys = pendingDecodes.compactMap { pendingKey, pending -> String? in
            guard pending.generation == requestGeneration,
                  pending.filePath == filePath,
                  pending.fileSignature == knownFileSignature,
                  Self.shouldPromote(pending: pending.quality, to: quality)
            else {
                return nil
            }

            return pendingKey
        }

        for promotionKey in promotionKeys {
            guard let promoted = pendingDecodes.removeValue(forKey: promotionKey) else { continue }
            inheritedCompletions.merge(promoted.completions) { current, _ in current }
            if promoted.priority.queuePriority.rawValue > effectivePriority.queuePriority.rawValue {
                effectivePriority = promoted.priority
            }
            operationsToCancel.append(promoted.operation)
        }
        // Keep subscriber migration and replacement registration atomic for request handles.
        if !inheritedCompletions.isEmpty {
            Self.logger.info("decode promote id=\(requestID) generation=\(requestGeneration) quality=\(quality.rawValue, privacy: .public) inherited=\(inheritedCompletions.count) cancelled=\(operationsToCancel.count) file=\(url.lastPathComponent, privacy: .public)")
        }

        let operation = BlockOperation()
        let pendingToken = UUID()
        operation.queuePriority = effectivePriority.queuePriority
        operation.qualityOfService = effectivePriority.qualityOfService
        let queuedAt = Date()
        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self else { return }
            let startedAt = Date()

            let decodeResult: (
                image: NSImage?,
                cacheSource: ImageCacheTelemetrySource,
                resolvedSignature: FileContentSignature?,
                signatureResolutionOrder: Int,
                fileUnchangedDuringDecode: Bool
            )? = autoreleasepool {
                guard operation?.isCancelled == false,
                      self.currentGeneration() == requestGeneration
                else {
                    return nil
                }

                let currentSignature = self.fileSignature(url)
                let signatureResolutionOrder = self.nextSignatureResolutionOrder()
                // A completed sharper thumbnail satisfies a lighter scroll request too.
                // Resolve the current signature first so replacements cannot reuse old pixels.
                let memoryImage = quality.sufficientCacheLookupOrder.lazy.compactMap { candidate in
                    let entry = self.cachedEntry(for: url, quality: candidate)
                    return entry?.resolvedSignature == currentSignature ? entry?.image : nil
                }.first
                // The exact tier's entry first, then a sharper one: a whole-image format is
                // saved once, as the sharp tier, whichever tier first asked.
                let diskImage = memoryImage == nil && quality.usesDiskCache
                    ? quality.diskLookupOrder.lazy.compactMap {
                        self.diskCache.image(for: url, quality: $0, signature: currentSignature)
                    }.first
                    : nil
                guard operation?.isCancelled == false,
                      self.currentGeneration() == requestGeneration
                else {
                    return nil
                }

                let image = memoryImage ?? diskImage ?? self.decodeImage(url, quality)
                guard operation?.isCancelled == false,
                      self.currentGeneration() == requestGeneration
                else {
                    return nil
                }

                let cacheSource: ImageCacheTelemetrySource
                if memoryImage != nil {
                    cacheSource = .memoryHit
                } else if diskImage != nil {
                    cacheSource = .diskHit
                } else if image != nil {
                    cacheSource = .decoded
                } else {
                    cacheSource = .failure
                }

                // A file another program is still writing changes while it is read. What was
                // decoded from it may be partial: show it, but do not keep it past this signature.
                // Only a recently modified file can still be growing; an old one costs no second stat.
                let mayBeGrowing = currentSignature.map { Date().timeIntervalSince1970 - $0.modificationTime < 5 } ?? false
                let unchanged = cacheSource != .decoded || !mayBeGrowing || self.fileSignature(url) == currentSignature
                return (image, cacheSource, currentSignature, signatureResolutionOrder, unchanged)
            }
            guard let decodeResult else { return }
            if let snapshot = self.telemetry.record(decodeResult.cacheSource, quality: quality) {
                Self.logThumbnailCacheSummary(snapshot)
            }
            let finishedAt = Date()
            let waitSeconds = startedAt.timeIntervalSince(queuedAt)
            let decodeSeconds = finishedAt.timeIntervalSince(startedAt)
            let shouldLog = requestID <= 8 || decodeResult.image == nil || waitSeconds > 0.75 || decodeSeconds > 0.55
            let cacheSourceName: String
            switch decodeResult.cacheSource {
            case .memoryHit:
                cacheSourceName = "memory"
            case .diskHit:
                cacheSourceName = "disk"
            case .decoded:
                cacheSourceName = "decode"
            case .failure:
                cacheSourceName = "failure"
            }

            Task { @MainActor in
                guard self.currentGeneration() == requestGeneration else {
                    if shouldLog {
                        Self.logger.info("decode drop id=\(requestID) generation=\(requestGeneration) currentGeneration=\(self.currentGeneration()) file=\(url.lastPathComponent, privacy: .public)")
                    }
                    return
                }
                let image = decodeResult.image
                if let image {
                    // A decode that came out sharper than the tier asked for (a whole-image
                    // format) is kept as the sharp tier, which satisfies this one too.
                    var storedQuality = quality
                    if case .decoded = decodeResult.cacheSource, let rank = quality.thumbnailRank,
                       rank < (ImageCacheQuality.thumbnail.thumbnailRank ?? rank),
                       max(image.size.width, image.size.height) > CGFloat(quality.maxPixelSize) + 1 {
                        storedQuality = .thumbnail
                    }
                    self.store(
                        image,
                        for: url,
                        quality: storedQuality,
                        resolvedSignature: decodeResult.resolvedSignature,
                        knownSignature: knownFileSignature,
                        signatureResolutionOrder: decodeResult.signatureResolutionOrder
                    )
                    if storedQuality.usesDiskCache, case .decoded = decodeResult.cacheSource,
                       decodeResult.fileUnchangedDuringDecode,
                       let signature = decodeResult.resolvedSignature {
                        self.diskWriter.enqueue(
                            image, for: url, quality: storedQuality, signature: signature,
                            expectedGeneration: diskWriteGeneration
                        )
                    }
                }
                let completions = self.finishPendingDecode(
                    key: pendingKey,
                    generation: requestGeneration,
                    token: pendingToken
                )
                if shouldLog {
                    Self.logger.info("decode complete id=\(requestID) quality=\(quality.rawValue, privacy: .public) priority=\(priority.logName, privacy: .public) source=\(cacheSourceName, privacy: .public) success=\(image != nil) subscribers=\(completions.count) wait=\(waitSeconds, format: .fixed(precision: 2))s decode=\(decodeSeconds, format: .fixed(precision: 2))s pending=\(self.decodeQueue.operationCount) file=\(url.lastPathComponent, privacy: .public)")
                }
                for completion in completions {
                    completion(image)
                }
            }
        }
        let pending = decodeQueue.operationCount
        if requestID <= 8 || pending >= 96 {
            Self.logger.info("decode enqueue id=\(requestID) generation=\(requestGeneration) quality=\(quality.rawValue, privacy: .public) priority=\(priority.logName, privacy: .public) pendingBefore=\(pending) file=\(url.lastPathComponent, privacy: .public)")
        }
        if pending >= 48 && (pending % 48 == 0 || pending >= 144) {
            Self.logger.info("decode backlog pending=\(pending) quality=\(quality.rawValue, privacy: .public) priority=\(priority.logName, privacy: .public)")
        }
        inheritedCompletions[subscriberID] = completion
        pendingDecodes[pendingKey] = PendingDecode(
            generation: requestGeneration,
            token: pendingToken,
            operation: operation,
            quality: quality,
            priority: effectivePriority,
            filePath: filePath,
            fileSignature: knownFileSignature,
            completions: inheritedCompletions
        )
        requestLock.unlock()
        for operationToCancel in operationsToCancel {
            operationToCancel.cancel()
        }
        (quality == .preview ? previewDecodeQueue : decodeQueue).addOperation(operation)
        return requestHandle(for: subscriberID)
    }

    private func requestHandle(for subscriberID: UUID) -> ImageCacheRequest {
        ImageCacheRequest(
            cancellation: { [weak self] in
                self?.cancelPendingSubscriber(subscriberID: subscriberID)
            },
            priorityUpdate: { [weak self] priority in
                self?.updatePendingSubscriberPriority(subscriberID: subscriberID, priority: priority)
            }
        )
    }

    private func updatePendingSubscriberPriority(subscriberID: UUID, priority: ImageDecodePriority) {
        requestLock.lock()
        defer { requestLock.unlock() }
        guard let entry = pendingDecodes.first(where: { $0.value.completions[subscriberID] != nil }) else { return }
        var pendingDecode = entry.value
        promotePendingDecode(&pendingDecode, to: priority)
        pendingDecodes[entry.key] = pendingDecode
    }

    // Called under requestLock. Raising priority preserves the existing decode and subscribers.
    private func promotePendingDecode(_ pending: inout PendingDecode, to priority: ImageDecodePriority) {
        guard priority.queuePriority.rawValue > pending.priority.queuePriority.rawValue else { return }
        pending.priority = priority
        pending.operation.queuePriority = priority.queuePriority
        pending.operation.qualityOfService = priority.qualityOfService
    }

    private func cancelPendingSubscriber(subscriberID: UUID) {
        requestLock.lock()
        guard let entry = pendingDecodes.first(where: { $0.value.completions[subscriberID] != nil }) else {
            requestLock.unlock()
            return
        }

        let key = entry.key
        var pendingDecode = entry.value
        pendingDecode.completions.removeValue(forKey: subscriberID)
        if pendingDecode.completions.isEmpty {
            pendingDecodes.removeValue(forKey: key)
            let operation = pendingDecode.operation
            requestLock.unlock()
            operation.cancel()
            return
        }

        pendingDecodes[key] = pendingDecode
        requestLock.unlock()
    }

    private func finishPendingDecode(
        key: String,
        generation: Int,
        token: UUID
    ) -> [@MainActor @Sendable (NSImage?) -> Void] {
        requestLock.lock()
        guard let pendingDecode = pendingDecodes[key],
              pendingDecode.generation == generation,
              pendingDecode.token == token
        else {
            requestLock.unlock()
            return []
        }

        pendingDecodes.removeValue(forKey: key)
        let completions = Array(pendingDecode.completions.values)
        requestLock.unlock()
        return completions
    }

    private func nextRequestID() -> Int {
        requestLock.lock()
        defer { requestLock.unlock() }
        requestSerial += 1
        return requestSerial
    }

    private func nextSignatureResolutionOrder() -> Int {
        requestLock.lock()
        defer { requestLock.unlock() }
        signatureResolutionSerial += 1
        return signatureResolutionSerial
    }

    private func currentGeneration() -> Int {
        generationLock.lock()
        defer { generationLock.unlock() }
        return generation
    }

    private func cacheKey(
        for url: URL,
        quality: ImageCacheQuality,
        signature: FileContentSignature?
    ) -> String {
        let signatureKey = signature?.cacheKeyComponent ?? "missing"
        return "\(quality.rawValue):\(url.standardizedFileURL.path):\(signatureKey)"
    }

    static func shouldAttach(requested: ImageCacheQuality, toPending pending: ImageCacheQuality) -> Bool {
        guard let requestedRank = requested.thumbnailRank,
              let pendingRank = pending.thumbnailRank
        else {
            return false
        }

        return pendingRank > requestedRank
    }

    static func shouldPromote(pending: ImageCacheQuality, to requested: ImageCacheQuality) -> Bool {
        guard let pendingRank = pending.thumbnailRank,
              let requestedRank = requested.thumbnailRank
        else {
            return false
        }

        return requestedRank > pendingRank
    }

    func bestCachedImage(
        for url: URL,
        quality: ImageCacheQuality,
        knownFileSignature: FileContentSignature? = nil
    ) -> NSImage? {
        guard let fileSignature = knownFileSignature else { return nil }
        for candidate in quality.cacheLookupOrder {
            if let entry = cachedEntry(for: url, quality: candidate),
               entry.resolvedSignature == fileSignature || entry.knownSignature == fileSignature {
                return entry.image
            }
        }

        return nil
    }

    private func memoryCacheKey(for url: URL, quality: ImageCacheQuality) -> NSString {
        "\(quality.rawValue):\(url.standardizedFileURL.path)" as NSString
    }

    private func cachedEntry(for url: URL, quality: ImageCacheQuality) -> CachedImageEntry? {
        cache(for: quality).object(forKey: memoryCacheKey(for: url, quality: quality))
    }

    @MainActor
    private func store(
        _ image: NSImage,
        for url: URL,
        quality: ImageCacheQuality,
        resolvedSignature: FileContentSignature?,
        knownSignature: FileContentSignature?,
        signatureResolutionOrder: Int
    ) {
        let target = cache(for: quality)
        let key = memoryCacheKey(for: url, quality: quality)
        let existing = target.object(forKey: key)
        // Decode completion order can differ from file observation order. Keep the newer observation.
        if let existing, existing.signatureResolutionOrder > signatureResolutionOrder { return }
        var retainedKnownSignature = knownSignature
        if let existing, existing.resolvedSignature == resolvedSignature,
           knownSignature == nil || knownSignature == resolvedSignature {
            retainedKnownSignature = existing.knownSignature ?? knownSignature
        }
        let entry = CachedImageEntry(
            image: image,
            resolvedSignature: resolvedSignature,
            knownSignature: retainedKnownSignature,
            signatureResolutionOrder: signatureResolutionOrder
        )
        target.setObject(entry, forKey: key, cost: Self.cost(for: image))
    }

    private func cache(for quality: ImageCacheQuality) -> NSCache<NSString, CachedImageEntry> {
        switch quality {
        case .preview:
            previewCache
        case .comparison:
            comparisonCache
        default:
            cache
        }
    }

    static func downsampledImage(for url: URL, quality: ImageCacheQuality) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, imageSourceOptions() as CFDictionary) else {
            return nil
        }

        if quality.prefersEmbeddedPreview, decodesWholeImage(source) {
            return wholeImageThumbnail(from: source, quality: quality)
        }

        let options = thumbnailCreationOptions(
            maxPixelSize: quality.maxPixelSize,
            prefersEmbeddedPreview: quality.prefersEmbeddedPreview
        ) as CFDictionary

        guard var image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            return nil
        }
        if quality.prefersEmbeddedPreview, !quality.acceptsAnyEmbeddedPreview,
           !embeddedPreviewIsUsable(
               CGSize(width: image.width, height: image.height),
               sourceSize: orientedPixelSize(of: source),
               maxPixelSize: quality.maxPixelSize
           ) {
            let fullOptions = thumbnailCreationOptions(maxPixelSize: quality.maxPixelSize, prefersEmbeddedPreview: false)
            if let decoded = CGImageSourceCreateThumbnailAtIndex(source, 0, fullOptions as CFDictionary) {
                image = decoded
            }
        }

        return NSImage(
            cgImage: image,
            size: NSSize(width: image.width, height: image.height)
        )
    }

    /// Formats whose decoder reads and expands the whole image however small the thumbnail
    /// asked for (a JPEG is scaled while it is decoded, so a small one is much cheaper).
    private static let wholeImageTypes: Set<String> = [
        "public.tiff", "com.adobe.photoshop-image", "public.png", "org.webmproject.webp"
    ]

    private static func decodesWholeImage(_ source: CGImageSource) -> Bool {
        CGImageSourceGetType(source).map { wholeImageTypes.contains($0 as String) } ?? false
    }

    /// A gallery tier for a whole-image format. Asked at the gallery's sharp size, ImageIO uses
    /// the file's own embedded preview when it has one and otherwise decodes the image once.
    /// Decoding at the tier's own 360 or 480 pixels costs the same, but then the sharp tier that
    /// follows when the card settles would decode the file all over again; the picture made here
    /// is kept as that sharp tier (see `ImageCache.image`).
    private static func wholeImageThumbnail(from source: CGImageSource, quality: ImageCacheQuality) -> NSImage? {
        let sharpSize = ImageCacheQuality.thumbnail.maxPixelSize
        if let candidate = CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbnailCreationOptions(maxPixelSize: sharpSize, prefersEmbeddedPreview: true) as CFDictionary
        ), quality.acceptsAnyEmbeddedPreview || embeddedPreviewIsUsable(
            CGSize(width: candidate.width, height: candidate.height),
            sourceSize: orientedPixelSize(of: source),
            maxPixelSize: quality.maxPixelSize
        ) {
            return NSImage(cgImage: candidate, size: NSSize(width: candidate.width, height: candidate.height))
        }
        // A tiny or letterboxed embedded preview: decode the image itself.
        let options = thumbnailCreationOptions(maxPixelSize: sharpSize, prefersEmbeddedPreview: false)
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// Camera JPEGs often embed a 160 × 120 thumbnail, letterboxed to 4:3 with
    /// black bars. Using it for a gallery card looks blurry and leaves a dark
    /// edge, so it only stands in for the image when it is close to the size
    /// asked for (or the image itself) and has the image's proportions. RAW
    /// previews are usually large and pass.
    static func embeddedPreviewIsUsable(_ preview: CGSize, sourceSize: CGSize?, maxPixelSize: Int) -> Bool {
        guard preview.width > 0, preview.height > 0 else { return false }
        let longest = max(preview.width, preview.height)
        let sourceLongest = sourceSize.map { max($0.width, $0.height) } ?? .infinity
        guard longest >= min(CGFloat(maxPixelSize), sourceLongest) * 0.75 else { return false }
        guard let sourceSize, sourceSize.width > 0, sourceSize.height > 0 else { return true }
        let previewRatio = preview.width / preview.height
        let sourceRatio = sourceSize.width / sourceSize.height
        return abs(previewRatio - sourceRatio) / sourceRatio <= 0.03
    }

    /// The image's pixel size as displayed, after its EXIF orientation.
    private static func orientedPixelSize(of source: CGImageSource) -> CGSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
              let height = properties[kCGImagePropertyPixelHeight] as? CGFloat
        else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        return (5...8).contains(orientation) ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    static func imageSourceOptions() -> [CFString: Any] {
        [
            kCGImageSourceShouldCache: false
        ]
    }

    static func thumbnailCreationOptions(
        maxPixelSize: Int,
        prefersEmbeddedPreview: Bool
    ) -> [CFString: Any] {
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: true
        ]
        if prefersEmbeddedPreview {
            options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true
        } else {
            options[kCGImageSourceCreateThumbnailFromImageAlways] = true
        }
        return options
    }

    private static func cost(for image: NSImage) -> Int {
        Int(max(1, image.size.width) * max(1, image.size.height) * 4)
    }

    private static func logThumbnailCacheSummary(_ snapshot: ImageCacheTelemetrySnapshot) {
        logger.info("thumbnail cache summary total=\(snapshot.total) memory=\(snapshot.memoryHits) disk=\(snapshot.diskHits) decoded=\(snapshot.decoded) failed=\(snapshot.failures) hitRate=\(snapshot.hitRate * 100, format: .fixed(precision: 1))%")
    }
}

private final class CachedImageEntry: @unchecked Sendable {
    let image: NSImage
    let resolvedSignature: FileContentSignature?
    let knownSignature: FileContentSignature?
    let signatureResolutionOrder: Int

    init(
        image: NSImage,
        resolvedSignature: FileContentSignature?,
        knownSignature: FileContentSignature?,
        signatureResolutionOrder: Int
    ) {
        self.image = image
        self.resolvedSignature = resolvedSignature
        self.knownSignature = knownSignature
        self.signatureResolutionOrder = signatureResolutionOrder
    }
}

struct ImageCacheMemoryProfile: Equatable {
    static var current: ImageCacheMemoryProfile {
        ImageCacheMemoryProfile()
    }

    var thumbnailCountLimit: Int {
        160
    }

    var thumbnailTotalCostLimit: Int {
        180 * 1024 * 1024
    }

    var previewCountLimit: Int {
        5
    }

    var previewTotalCostLimit: Int {
        160 * 1024 * 1024
    }

    var comparisonCountLimit: Int {
        24
    }

    var comparisonTotalCostLimit: Int {
        512 * 1024 * 1024
    }

    var decodeConcurrency: Int {
        4
    }

    var previewDecodeConcurrency: Int { 2 }
    var thumbnailDecodeConcurrency: Int { decodeConcurrency - previewDecodeConcurrency }
}

enum ImageCacheTelemetrySource {
    case memoryHit
    case diskHit
    case decoded
    case failure
}

struct ImageCacheTelemetrySnapshot: Equatable {
    var total: Int
    var memoryHits: Int
    var diskHits: Int
    var decoded: Int
    var failures: Int

    var hitRate: Double {
        guard total > 0 else { return 0 }
        return Double(memoryHits + diskHits) / Double(total)
    }
}

final class ImageCacheTelemetry: @unchecked Sendable {
    private let lock = NSLock()
    private let summaryInterval: Int
    private var total = 0
    private var memoryHits = 0
    private var diskHits = 0
    private var decoded = 0
    private var failures = 0

    init(summaryInterval: Int = 80) {
        self.summaryInterval = max(1, summaryInterval)
    }

    func record(_ source: ImageCacheTelemetrySource, quality: ImageCacheQuality) -> ImageCacheTelemetrySnapshot? {
        guard quality.usesDiskCache else {
            return nil
        }

        lock.lock()
        defer { lock.unlock() }

        total += 1
        switch source {
        case .memoryHit:
            memoryHits += 1
        case .diskHit:
            diskHits += 1
        case .decoded:
            decoded += 1
        case .failure:
            failures += 1
        }

        guard total == 1 || total.isMultiple(of: summaryInterval) else {
            return nil
        }

        return snapshot()
    }

    func reset() {
        lock.lock()
        total = 0
        memoryHits = 0
        diskHits = 0
        decoded = 0
        failures = 0
        lock.unlock()
    }

    private func snapshot() -> ImageCacheTelemetrySnapshot {
        ImageCacheTelemetrySnapshot(
            total: total,
            memoryHits: memoryHits,
            diskHits: diskHits,
            decoded: decoded,
            failures: failures
        )
    }
}

final class ThumbnailDiskCache: @unchecked Sendable {
    private nonisolated static let logger = Logger(
        subsystem: "io.github.a11oydyyy.Lightbox",
        category: "ThumbnailDiskCache"
    )
    private let folder: URL
    private let fileManager: FileManager
    private let maxDiskBytes: Int64
    private let pruneInterval: TimeInterval
    private let maintenanceLock = NSLock()
    private var lastPruneAt: Date?
    private var bytesWrittenSinceLastPrune: Int64 = 0

    init(
        folder: URL = LightboxLibraryStore.cacheFolder.appendingPathComponent("Thumbnails", isDirectory: true),
        fileManager: FileManager = .default,
        maxDiskBytes: Int64 = 1024 * 1024 * 1024,
        pruneInterval: TimeInterval = 30
    ) {
        self.folder = folder
        self.fileManager = fileManager
        self.maxDiskBytes = max(0, maxDiskBytes)
        self.pruneInterval = max(0, pruneInterval)
    }

    func image(for url: URL, quality: ImageCacheQuality) -> NSImage? {
        image(for: url, quality: quality, signature: FileContentSignature(url: url))
    }

    func image(
        for url: URL,
        quality: ImageCacheQuality,
        signature: FileContentSignature?
    ) -> NSImage? {
        guard let cacheURL = cacheURL(for: url, quality: quality, signature: signature),
              fileManager.fileExists(atPath: cacheURL.path)
        else {
            return nil
        }

        // NSImage(contentsOf:) can defer JPEG decompression until the main-thread draw.
        guard let source = CGImageSourceCreateWithURL(cacheURL as CFURL, ImageCache.imageSourceOptions() as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [
                kCGImageSourceShouldCache: true,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary)
        else {
            try? fileManager.removeItem(at: cacheURL)
            return nil
        }

        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    func store(_ image: NSImage, for url: URL, quality: ImageCacheQuality) {
        store(image, for: url, quality: quality, signature: FileContentSignature(url: url))
    }

    func store(
        _ image: NSImage,
        for url: URL,
        quality: ImageCacheQuality,
        signature: FileContentSignature?
    ) {
        guard let cacheURL = cacheURL(for: url, quality: quality, signature: signature),
              let data = encodedData(for: image)
        else {
            return
        }

        do {
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: cacheURL, options: [.atomic])
            pruneIfNeeded(addedBytes: Int64(data.count))
        } catch {
            try? fileManager.removeItem(at: cacheURL)
        }
    }

    func removeAll() {
        try? fileManager.removeItem(at: folder)
        maintenanceLock.lock()
        lastPruneAt = nil
        bytesWrittenSinceLastPrune = 0
        maintenanceLock.unlock()
    }

    func pruneIfNeeded(force: Bool = false) {
        pruneIfNeeded(addedBytes: 0, force: force)
    }

    func cacheURL(for url: URL, quality: ImageCacheQuality) -> URL? {
        cacheURL(for: url, quality: quality, signature: FileContentSignature(url: url))
    }

    private func cacheURL(
        for url: URL,
        quality: ImageCacheQuality,
        signature: FileContentSignature?
    ) -> URL? {
        guard quality.usesDiskCache,
              let signature
        else {
            return nil
        }

        let key = Self.cacheKey(for: url, quality: quality, signature: signature)
        return folder.appendingPathComponent(key, isDirectory: false).appendingPathExtension("jpg")
    }

    static func cacheKey(
        for url: URL,
        quality: ImageCacheQuality,
        signature: FileContentSignature
    ) -> String {
        var components = [
            quality.rawValue,
            String(quality.maxPixelSize),
            url.standardizedFileURL.path,
            signature.cacheKeyComponent
        ]
        // Embedded-preview tiers cached before tiny camera thumbnails were
        // rejected must be decoded again.
        if quality.prefersEmbeddedPreview { components.append("embedded-v2") }
        let rawKey = components.joined(separator: "|")

        return SHA256.hash(data: Data(rawKey.utf8)).map {
            String(format: "%02x", $0)
        }.joined()
    }

    private func pruneIfNeeded(addedBytes: Int64, force: Bool = false) {
        maintenanceLock.lock()
        defer { maintenanceLock.unlock() }

        bytesWrittenSinceLastPrune += max(0, addedBytes)
        let now = Date()
        let elapsed = lastPruneAt.map { now.timeIntervalSince($0) } ?? .infinity
        let growthThreshold = max(1, min(maxDiskBytes / 20, 64 * 1024 * 1024))
        let shouldPrune = force
            || lastPruneAt == nil
            || elapsed >= pruneInterval
            || bytesWrittenSinceLastPrune >= growthThreshold
        guard shouldPrune else { return }

        lastPruneAt = now
        bytesWrittenSinceLastPrune = 0
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .fileSizeKey,
            .contentAccessDateKey,
            .contentModificationDateKey
        ]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let entries = urls.compactMap { url -> ThumbnailDiskCacheEntry? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let fileSize = values.fileSize
            else {
                return nil
            }
            let recentDate = [values.contentAccessDate, values.contentModificationDate]
                .compactMap { $0 }
                .max() ?? .distantPast
            return ThumbnailDiskCacheEntry(
                url: url,
                fileSize: Int64(max(0, fileSize)),
                recentDate: recentDate
            )
        }
        var totalBytes = entries.reduce(Int64(0)) { $0 + $1.fileSize }
        guard totalBytes > maxDiskBytes else { return }

        var removedCount = 0
        for entry in entries.sorted(by: {
            if $0.recentDate != $1.recentDate {
                return $0.recentDate < $1.recentDate
            }
            return $0.url.path < $1.url.path
        }) where totalBytes > maxDiskBytes {
            do {
                try fileManager.removeItem(at: entry.url)
                totalBytes -= entry.fileSize
                removedCount += 1
            } catch {
                continue
            }
        }

        if removedCount > 0 {
            Self.logger.info("thumbnail disk cache pruned removed=\(removedCount) remainingBytes=\(totalBytes) limitBytes=\(self.maxDiskBytes)")
        }
    }

    private func encodedData(for image: NSImage) -> Data? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else {
            return nil
        }
        let bitmap = NSBitmapImageRep(cgImage: cgImage)

        return bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
            ?? bitmap.representation(using: .png, properties: [:])
    }
}

private struct ThumbnailDiskCacheEntry {
    var url: URL
    var fileSize: Int64
    var recentDate: Date
}

final class ImageCacheRequest {
    private let cancellation: () -> Void
    private let priorityUpdate: (ImageDecodePriority) -> Void

    init(
        cancellation: @escaping () -> Void,
        priorityUpdate: @escaping (ImageDecodePriority) -> Void
    ) {
        self.cancellation = cancellation
        self.priorityUpdate = priorityUpdate
    }

    func cancel() {
        cancellation()
    }

    func updatePriority(_ priority: ImageDecodePriority) {
        priorityUpdate(priority)
    }
}

private struct PendingDecode {
    var generation: Int
    var token: UUID
    var operation: Operation
    var quality: ImageCacheQuality
    var priority: ImageDecodePriority
    var filePath: String
    var fileSignature: FileContentSignature?
    var completions: [UUID: @MainActor @Sendable (NSImage?) -> Void]
}

enum ImageDecodePriority: Equatable {
    case high
    case normal
    case low

    var queuePriority: Operation.QueuePriority {
        switch self {
        case .high:
            .veryHigh
        case .normal:
            .normal
        case .low:
            .low
        }
    }

    var qualityOfService: QualityOfService {
        switch self {
        case .high, .normal:
            .userInitiated
        case .low:
            .utility
        }
    }

    var logName: String {
        switch self {
        case .high:
            "high"
        case .normal:
            "normal"
        case .low:
            "low"
        }
    }
}

enum ImageCacheQuality: String {
    /// Whatever preview the file embeds, however small: a camera JPEG's
    /// 160-pixel thumbnail, a RAW file's large one. For cards that are moving
    /// past or not yet on screen; they get a sharp tier once they settle.
    case thumbnailEmbedded
    case thumbnailFast
    case thumbnailBalanced
    case thumbnail
    case preview
    case comparison

    var maxPixelSize: Int {
        switch self {
        case .thumbnailEmbedded, .thumbnailFast:
            360
        case .thumbnailBalanced:
            480
        case .thumbnail:
            1024
        case .preview:
            2400
        case .comparison:
            4096
        }
    }

    var prefersEmbeddedPreview: Bool {
        switch self {
        case .thumbnailEmbedded, .thumbnailFast, .thumbnailBalanced:
            true
        case .thumbnail, .preview, .comparison:
            false
        }
    }

    /// Only the embedded tier keeps a preview that is too small or
    /// letterboxed; the others decode the image instead.
    var acceptsAnyEmbeddedPreview: Bool {
        self == .thumbnailEmbedded
    }

    var cacheLookupOrder: [ImageCacheQuality] {
        switch self {
        case .thumbnailEmbedded, .thumbnailFast, .thumbnailBalanced, .thumbnail:
            [.thumbnail, .thumbnailBalanced, .thumbnailFast, .thumbnailEmbedded]
        case .preview:
            [.preview, .thumbnail, .thumbnailBalanced, .thumbnailFast, .thumbnailEmbedded, .comparison]
        case .comparison:
            [.comparison, .preview, .thumbnail, .thumbnailBalanced, .thumbnailFast, .thumbnailEmbedded]
        }
    }

    var sufficientCacheLookupOrder: [ImageCacheQuality] {
        guard let rank = thumbnailRank else { return [self] }
        return cacheLookupOrder.filter { ($0.thumbnailRank ?? 0) >= rank }
    }

    /// Disk cache entries that can stand in for this tier, the tier's own first.
    var diskLookupOrder: [ImageCacheQuality] {
        guard usesDiskCache else { return [] }
        return sufficientCacheLookupOrder.filter(\.usesDiskCache)
            .sorted { ($0.thumbnailRank ?? 0) < ($1.thumbnailRank ?? 0) }
    }

    var usesDiskCache: Bool {
        switch self {
        case .thumbnailEmbedded, .thumbnailFast, .thumbnailBalanced, .thumbnail:
            true
        case .preview, .comparison:
            false
        }
    }

    var thumbnailRank: Int? {
        switch self {
        case .thumbnailEmbedded:
            0
        case .thumbnailFast:
            1
        case .thumbnailBalanced:
            2
        case .thumbnail:
            3
        case .preview, .comparison:
            nil
        }
    }
}
