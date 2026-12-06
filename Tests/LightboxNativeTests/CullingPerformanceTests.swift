import AppKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import LightboxNative

// The culling loop: browse the gallery, flip through previews, mark keep or
// reject. Each step measures what the user waits for, over real files in a temporary
// folder, and is checked against `PerformanceBudget`.

private func percentile(_ values: [Double], _ fraction: Double) -> Double {
    let sorted = values.sorted()
    return sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * fraction)]
}

private func milliseconds(since start: ContinuousClock.Instant) -> Double {
    let elapsed = start.duration(to: .now)
    return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
}

struct CullingMeasurements: CustomStringConvertible {
    var selectP95 = 0.0, selectMax = 0.0
    var resortMax = 0.0
    var stepSyncP95 = 0.0, stepSyncMax = 0.0
    var stepLatencyP95 = 0.0, stepLatencyMax = 0.0
    var markSyncP95 = 0.0, markSyncMax = 0.0
    var markWriteP95 = 0.0, markWriteMax = 0.0
    var jpegThumbnail = 0.0, jpegPreview = 0.0
    var description: String {
        func f(_ value: Double) -> String { String(format: "%.1f", value) }
        return "browse.select p95=\(f(selectP95)) max=\(f(selectMax)) | resort5000 max=\(f(resortMax)) | "
            + "preview.step main p95=\(f(stepSyncP95)) max=\(f(stepSyncMax)), until shown p95=\(f(stepLatencyP95)) max=\(f(stepLatencyMax)) | "
            + "mark main p95=\(f(markSyncP95)) max=\(f(markSyncMax)), until tag written p95=\(f(markWriteP95)) max=\(f(markWriteMax)) | "
            + "24MP JPEG thumbnail=\(f(jpegThumbnail)) preview=\(f(jpegPreview))"
    }
}

