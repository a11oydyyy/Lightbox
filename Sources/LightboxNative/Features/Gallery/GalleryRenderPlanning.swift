import SwiftUI

enum GalleryScrollDirection: Equatable {
    case stationary
    case up
    case down
}

struct GalleryImagePriorityPlanner {
    static let maxPrioritizedAssetCount = 36

    static func displayQuality(
        baseQuality: ImageCacheQuality,
        isPrioritized: Bool,
        prefersFastRawThumbnails: Bool = false,
        permitsFullThumbnailPromotion: Bool = true,
        isSettledVisible: Bool = false,
        requiredPixelSize: CGFloat = .infinity
    ) -> ImageCacheQuality {
        let quality = sharpQuality(
            baseQuality: baseQuality, isPrioritized: isPrioritized,
            prefersFastRawThumbnails: prefersFastRawThumbnails,
            permitsFullThumbnailPromotion: permitsFullThumbnailPromotion,
            isSettledVisible: isSettledVisible, requiredPixelSize: requiredPixelSize
        )
        // Cards scrolling past or waiting offscreen show whatever preview the
        // file embeds (cheap, even over a network share); visible cards get a
        // sharp image once scrolling settles. A sharper image already decoded
        // keeps showing, since the cache serves the best tier it has.
        guard !isSettledVisible, quality == .thumbnailFast || quality == .thumbnailBalanced else { return quality }
        return .thumbnailEmbedded
    }

    private static func sharpQuality(
        baseQuality: ImageCacheQuality,
        isPrioritized: Bool,
        prefersFastRawThumbnails: Bool,
        permitsFullThumbnailPromotion: Bool,
        isSettledVisible: Bool,
        requiredPixelSize: CGFloat
    ) -> ImageCacheQuality {
        // Storage and library size limit work while moving, not final on-screen quality.
        // Keep sufficient decoded pixels while moving and at rest. Small cards
        // must not repeatedly alternate between 480- and 1024-pixel requests.
        if requiredPixelSize <= CGFloat(baseQuality.maxPixelSize) { return baseQuality }
        if isSettledVisible {
            return requiredPixelSize <= CGFloat(ImageCacheQuality.thumbnailBalanced.maxPixelSize)
                ? .thumbnailBalanced : .thumbnail
        }
        guard isPrioritized else { return baseQuality }
        guard permitsFullThumbnailPromotion else {
            switch baseQuality {
            case .thumbnailEmbedded, .thumbnailFast:
                return .thumbnailBalanced
            case .thumbnailBalanced:
                return .thumbnailBalanced
            case .thumbnail, .preview, .comparison:
                return baseQuality
            }
        }
        guard prefersFastRawThumbnails else { return .thumbnail }

        switch baseQuality {
        case .thumbnailEmbedded, .thumbnailFast:
            return .thumbnailBalanced
        case .thumbnailBalanced:
            return .thumbnailBalanced
        case .thumbnail, .preview, .comparison:
            return baseQuality
        }
    }

    static func isVisible(_ frame: CGRect?, viewportHeight: CGFloat) -> Bool {
        guard let frame, viewportHeight > 0 else { return false }
        return frame.maxY > 0 && frame.minY < viewportHeight
    }

    static func prioritizedAssetIDs(
        activeAssets: [LightboxAsset],
        assetFrames: [LightboxAsset.ID: CGRect],
        viewportHeight: CGFloat,
        scrollDirection: GalleryScrollDirection,
        maxPrioritizedAssetCount: Int = Self.maxPrioritizedAssetCount
    ) -> Set<LightboxAsset.ID> {
        guard !assetFrames.isEmpty else {
            return Set(activeAssets.prefix(24).map(\.id))
        }

        let viewportHeight = max(1, viewportHeight)
        let leadingMargin: CGFloat
        let trailingMargin: CGFloat
        switch scrollDirection {
        case .stationary:
            leadingMargin = viewportHeight * 0.35
            trailingMargin = viewportHeight * 0.35
        case .up:
            leadingMargin = viewportHeight * 0.70
            trailingMargin = viewportHeight * 0.20
        case .down:
            leadingMargin = viewportHeight * 0.20
            trailingMargin = viewportHeight * 0.70
        }

        let priorityRange = (-leadingMargin)...(viewportHeight + trailingMargin)
        var candidates: [(id: LightboxAsset.ID, distance: CGFloat)] = []
        let focusY: CGFloat
        switch scrollDirection {
        case .stationary:
            focusY = viewportHeight * 0.5
        case .up:
            focusY = 0
        case .down:
            focusY = viewportHeight
        }
        for (id, frame) in assetFrames where frame.maxY >= priorityRange.lowerBound && frame.minY <= priorityRange.upperBound {
            candidates.append((id: id, distance: abs(frame.midY - focusY)))
        }

        var ids = Set(candidates
            .sorted { $0.distance < $1.distance }
            .prefix(maxPrioritizedAssetCount)
            .map(\.id))
        if ids.isEmpty {
            ids.formUnion(activeAssets.prefix(24).map(\.id))
        }
        return ids
    }
}

