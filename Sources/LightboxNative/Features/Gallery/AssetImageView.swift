import AppKit
import SwiftUI

struct AssetImageDisplayState {
    private(set) var assetID: LightboxAsset.ID
    private(set) var image: NSImage?

    mutating func prepare(for assetID: LightboxAsset.ID, seed: NSImage?) {
        if self.assetID != assetID {
            self.assetID = assetID
            image = seed
        } else if let seed {
            image = seed
        }
    }

    mutating func applyDecoded(_ image: NSImage?, for assetID: LightboxAsset.ID) {
        guard self.assetID == assetID, let image else { return }
        self.image = image
    }

    mutating func clear() {
        image = nil
    }
}

struct AssetImageView: View {
    var asset: LightboxAsset
    var contentMode: ContentMode = .fill
    var quality: ImageCacheQuality = .thumbnail
    var decodePriority: ImageDecodePriority = .normal
    var loadsImage = true
    @LightboxViewState private var displayState: AssetImageDisplayState
    @LightboxViewState private var requestID = UUID()
    @LightboxViewState private var imageRequest: ImageCacheRequest?

    init(
        asset: LightboxAsset,
        contentMode: ContentMode = .fill,
        quality: ImageCacheQuality = .thumbnail,
        decodePriority: ImageDecodePriority = .normal,
        loadsImage: Bool = true
    ) {
        self.asset = asset
        self.contentMode = contentMode
        self.quality = quality
        self.decodePriority = decodePriority
        self.loadsImage = loadsImage
        _displayState = State(initialValue: AssetImageDisplayState(
            assetID: asset.id,
            image: Self.seedImage(for: asset, quality: quality, loadsImage: loadsImage)
        ))
    }

    var body: some View {
        GeometryReader { proxy in
            imageContent
                .frame(width: max(1, proxy.size.width), height: max(1, proxy.size.height))
                .clipped()
        }
    }

    @ViewBuilder
    private var imageContent: some View {
        Group {
            if let image = displayState.image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(interpolationQuality)
                    .antialiased(true)
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder
            }
        }
        .task(id: Self.imageRequestIdentity(for: asset, quality: quality, loadsImage: loadsImage)) {
            imageRequest?.cancel()
            imageRequest = nil
            guard loadsImage else {
                displayState.clear()
                requestID = UUID()
                return
            }

            guard let url = asset.sourceURL else {
                displayState.clear()
                return
            }
            let knownFileSignature = Self.knownFileSignature(for: asset)
            let seed = Self.seedImage(
                for: asset,
                quality: quality,
                loadsImage: loadsImage,
                knownFileSignature: knownFileSignature
            )
            displayState.prepare(for: asset.id, seed: seed)

            let currentRequestID = UUID()
            requestID = currentRequestID
            imageRequest = ImageCache.shared.image(
                for: url,
                quality: quality,
                knownFileSignature: knownFileSignature,
                priority: decodePriority
            ) { image in
                guard requestID == currentRequestID else { return }
                var transaction = Transaction()
                transaction.animation = nil
                withTransaction(transaction) {
                    displayState.applyDecoded(image, for: asset.id)
                }
                imageRequest = nil
            }
        }
        .onChange(of: decodePriority) { _, priority in
            imageRequest?.updatePriority(priority)
        }
        .onDisappear {
            imageRequest?.cancel()
            imageRequest = nil
            displayState.clear()
            requestID = UUID()
        }
    }

    private var interpolationQuality: Image.Interpolation {
        switch quality {
        case .preview, .comparison:
            return .high
        case .thumbnail, .thumbnailBalanced, .thumbnailFast, .thumbnailEmbedded:
            return .medium
        }
    }

    private var placeholder: some View {
        Color.clear
    }

    private static func seedImage(
        for asset: LightboxAsset,
        quality: ImageCacheQuality,
        loadsImage: Bool,
        knownFileSignature: FileContentSignature? = nil
    ) -> NSImage? {
        guard loadsImage, let url = asset.sourceURL else { return nil }
        return ImageCache.shared.bestCachedImage(
            for: url,
            quality: quality,
            knownFileSignature: knownFileSignature ?? Self.knownFileSignature(for: asset)
        )
    }

    static func imageRequestIdentity(
        for asset: LightboxAsset,
        quality: ImageCacheQuality,
        loadsImage: Bool
    ) -> String {
        let signature = asset.fileContentSignature?.cacheKeyComponent ?? "missing"
        return "\(asset.sourceURL?.path ?? ""):\(signature):\(quality.rawValue):\(loadsImage)"
    }

    static func knownFileSignature(for asset: LightboxAsset) -> FileContentSignature? {
        asset.fileContentSignature
    }
}

extension AssetImageView {
    func imageDecodePriority(_ priority: ImageDecodePriority) -> AssetImageView {
        var view = self
        view.decodePriority = priority
        return view
    }
}
