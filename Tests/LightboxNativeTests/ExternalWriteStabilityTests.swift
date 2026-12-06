import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LightboxNative

// An agent drives Photoshop to write ~200 files into the open folder: safe
// saves (temp file, then rename into place), in-place overwrites of existing
// files, and slow writes that grow over about a second. The gallery should not
// reflow under the user's eyes, overwritten files should show their new pixels,
// and half-written files should not stay broken once they are complete.

// MARK: - Fixtures

struct ExternalWriteFixtures {
    struct RGB: Equatable { var r: Int; var g: Int; var b: Int }

    static func color(seed: Int) -> RGB {
        RGB(r: (seed * 97) % 256, g: (seed * 57 + 80) % 256, b: (seed * 31 + 160) % 256)
    }

    static func distance(_ a: RGB, _ b: RGB) -> Int {
        max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b))
    }

    /// A 320 × 240 image: a solid colour on top, its inverse at the bottom and noise between,
    /// so the file is tens of kilobytes (big enough to be written in chunks). A half-written
    /// file decodes with its bottom missing, which the bottom colour shows.
    static func jpeg(color: RGB, noiseSeed: Int, size: CGSize = CGSize(width: 320, height: 240)) -> Data {
        encoded(color: color, noiseSeed: noiseSeed, size: size, type: UTType.jpeg)
    }

    static func png(color: RGB, noiseSeed: Int, size: CGSize = CGSize(width: 320, height: 240)) -> Data {
        encoded(color: color, noiseSeed: noiseSeed, size: size, type: UTType.png)
    }

    private static func encoded(color: RGB, noiseSeed: Int, size: CGSize, type: UTType) -> Data {
        let width = Int(size.width), height = Int(size.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(red: CGFloat(color.r) / 255, green: CGFloat(color.g) / 255, blue: CGFloat(color.b) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var state = UInt64(truncatingIfNeeded: noiseSeed) &* 6364136223846793005 &+ 1442695040888963407
        func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) % 256) / 255
        }
        // The bottom third is the inverse colour; between them sits a band of noise.
        context.setFillColor(red: 1 - CGFloat(color.r) / 255, green: 1 - CGFloat(color.g) / 255, blue: 1 - CGFloat(color.b) / 255, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height / 3))
        for y in stride(from: height / 3, to: height * 2 / 3, by: 4) {
            for x in stride(from: 0, to: width, by: 4) {
                context.setFillColor(red: next(), green: next(), blue: next(), alpha: 1)
                context.fill(CGRect(x: x, y: y, width: 4, height: 4))
            }
        }
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(destination))
        return data as Data
    }

    /// The colour at the top centre of a decoded image.
    static func topColor(of image: NSImage) -> RGB? { color(of: image, fromBottom: false) }

    /// Should be the inverse of the top colour when the whole file was decoded.
    static func bottomColor(of image: NSImage) -> RGB? { color(of: image, fromBottom: true) }

    private static func color(of image: NSImage, fromBottom: Bool) -> RGB? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let pixel = cgImage.cropping(to: CGRect(x: cgImage.width / 2, y: fromBottom ? cgImage.height - 3 : 2, width: 1, height: 1))
        else { return nil }
        var bytes = [UInt8](repeating: 0, count: 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        return drawn ? RGB(r: Int(bytes[0]), g: Int(bytes[1]), b: Int(bytes[2])) : nil
    }
}

private typealias RGB = ExternalWriteFixtures.RGB
private func inverse(_ color: RGB) -> RGB { RGB(r: 255 - color.r, g: 255 - color.g, b: 255 - color.b) }

/// Decodes through the real `ImageCache` pipeline while counting decodes per file.
private final class DecodeCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]
    func record(_ url: URL) { lock.withLock { counts[url.lastPathComponent, default: 0] += 1 } }
    func count(_ name: String) -> Int { lock.withLock { counts[name] ?? 0 } }
    var total: Int { lock.withLock { counts.values.reduce(0, +) } }
}

struct ExternalWriteMetrics: CustomStringConvertible {
    var refreshes = 0
    var publications = 0
    /// Polls (every ~20 ms) in which unchanged existing files were not in their original relative order.
    var reflowPolls = 0
    var untouchedAssetsThatMoved = 0
    var touchedAssetsThatMoved = 0
    var finalAssetCount = 0
    /// Assets whose recorded size or modification time differs from the file on disk at the end.
    var staleSignatures = 0
    /// Thumbnails, as a gallery card would have them at the end, that are missing or show the wrong pixels.
    var wrongOrMissingThumbnails = 0
    /// Thumbnails that failed (nil) at some point while a file was being written.
    var transientFailures = 0
    /// Cold-cache decodes (memory empty, disk cache kept) that return the wrong pixels: a poisoned disk cache.
    var diskCachePoisoned = 0
    var overwrittenDecodes = 0
    var overwrittenCount = 0
    var settleSeconds = 0.0

