import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func galleryThumbnailSizingSpansReadableMinimumToTwoColumnMaximum() {
    #expect(GalleryThumbnailSizing.minimumWidth == 96)

    for viewportWidth: CGFloat in [700, 1_200, 1_800] {
        let itemWidth = GalleryThumbnailSizing.maximumWidth(viewportWidth: viewportWidth)
        let availableWidth = viewportWidth - GalleryThumbnailSizing.horizontalPadding * 2
        let columns = Int(
            (availableWidth + SpacingTokens.regular)
                / (itemWidth + SpacingTokens.regular)
        )
        #expect(columns == GalleryThumbnailSizing.maximumZoomColumnCount)
    }

    #expect(GalleryThumbnailSizing.clampedStoredWidth(40) == GalleryThumbnailSizing.minimumWidth)
    #expect(GalleryThumbnailSizing.clampedStoredWidth(2_000) == GalleryThumbnailSizing.maximumStoredWidth)
}

@Test func galleryPriorityPlannerFollowsScrollDirection() async throws {
    let assets = (0..<4).map { index in
        LightboxAsset(
            id: "asset-\(index)",
            originalName: "asset-\(index).jpg",
            width: 100,
            height: 100,
            tags: [],
            addedAt: Date(timeIntervalSince1970: Double(index)),
            palette: MockPalette.imported[0]
        )
    }
    let frames = [
        "asset-0": CGRect(x: 0, y: -410, width: 100, height: 100),
        "asset-1": CGRect(x: 0, y: 100, width: 100, height: 100),
        "asset-2": CGRect(x: 0, y: 820, width: 100, height: 100),
        "asset-3": CGRect(x: 0, y: 1_300, width: 100, height: 100)
    ]

    let scrollingUp = GalleryImagePriorityPlanner.prioritizedAssetIDs(
        activeAssets: assets,
        assetFrames: frames,
        viewportHeight: 600,
        scrollDirection: .up
    )
    let scrollingDown = GalleryImagePriorityPlanner.prioritizedAssetIDs(
        activeAssets: assets,
        assetFrames: frames,
        viewportHeight: 600,
        scrollDirection: .down
    )

    #expect(scrollingUp.contains("asset-0"))
    #expect(!scrollingUp.contains("asset-2"))
    #expect(!scrollingDown.contains("asset-0"))
    #expect(scrollingDown.contains("asset-2"))
}

@Test func galleryPriorityPlannerCapsHighPriorityDecodeWindow() async throws {
    let assets = (0..<80).map { index in
        LightboxAsset(
            id: "asset-\(index)",
            originalName: "asset-\(index).jpg",
            width: 100,
            height: 100,
            tags: [],
            addedAt: Date(timeIntervalSince1970: Double(index)),
            palette: MockPalette.imported[0]
        )
    }
    let frames = Dictionary(uniqueKeysWithValues: assets.enumerated().map { index, asset in
        (asset.id, CGRect(x: 0, y: CGFloat(index * 80), width: 100, height: 70))
    })

    let prioritized = GalleryImagePriorityPlanner.prioritizedAssetIDs(
        activeAssets: assets,
        assetFrames: frames,
        viewportHeight: 4_000,
        scrollDirection: .down
    )

    #expect(prioritized.count <= GalleryImagePriorityPlanner.maxPrioritizedAssetCount)
}

@Test func galleryFrameLifecycleFiltersFramesForInactiveAssets() async throws {
    let previous = [
        "visible": CGRect(x: 0, y: 0, width: 100, height: 100),
        "offscreen": CGRect(x: 0, y: 120, width: 100, height: 100)
    ]

    let replacement = try #require(GalleryAssetFrameLifecycle.replacementFrames(
        current: previous,
        incoming: previous,
        activeAssetIDs: ["visible"]
    ))

    #expect(replacement == ["visible": previous["visible"]!])
}

@Test func galleryFrameLifecycleDropsFramesNoLongerReportedByLayout() async throws {
    let visibleFrame = CGRect(x: 0, y: 0, width: 100, height: 100)
    let previous = [
        "visible": visibleFrame,
        "offscreen": CGRect(x: 0, y: 120, width: 100, height: 100)
    ]

    #expect(GalleryAssetFrameLifecycle.replacementFrames(
        current: previous,
        incoming: ["visible": visibleFrame],
        activeAssetIDs: Set(previous.keys)
    ) == ["visible": visibleFrame])
}

@Test func galleryFrameLifecycleReplacesFramesAfterItemReflow() async throws {
    let previous = [
        "first": CGRect(x: 0, y: 0, width: 100, height: 100),
        "second": CGRect(x: 0, y: 120, width: 100, height: 100)
    ]
    let reflowed = [
        "first": CGRect(x: 0, y: 0, width: 100, height: 160),
        "second": CGRect(x: 0, y: 180, width: 100, height: 100)
    ]

    #expect(GalleryAssetFrameLifecycle.replacementFrames(
        current: previous,
        incoming: reflowed,
        activeAssetIDs: Set(reflowed.keys)
    ) == reflowed)
}

