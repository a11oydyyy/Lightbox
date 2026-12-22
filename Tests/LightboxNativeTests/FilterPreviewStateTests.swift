import Foundation
import Testing
@testable import LightboxNative

@MainActor
struct FilterPreviewStateTests {
    private func asset(_ id: String, width: CGFloat, height: CGFloat) -> LightboxAsset {
        LightboxAsset(id: id, originalName: "\(id).jpg", width: width, height: height, tags: [],
                      sourceURL: URL(fileURLWithPath: "/tmp/\(id).jpg"), addedAt: Date(), fileSize: 1_000,
                      palette: MockPalette.imported[0], metadataLoaded: true)
    }

    private func waitForFirstPreview(_ preview: FilterPreviewState) async throws {
        // 主執行緒忙碌時，預演的延遲計時可能晚於測試開始。
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while preview.filter == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(preview.filter != nil)
    }

    @Test func firstPreviewWaitsThenDimsWhatItWouldHide() async throws {
        let preview = FilterPreviewState()
        let landscape = asset("l", width: 6000, height: 4000), portrait = asset("p", width: 4000, height: 6000)
        preview.show(GalleryAttributeFilter(orientation: .portrait))
        // A pointer passing over the panel does not flash the gallery.
        #expect(preview.filter == nil)
        #expect(!preview.dims(landscape))
        try await waitForFirstPreview(preview)
        #expect(preview.dims(landscape))
        #expect(!preview.dims(portrait))
    }

    @Test func movingBetweenChoicesAndLeavingAreImmediate() async throws {
        let preview = FilterPreviewState()
        let landscape = asset("l", width: 6000, height: 4000)
        preview.show(GalleryAttributeFilter(orientation: .portrait))
        try await waitForFirstPreview(preview)
        #expect(preview.dims(landscape))
        preview.show(GalleryAttributeFilter(orientation: .landscape))
        #expect(!preview.dims(landscape))
        preview.show(GalleryAttributeFilter(orientation: .portrait))
        #expect(preview.dims(landscape))
        preview.show(nil)
        #expect(preview.filter == nil)
        #expect(!preview.dims(landscape))
    }

    @Test func leavingBeforeTheWaitShowsNothing() async throws {
        let preview = FilterPreviewState()
        preview.show(GalleryAttributeFilter(orientation: .portrait))
        preview.show(nil)
        try await Task.sleep(for: .milliseconds(260))
        #expect(preview.filter == nil)
    }
}