struct GalleryAssetFrameLifecycle {
    private static let scrollUpdateThreshold: CGFloat = 24
    private static let comparisonTolerance: CGFloat = 0.5

    static func activeFrames(
        _ frames: [LightboxAsset.ID: CGRect],
        activeAssetIDs: Set<LightboxAsset.ID>
    ) -> [LightboxAsset.ID: CGRect] {
        frames.reduce(into: [:]) { result, entry in
            guard activeAssetIDs.contains(entry.key) else { return }
            result[entry.key] = entry.value
        }
    }

    static func replacementFrames(
        current: [LightboxAsset.ID: CGRect],
        incoming: [LightboxAsset.ID: CGRect],
        activeAssetIDs: Set<LightboxAsset.ID>
    ) -> [LightboxAsset.ID: CGRect]? {
        let next = activeFrames(incoming, activeAssetIDs: activeAssetIDs)
        guard current != next else { return nil }
        guard Set(current.keys) == Set(next.keys),
              let firstID = next.keys.first,
              let firstCurrentFrame = current[firstID],
              let firstNextFrame = next[firstID]
        else {
            return next
        }

        let verticalShift = firstNextFrame.minY - firstCurrentFrame.minY
        let isUniformVerticalTranslation = next.allSatisfy { id, nextFrame in
            guard let currentFrame = current[id] else { return false }
            return abs(nextFrame.minX - currentFrame.minX) <= comparisonTolerance
                && abs(nextFrame.width - currentFrame.width) <= comparisonTolerance
                && abs(nextFrame.height - currentFrame.height) <= comparisonTolerance
                && abs((nextFrame.minY - currentFrame.minY) - verticalShift) <= comparisonTolerance
        }

        if isUniformVerticalTranslation, abs(verticalShift) <= scrollUpdateThreshold {
            return nil
        }
        return next
    }
}

struct GalleryAssetFrameSnapshot: Equatable {
    var selectionFrames: [LightboxAsset.ID: CGRect] = [:]
    var previewFrames: [LightboxAsset.ID: CGRect] = [:]

    mutating func merge(_ next: GalleryAssetFrameSnapshot) {
        selectionFrames.merge(next.selectionFrames, uniquingKeysWith: { _, new in new })
        previewFrames.merge(next.previewFrames, uniquingKeysWith: { _, new in new })
    }
}

@MainActor
final class GalleryFrameUpdateCoordinator {
    private var snapshot = GalleryAssetFrameSnapshot()
    private var pendingActiveAssetIDs: Set<LightboxAsset.ID> = []
    private var task: Task<Void, Never>?

    func submit(
        _ snapshot: GalleryAssetFrameSnapshot,
        activeAssetIDs: Set<LightboxAsset.ID>,
        apply: @escaping @MainActor (GalleryAssetFrameSnapshot, Set<LightboxAsset.ID>) -> Void
    ) {
        self.snapshot.merge(snapshot)
        pendingActiveAssetIDs = activeAssetIDs
        guard task == nil else { return }

        task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(16))
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            apply(self.snapshot, self.pendingActiveAssetIDs)
        }
    }

    func flush(apply: @MainActor (GalleryAssetFrameSnapshot, Set<LightboxAsset.ID>) -> Void) {
        task?.cancel()
        task = nil
        apply(snapshot, pendingActiveAssetIDs)
    }

    func remove(
        _ assetID: LightboxAsset.ID,
        activeAssetIDs: Set<LightboxAsset.ID>,
        apply: @escaping @MainActor (GalleryAssetFrameSnapshot, Set<LightboxAsset.ID>) -> Void
    ) {
        snapshot.selectionFrames.removeValue(forKey: assetID)
        snapshot.previewFrames.removeValue(forKey: assetID)
        submit(GalleryAssetFrameSnapshot(), activeAssetIDs: activeAssetIDs, apply: apply)
    }

    func cancel() {
        task?.cancel()
        task = nil
        snapshot = GalleryAssetFrameSnapshot()
        pendingActiveAssetIDs = []
    }
}