@Test func galleryFrameLifecycleThrottlesSmallUniformScrollTranslations() async throws {
    let previous = [
        "first": CGRect(x: 0, y: 0, width: 100, height: 100),
        "second": CGRect(x: 0, y: 120, width: 100, height: 100)
    ]
    let scrolled = previous.mapValues { $0.offsetBy(dx: 0, dy: -8) }

    #expect(GalleryAssetFrameLifecycle.replacementFrames(
        current: previous,
        incoming: scrolled,
        activeAssetIDs: Set(scrolled.keys)
    ) == nil)
}

@Test func galleryAssetFrameSnapshotMergesBothCoordinateSpaces() async throws {
    var snapshot = GalleryAssetFrameSnapshot(
        selectionFrames: ["first": CGRect(x: 1, y: 2, width: 3, height: 4)],
        previewFrames: ["first": CGRect(x: 11, y: 12, width: 3, height: 4)]
    )
    snapshot.merge(GalleryAssetFrameSnapshot(
        selectionFrames: ["second": CGRect(x: 5, y: 6, width: 7, height: 8)],
        previewFrames: ["second": CGRect(x: 15, y: 16, width: 7, height: 8)]
    ))

    #expect(Set(snapshot.selectionFrames.keys) == ["first", "second"])
    #expect(Set(snapshot.previewFrames.keys) == ["first", "second"])
    #expect(snapshot.selectionFrames["second"]?.minY == 6)
    #expect(snapshot.previewFrames["second"]?.minY == 16)
}

// Prioritized cards in a fast local library are promoted to full thumbnails;
// anything that would get a fast or balanced tier while not settled on screen
// shows its embedded preview instead.
@Test func prioritizedGalleryImagesUpgradeToFullThumbnailQuality() async throws {
    #expect(
        GalleryImagePriorityPlanner.displayQuality(baseQuality: .thumbnailFast, isPrioritized: true)
        == .thumbnail
    )
    #expect(
        GalleryImagePriorityPlanner.displayQuality(baseQuality: .thumbnailBalanced, isPrioritized: true)
        == .thumbnail
    )
    #expect(
        GalleryImagePriorityPlanner.displayQuality(baseQuality: .thumbnailFast, isPrioritized: false)
        == .thumbnailEmbedded
    )
    for base in [ImageCacheQuality.thumbnailFast, .thumbnailBalanced] {
        #expect(
            GalleryImagePriorityPlanner.displayQuality(
                baseQuality: base,
                isPrioritized: true,
                prefersFastRawThumbnails: true
            )
            == .thumbnailEmbedded
        )
        #expect(
            GalleryImagePriorityPlanner.displayQuality(
                baseQuality: base,
                isPrioritized: true,
                permitsFullThumbnailPromotion: false
            )
            == .thumbnailEmbedded
        )
    }
}

@Test func largeExternalGalleryOnlyPromotesVisibleImagesAfterScrollingSettles() {
    let frames: [CGRect?] = [nil,
        CGRect(x: 0, y: -200, width: 200, height: 200),
        CGRect(x: 0, y: -100, width: 200, height: 200),
        CGRect(x: 0, y: 500, width: 200, height: 200),
        CGRect(x: 0, y: 800, width: 200, height: 200)]
    for (index, frame) in frames.enumerated() {
        let visible = GalleryImagePriorityPlanner.isVisible(frame, viewportHeight: 800)
        #expect(visible == (index == 2 || index == 3))
        for scrolling in [true, false] {
            let quality = GalleryImagePriorityPlanner.displayQuality(
                baseQuality: .thumbnailFast, isPrioritized: true,
                prefersFastRawThumbnails: true, permitsFullThumbnailPromotion: false,
                isSettledVisible: !scrolling && visible)
            #expect(quality == (!scrolling && visible ? .thumbnail : .thumbnailEmbedded))
        }
    }
}

@Test func galleryProfileImageLoadingPolicy() async throws {
    let profile = GalleryPerformanceProfile()

    #expect(profile.initialImageLoadWindow(prefersFastRawThumbnails: false) == 48)
    #expect(profile.maxPrioritizedAssetCount == 36)
    #expect(profile.thumbnailQuality(assetCount: 101, usesConservativeExternalLoading: false) == .thumbnail)
    #expect(profile.thumbnailQuality(assetCount: 79, usesConservativeExternalLoading: true) == .thumbnail)
    #expect(profile.thumbnailQuality(assetCount: 80, usesConservativeExternalLoading: true) == .thumbnailBalanced)
    #expect(profile.thumbnailQuality(assetCount: 320, usesConservativeExternalLoading: true) == .thumbnailFast)
    #expect(profile.permitsFullThumbnailPromotion(assetCount: 79, usesConservativeExternalLoading: true))
    #expect(!profile.permitsFullThumbnailPromotion(assetCount: 80, usesConservativeExternalLoading: true))
    #expect(profile.permitsFullThumbnailPromotion(assetCount: 300, usesConservativeExternalLoading: false))
}