@MainActor
func measureCullingLoop(imageCount: Int = 200) async throws -> CullingMeasurements {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxCullPerf-\(UUID())")
    let work = root.appendingPathComponent("shoot")
    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let jpeg = ExternalWriteFixtures.jpeg(color: .init(r: 90, g: 140, b: 200), noiseSeed: 7, size: CGSize(width: 600, height: 400))
    for index in 0..<imageCount {
        try jpeg.write(to: work.appendingPathComponent(String(format: "IMG_%04d.jpg", index)))
    }
    let suite = "LightboxCullPerf-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let undo = UndoManager()
    undo.groupsByEvent = false
    let state = AppState(indexDatabaseURL: root.appendingPathComponent("index.sqlite"), libraryDefaults: defaults,
                         renameUndoManager: { undo })
    let source = LibrarySource.favorites(rootURL: work)
    state.sources = [source]
    state.chooseSource(source.id)
    state.setSortField(.fileName)
    if state.sortDirection == .descending { state.toggleSortDirection() }
    await waitWhile { state.activeAssets.count != imageCount || state.libraryLoadingStatus != nil
        || state.assets.contains { !$0.metadataLoaded } }
    #expect(state.activeAssets.count == imageCount)
    var measurements = CullingMeasurements()

    // Browse: select every card in turn, as arrow keys do.
    var selects: [Double] = []
    for asset in state.activeAssets {
        let start = ContinuousClock.now
        state.select(asset)
        selects.append(milliseconds(since: start))
    }
    measurements.selectP95 = percentile(selects, 0.95)
    measurements.selectMax = selects.max() ?? 0

    // Preview flips: forward through a third of the folder, then back.
    let flips = min(60, imageCount / 3)
    state.select(state.activeAssets[0])
    state.showPreview(for: state.activeAssets[0])
    await waitWhile { state.previewPhase != .open }
    var syncCosts: [Double] = []
    var latencies: [Double] = []
    func flip(_ direction: PreviewDirection, expecting index: Int) async {
        let expectedID = state.activeAssets[index].id
        let start = ContinuousClock.now
        state.stepPreview(direction)
        syncCosts.append(milliseconds(since: start))
        await waitWhile(timeout: .seconds(5)) { state.previewAssetID != expectedID }
        latencies.append(milliseconds(since: start))
    }
    for index in 1...flips { await flip(.next, expecting: index) }
    for index in stride(from: flips - 1, through: 0, by: -1) { await flip(.previous, expecting: index) }
    measurements.stepSyncP95 = percentile(syncCosts, 0.95)
    measurements.stepSyncMax = syncCosts.max() ?? 0
    measurements.stepLatencyP95 = percentile(latencies, 0.95)
    measurements.stepLatencyMax = latencies.max() ?? 0

    // Marking: keep and reject alternately, each moving on to the next image.
    var markSync: [Double] = []
    var markWrite: [Double] = []
    let marks = min(40, imageCount / 3)
    for index in 0..<marks {
        let start = ContinuousClock.now
        undo.beginUndoGrouping()
        state.markPreviewAsset(index.isMultiple(of: 2) ? .keep : .reject)
        undo.endUndoGrouping()
        markSync.append(milliseconds(since: start))
        await waitWhile { state.tagMutationTask != nil }
        markWrite.append(milliseconds(since: start))
        await waitWhile(timeout: .seconds(5)) { state.pendingPreviewStepAssetID != nil }
    }
    measurements.markSyncP95 = percentile(markSync, 0.95)
    measurements.markSyncMax = markSync.max() ?? 0
    measurements.markWriteP95 = percentile(markWrite, 0.95)
    measurements.markWriteMax = markWrite.max() ?? 0
    state.closePreview()

    // A cold decode of a 24-megapixel JPEG, which a flip to an image not yet seen waits for.
    let big = work.appendingPathComponent("big.jpg")
    try ExternalWriteFixtures.jpeg(color: .init(r: 30, g: 60, b: 90), noiseSeed: 3, size: CGSize(width: 6000, height: 4000)).write(to: big)
    var start = ContinuousClock.now
    #expect(ImageCache.downsampledImage(for: big, quality: .thumbnail) != nil)
    measurements.jpegThumbnail = milliseconds(since: start)
    start = ContinuousClock.now
    #expect(ImageCache.downsampledImage(for: big, quality: .preview) != nil)
    measurements.jpegPreview = milliseconds(since: start)

    // Re-sorting a large library, the biggest main-actor job a sort change triggers.
    let tags = MacColorTag.all.map(\.name)
    state.assets = (0..<5_000).map { index in
        LightboxAsset(id: "synthetic-\(index)", originalName: "IMG_\((index * 7919) % 5_000).jpg",
                      width: [1200, 4000, 6000][index % 3], height: [800, 3000, 4000][index % 3],
                      tags: index % 7 == 0 ? [tags[index % tags.count]] : [], addedAt: Date(timeIntervalSince1970: Double((index * 104_729) % 100_000)),
                      fileSize: Int64((index * 15_485_863) % 50_000_000), palette: MockPalette.imported[0], metadataLoaded: true)
    }
    var resorts: [Double] = []
    for field in [GallerySortField.time, .size, .dimensions, .fileName, .type, .tag] {
        let start = ContinuousClock.now
        state.setSortField(field)
        resorts.append(milliseconds(since: start))
    }
    measurements.resortMax = resorts.max() ?? 0
    return measurements
}

@MainActor
@Test func cullingLoopStaysWithinTheBudget() async throws {
    let measured = try await measureCullingLoop()
    print("CULLING_BUDGET \(measured)")
    #expect(measured.selectP95 < PerformanceBudget.interactionMainActor.p95)
    #expect(measured.selectMax < PerformanceBudget.mainActorStall)
    #expect(measured.stepSyncMax < PerformanceBudget.mainActorStall)
    #expect(measured.stepLatencyP95 < PerformanceBudget.previewStepShown)
    #expect(measured.markSyncMax < PerformanceBudget.mainActorStall)
    #expect(measured.markWriteP95 < PerformanceBudget.markWritten)
    #expect(measured.resortMax < PerformanceBudget.resort5000)
    #expect(measured.jpegThumbnail < PerformanceBudget.largeJPEGThumbnail)
    #expect(measured.jpegPreview < PerformanceBudget.largeJPEGPreview)
}