    var description: String {
        "refreshes=\(refreshes) publications=\(publications) reflowPolls=\(reflowPolls) "
            + "untouchedMoved=\(untouchedAssetsThatMoved) touchedMoved=\(touchedAssetsThatMoved) assets=\(finalAssetCount) "
            + "staleSignatures=\(staleSignatures) wrongOrMissingThumbs=\(wrongOrMissingThumbnails) "
            + "transientFailures=\(transientFailures) diskPoisoned=\(diskCachePoisoned) "
            + "overwrittenDecodes=\(overwrittenDecodes)/\(overwrittenCount) settle=\(String(format: "%.2f", settleSeconds))s"
    }
}

// MARK: - Scenario

@MainActor
func runExternalWriteScenario(sortByName: Bool, label: String) async throws -> ExternalWriteMetrics {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxExternalWrite-\(UUID())")
    let work = root.appendingPathComponent("shoot")
    let cacheFolder = root.appendingPathComponent("thumbs")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "LightboxExternalWrite-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    // Ground truth: the colour each file must show at the end.
    var expected: [String: RGB] = [:]
    let baselineCount = 60
    func baselineName(_ index: Int) -> String { String(format: "base-%03d.jpg", index) }
    for index in 0..<baselineCount {
        let color = ExternalWriteFixtures.color(seed: index)
        expected[baselineName(index)] = color
        try ExternalWriteFixtures.jpeg(color: color, noiseSeed: index).write(to: work.appendingPathComponent(baselineName(index)))
    }
    // File times have whole-second resolution in places: keep later writes apart from the baseline.
    try await Task.sleep(for: .milliseconds(1_100))

    let state = AppState(indexDatabaseURL: root.appendingPathComponent("index.sqlite"), libraryDefaults: defaults)
    let source = LibrarySource.favorites(rootURL: work)
    state.sources = [source]
    state.chooseSource(source.id)
    if sortByName {
        state.setSortField(.fileName)
        if state.sortDirection == .descending { state.toggleSortDirection() }
    }
    await waitWhile { state.activeAssets.count != baselineCount || state.libraryLoadingStatus != nil
        || state.assets.contains { !$0.metadataLoaded } }
    #expect(state.activeAssets.count == baselineCount)
    // Let the monitor attach before the burst, as it has in a window that has been open a while.
    try await Task.sleep(for: .milliseconds(600))

    let counter = DecodeCounter()
    func makeCache() -> ImageCache {
        ImageCache(diskCache: ThumbnailDiskCache(folder: cacheFolder), memoryProfile: .init(),
                   decodeImage: { url, quality in
                       counter.record(url)
                       return ImageCache.downsampledImage(for: url, quality: quality)
                   })
    }
    let cache = makeCache()
    // The gallery's cards: request a thumbnail whenever an asset's identity (path + signature) changes.
    struct CardResult { var signature: FileContentSignature?; var color: RGB?; var bottom: RGB?; var failed: Bool }
    var cards: [String: CardResult] = [:]
    var requestedSignature: [String: FileContentSignature?] = [:]
    var transientFailures = 0
    func syncCards(from cache: ImageCache) {
        for asset in state.activeAssets {
            guard let url = asset.sourceURL else { continue }
            let name = url.lastPathComponent
            let signature = asset.fileContentSignature
            if let known = requestedSignature[name], known == signature { continue }
            requestedSignature[name] = signature
            cache.image(for: url, quality: .thumbnailBalanced, knownFileSignature: signature) { image in
                // A later signature supersedes this answer, as the card's request token does.
                guard requestedSignature[name] == signature else { return }
                let color = image.flatMap(ExternalWriteFixtures.topColor(of:))
                let bottom = image.flatMap(ExternalWriteFixtures.bottomColor(of:))
                if image == nil { transientFailures += 1 }
                cards[name] = CardResult(signature: signature, color: color, bottom: bottom, failed: image == nil)
            }
        }
    }
    syncCards(from: cache)
    await waitWhile { cards.count != baselineCount }
    #expect(cards.count == baselineCount)
    transientFailures = 0
    let baselineDecodes = counter.total

    // The burst.
    let baselineOrder = state.activeAssets.map(\.id)
    let refreshesBefore = state.refreshSerial
    let revisionBefore = state.activeAssetsRevision
    var touched = Set<String>()
    var expectedNames = Set(expected.keys)
    var planBuilder: [(Int, String)] = []
    var newIndex = 0
    for step in 0..<200 {
        switch step % 10 {
        case 0...4:
            let name = String(format: "new-%03d.%@", newIndex, newIndex.isMultiple(of: 5) ? "png" : "jpg"); newIndex += 1
            planBuilder.append((step, name)); expectedNames.insert(name)
        case 5:
            planBuilder.append((step, baselineName(step / 10)))                 // safe-save replacement, 20 files
        case 6, 7:
            planBuilder.append((step, baselineName(20 + (step / 10) * 2 + (step % 10 - 6)))) // in-place, 40 files
        default:
            let name = String(format: "slow-%03d.jpg", newIndex); newIndex += 1
            planBuilder.append((step, name)); expectedNames.insert(name)
        }
    }
    let plan = planBuilder
    for (step, name) in plan {
        let seed = 1_000 + step * 3
        let color = ExternalWriteFixtures.color(seed: seed)
        expected[name] = color
        if name.hasPrefix("base-") { touched.insert(name) }
    }
    // After the last directory change: ten more in-place overwrites, which change no directory entry.
    let tailRange = 20..<30
    for index in tailRange { expected[baselineName(index)] = ExternalWriteFixtures.color(seed: 5_000 + index) }
    let touchedIDs = Set(state.activeAssets.filter { touched.contains($0.originalName) }.map(\.id))
    // The writer runs on its own queue, as another process would.
    let writerDone = Task.detached { () -> Void in
        await withTaskGroup(of: Void.self) { group in
            for (step, name) in plan {
                let seed = 1_000 + step * 3
                let color = ExternalWriteFixtures.color(seed: seed)
                let isPNG = name.hasSuffix(".png")
                let data = isPNG ? ExternalWriteFixtures.png(color: color, noiseSeed: seed)
                                 : ExternalWriteFixtures.jpeg(color: color, noiseSeed: seed)
                let target = work.appendingPathComponent(name)
                switch step % 10 {
                case 0...4, 5:
                    // Photoshop-style safe save: write beside, then rename into place.
                    let temp = work.appendingPathComponent(".\(name).tmp-\(step)")
                    try? data.write(to: temp)
                    _ = rename(temp.path, target.path)
                case 6, 7:
                    // In place: same inode, new content.
                    if let handle = try? FileHandle(forWritingTo: target) {
                        try? handle.truncate(atOffset: 0)
                        try? handle.write(contentsOf: data)
                        try? handle.close()
                    }
                default:
                    group.addTask {
                        FileManager.default.createFile(atPath: target.path, contents: nil)
                        guard let handle = try? FileHandle(forWritingTo: target) else { return }
                        let chunk = max(1, data.count / 8)
                        var offset = 0
                        while offset < data.count {
                            let end = min(data.count, offset + chunk)
                            try? handle.write(contentsOf: data[offset..<end])
                            offset = end
                            try? await Task.sleep(for: .milliseconds(120))
                        }
                        try? handle.close()
                    }
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try? await Task.sleep(for: .milliseconds(2_000))
        for index in tailRange {
            let seed = 5_000 + index
            let data = ExternalWriteFixtures.jpeg(color: ExternalWriteFixtures.color(seed: seed), noiseSeed: seed)
            if let handle = try? FileHandle(forWritingTo: work.appendingPathComponent(String(format: "base-%03d.jpg", index))) {
                try? handle.truncate(atOffset: 0)
                try? handle.write(contentsOf: data)
                try? handle.close()
            }
        }
    }

    // Watch the gallery while it happens.
    var metrics = ExternalWriteMetrics()
    let baselineSet = Set(baselineOrder)
    let untouchedOrder = baselineOrder.filter { !touchedIDs.contains($0) }
    let untouchedSet = Set(untouchedOrder)
    var moved = Set<String>()
    var burstFinished = false
    Task { await writerDone.value; burstFinished = true }
    func poll() {
        let ids = state.activeAssets.map(\.id)
        let untouchedNow = ids.filter { untouchedSet.contains($0) }
        if untouchedNow != untouchedOrder {
            metrics.reflowPolls += 1
            for (index, id) in untouchedNow.enumerated() where untouchedOrder.firstIndex(of: id) != index { moved.insert(id) }
        }
        syncCards(from: cache)
    }
    while !burstFinished {
        poll()
        try await Task.sleep(for: .milliseconds(20))
    }
    let burstEnd = ContinuousClock.now
    func diskSignatureMatches(_ asset: LightboxAsset) -> Bool {
        guard let url = asset.sourceURL, let disk = FileContentSignature(url: url) else { return false }
        guard let known = asset.fileContentSignature else { return false }
        return abs(known.modificationTime - disk.modificationTime) < 0.001 && known.fileSize == disk.fileSize
    }
    func settled() -> Bool {
        state.activeAssets.count == expectedNames.count
            && state.activeAssets.allSatisfy(diskSignatureMatches)
            && cards.count == expectedNames.count
            && state.activeAssets.allSatisfy { cards[$0.originalName]?.signature == $0.fileContentSignature }
    }
    // Give the app time to catch up; a stuck gallery shows as stale below.
    let deadline = ContinuousClock.now.advanced(by: .seconds(6))
    while !settled() && ContinuousClock.now < deadline {
        poll()
        try await Task.sleep(for: .milliseconds(20))
    }
    let settledAt = ContinuousClock.now
    metrics.settleSeconds = Double((settledAt - burstEnd).components.seconds)
        + Double((settledAt - burstEnd).components.attoseconds) / 1e18
    poll()
    try await Task.sleep(for: .milliseconds(300))
    poll()

    metrics.refreshes = state.refreshSerial - refreshesBefore
    metrics.publications = state.activeAssetsRevision - revisionBefore
    metrics.untouchedAssetsThatMoved = moved.count
    metrics.finalAssetCount = state.activeAssets.count
    metrics.staleSignatures = state.activeAssets.filter { !diskSignatureMatches($0) }.count
    metrics.transientFailures = transientFailures
    metrics.overwrittenCount = touched.count
    metrics.overwrittenDecodes = touched.reduce(0) { $0 + counter.count($1) } - touched.count // beyond the warm-up decode
    _ = baselineDecodes
    // Baseline files that changed position among the baseline files by the end.
    let finalBaseline = state.activeAssets.map(\.id).filter { baselineSet.contains($0) }
    metrics.touchedAssetsThatMoved = finalBaseline.enumerated().filter { index, id in
        touchedIDs.contains(id) && baselineOrder.filter { baselineSet.contains($0) }.firstIndex(of: id) != index
    }.count

    for name in expectedNames {
        guard let want = expected[name], let card = cards[name],
              let color = card.color, ExternalWriteFixtures.distance(color, want) <= 24,
              let bottom = card.bottom, ExternalWriteFixtures.distance(bottom, inverse(want)) <= 24 else {
            metrics.wrongOrMissingThumbnails += 1
            continue
        }
    }
    // A cold memory cache over the same disk cache: whatever the disk holds must be right.
    let cold = makeCache()
    var coldResults: [String: (RGB?, RGB?)] = [:]
    for asset in state.activeAssets {
        guard let url = asset.sourceURL else { continue }
        let name = url.lastPathComponent
        cold.image(for: url, quality: .thumbnailBalanced, knownFileSignature: asset.fileContentSignature) { image in
            coldResults[name] = (image.flatMap(ExternalWriteFixtures.topColor(of:)), image.flatMap(ExternalWriteFixtures.bottomColor(of:)))
        }
    }
    await waitWhile { coldResults.count != state.activeAssets.count }
    for (name, colors) in coldResults {
        guard let want = expected[name], let color = colors.0, ExternalWriteFixtures.distance(color, want) <= 24,
              let bottom = colors.1, ExternalWriteFixtures.distance(bottom, inverse(want)) <= 24 else {
            metrics.diskCachePoisoned += 1
            continue
        }
    }
    state.closePreview()
    print("EXTERNAL_WRITE[\(label)] \(metrics)")
    return metrics
}

private func expectStable(_ metrics: ExternalWriteMetrics) {
    // Nothing on screen jumps while files stream in, even for files replaced in place or by safe save.
    #expect(metrics.reflowPolls == 0, "unchanged files changed their order \(metrics.reflowPolls) times")
    #expect(metrics.untouchedAssetsThatMoved == 0)
    #expect(metrics.touchedAssetsThatMoved == 0, "replaced files moved: \(metrics)")
    // A burst is a handful of refreshes, not one per file, and not one at the very end only.
    #expect(metrics.refreshes >= 2 && metrics.refreshes <= PerformanceBudget.burstRefreshes, "\(metrics)")
    // Every file is listed as it is on disk, and shows its new pixels, soon after the last write.
    #expect(metrics.finalAssetCount == 200)
    #expect(metrics.staleSignatures == 0, "\(metrics)")
    #expect(metrics.wrongOrMissingThumbnails == 0, "\(metrics)")
    #expect(metrics.diskCachePoisoned == 0, "\(metrics)")
    #expect(metrics.overwrittenDecodes >= metrics.overwrittenCount, "overwritten files were not decoded again: \(metrics)")
    #expect(metrics.settleSeconds * 1000 < PerformanceBudget.burstSettle, "\(metrics)")
}

@MainActor
@Test func externalBatchWriteStaysStableSortedByDate() async throws {
    expectStable(try await runExternalWriteScenario(sortByName: false, label: "time-desc"))
}

@MainActor
@Test func externalBatchWriteStaysStableSortedByName() async throws {
    expectStable(try await runExternalWriteScenario(sortByName: true, label: "name-asc"))
}