@Test func userFolderExternalSourcesKeepLocalImageLoadingPolicy() async throws {
    let fileManager = FileManager.default
    let home = FileManager.default.homeDirectoryForCurrentUser
    let gr3x = LibrarySource(
        id: "gr3x",
        name: "GR3X",
        rootURL: home.appendingPathComponent("Pictures/GR3X", isDirectory: true),
        kind: .external
    )
    let nas = LibrarySource(
        id: "nas",
        name: "NAS",
        rootURL: URL(fileURLWithPath: "/Volumes/home/Photos", isDirectory: true),
        kind: .external
    )
    let outsideHomeTarget = fileManager.temporaryDirectory
        .appendingPathComponent("LightboxSymlinkTarget-\(UUID().uuidString)", isDirectory: true)
    let homeSymlink = home
        .appendingPathComponent("Library/Caches/LightboxSymlinkSource-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(at: outsideHomeTarget, withIntermediateDirectories: true)
    try fileManager.createSymbolicLink(at: homeSymlink, withDestinationURL: outsideHomeTarget)
    defer {
        try? fileManager.removeItem(at: homeSymlink)
        try? fileManager.removeItem(at: outsideHomeTarget)
    }
    let symlinkedExternal = LibrarySource(
        id: "symlinked-external",
        name: "Symlinked External",
        rootURL: homeSymlink,
        kind: .external
    )
    let profile = GalleryPerformanceProfile()

    #expect(!gr3x.usesConservativeExternalLoading)
    #expect(nas.usesConservativeExternalLoading)
    #expect(symlinkedExternal.usesConservativeExternalLoading)
    #expect(
        profile.thumbnailQuality(
            assetCount: 120,
            usesConservativeExternalLoading: gr3x.usesConservativeExternalLoading
        ) == .thumbnail
    )
    #expect(
        profile.thumbnailQuality(
            assetCount: 120,
            usesConservativeExternalLoading: nas.usesConservativeExternalLoading
        ) == .thumbnailBalanced
    )
    #expect(
        profile.permitsFullThumbnailPromotion(
            assetCount: 120,
            usesConservativeExternalLoading: gr3x.usesConservativeExternalLoading
        )
    )
    #expect(
        !profile.permitsFullThumbnailPromotion(
            assetCount: 120,
            usesConservativeExternalLoading: nas.usesConservativeExternalLoading
        )
    )
}

@Test func assetMetadataRefreshPolicyLimitsExternalAssetTagsDuringNormalBrowsing() async throws {
    let local = AssetMetadataRefreshPolicy(usesConservativeExternalLoading: false)
    let external = AssetMetadataRefreshPolicy(usesConservativeExternalLoading: true)
    let externalTagFilter = AssetMetadataRefreshPolicy(
        usesConservativeExternalLoading: true,
        requiresCompleteAssetTags: true
    )

    #expect(local.dimensionLimit(assetCount: 110) == 110)
    #expect(local.tagLimit(assetCount: 110) == 110)
    #expect(local.startDelayMilliseconds == 650)
    #expect(external.dimensionLimit(assetCount: 110) == 110)
    #expect(external.dimensionLimit(assetCount: 3) == 3)
    #expect(external.tagLimit(assetCount: 110) == 12)
    #expect(external.tagLimit(assetCount: 20) == 12)
    #expect(external.startDelayMilliseconds == 1_600)
    #expect(externalTagFilter.tagLimit(assetCount: 110) == 110)
    let attachedSSD = AssetMetadataRefreshPolicy(usesConservativeExternalLoading: true, isLocalVolume: true)
    #expect(attachedSSD.startDelayMilliseconds == 100)
    #expect(attachedSSD.tagLimit(assetCount: 110) == 12)
}

@Test func libraryRefreshPolicyDelaysExternalScanWhenCachedSnapshotExists() async throws {
    #expect(
        LibraryRefreshPolicy(usesConservativeExternalLoading: true, hasCachedVisibleSnapshot: true).scanStartDelayMilliseconds
        == 1_200
    )
    #expect(
        LibraryRefreshPolicy(usesConservativeExternalLoading: true, hasCachedVisibleSnapshot: false).scanStartDelayMilliseconds
        == 0
    )
    #expect(
        LibraryRefreshPolicy(usesConservativeExternalLoading: false, hasCachedVisibleSnapshot: true).scanStartDelayMilliseconds
        == 0
    )
}