@MainActor
final class GalleryMasonryColumnCache {
    private struct Key: Equatable {
        var columnCount: Int
        var itemWidthTenths: Int
    }

    private struct Entry {
        var key: Key
        var revision: Int
        var assets: [LightboxAsset]
        var columns: [[LightboxAsset]]
    }

    // Keep each search group warm without retaining every intermediate resize width.
    private var columnsByIdentity: [String: Entry] = [:]

    func columns(
        identity: String,
        revision: Int,
        assets: [LightboxAsset],
        columnCount: Int,
        itemWidth: CGFloat,
        preservesColumnAssignment: Bool = false,
        compute: () -> [[LightboxAsset]]
    ) -> [[LightboxAsset]] {
        let key = Key(
            columnCount: columnCount,
            itemWidthTenths: Int((itemWidth * 10).rounded())
        )
        if preservesColumnAssignment, var cached = columnsByIdentity[identity],
           cached.revision == revision, cached.key.columnCount == columnCount {
            // A continuous zoom resizes the same cards until the column count
            // changes. Re-packing them at each pointer sample creates needless
            // identity moves and lazy-stack layout work.
            cached.key = key
            columnsByIdentity[identity] = cached
            return cached.columns
        }
        if var cached = columnsByIdentity[identity], cached.key == key {
            if cached.revision == revision { return cached.columns }
            // A metadata update in one recursive folder must not reflow every folder.
            // Compare full assets once per revision so cached card metadata stays current.
            if cached.assets == assets {
                cached.revision = revision
                columnsByIdentity[identity] = cached
                return cached.columns
            }
            // Tag/name/file-signature updates should refresh cards without re-packing
            // every masonry column. Only order and aspect ratio determine geometry.
            if cached.assets.count == assets.count,
               zip(cached.assets, assets).allSatisfy({ $0.id == $1.id && $0.aspectRatio == $1.aspectRatio }) {
                let updated = Dictionary(assets.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
                cached.columns = cached.columns.map { $0.map { updated[$0.id] ?? $0 } }
                cached.assets = assets
                cached.revision = revision
                columnsByIdentity[identity] = cached
                return cached.columns
            }
        }

        let columns = compute()
        columnsByIdentity[identity] = Entry(key: key, revision: revision, assets: assets, columns: columns)
        return columns
    }

    func retain(identities: Set<String>) {
        columnsByIdentity = columnsByIdentity.filter { identities.contains($0.key) }
    }

    func removeAll() {
        columnsByIdentity.removeAll(keepingCapacity: true)
    }
}

struct GalleryPerformanceProfile: Equatable {
    static var current: GalleryPerformanceProfile {
        GalleryPerformanceProfile()
    }

    var maxPrioritizedAssetCount: Int {
        GalleryImagePriorityPlanner.maxPrioritizedAssetCount
    }

    func initialImageLoadWindow(prefersFastRawThumbnails: Bool) -> Int {
        prefersFastRawThumbnails ? 30 : 48
    }

    func preloadMargin(viewportHeight: CGFloat, prefersFastRawThumbnails: Bool) -> CGFloat {
        viewportHeight * (prefersFastRawThumbnails ? 0.55 : 1.0)
    }

    func thumbnailQuality(assetCount: Int, usesConservativeExternalLoading: Bool) -> ImageCacheQuality {
        if assetCount >= 700 || (usesConservativeExternalLoading && assetCount >= 320) {
            return .thumbnailFast
        }
        if assetCount >= 240 || (usesConservativeExternalLoading && assetCount >= 80) {
            return .thumbnailBalanced
        }
        return .thumbnail
    }

    func permitsFullThumbnailPromotion(assetCount: Int, usesConservativeExternalLoading: Bool) -> Bool {
        !(usesConservativeExternalLoading && assetCount >= 80)
    }
}
