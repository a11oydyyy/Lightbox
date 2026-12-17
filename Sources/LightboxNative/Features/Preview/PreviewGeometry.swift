import CoreGraphics

enum PreviewGeometry {
    static let horizontalMargin: CGFloat = 88
    /// The fitted image band: the top clears the close button, the bottom
    /// leaves room for the file name and details under the image.
    static let topMargin: CGFloat = 64
    static let bottomMargin: CGFloat = 120
    /// Gap from the image to the file name and details below it.
    static let controlsGap: CGFloat = 24
    /// The details never sit closer than this to the window's bottom edge.
    static let controlsBottomMargin: CGFloat = 28
    /// The details never ride up closer than this to the image.
    static let controlsMinimumGap: CGFloat = 8

    /// Top edge of the details block: just below the image, lifted only as far
    /// as needed to keep the bottom margin. Anchored by its top so details that
    /// load later (camera, exposure) grow downward instead of shifting it.
    /// When the block is too tall for both, it gives up bottom margin rather
    /// than covering the image.
    static func controlsTop(imageBottom: CGFloat, controlsHeight: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        max(
            imageBottom + controlsMinimumGap,
            min(imageBottom + controlsGap, viewportHeight - controlsBottomMargin - controlsHeight)
        )
    }

    static func previewSize(assetSize: CGSize, viewport: CGSize) -> CGSize {
        // Fill the window: side margins leave room for the step buttons, and the
        // asymmetric vertical band keeps the metadata block below the image.
        let maxWidth = max(220, viewport.width - 2 * horizontalMargin)
        let maxHeight = max(220, viewport.height - topMargin - bottomMargin)
        let scale = min(1, maxWidth / max(1, assetSize.width), maxHeight / max(1, assetSize.height))
        return CGSize(width: assetSize.width * scale, height: assetSize.height * scale)
    }

    static func sourceFrame(recordedFrame: CGRect?, fallbackSize: CGSize, viewport: CGSize) -> CGRect {
        guard let recordedFrame, recordedFrame.width > 1, recordedFrame.height > 1 else {
            return centeredFrame(size: fallbackSize, viewport: viewport)
        }
        return recordedFrame
    }

    static func visibleFrame(
        isPresented: Bool,
        sourceFrame: CGRect,
        previewSize: CGSize,
        viewport: CGSize
    ) -> CGRect {
        guard isPresented else { return sourceFrame }
        return centeredFrame(size: previewSize, viewport: viewport)
    }

    static func loupeReturnFrame(from start: CGRect, to end: CGRect, progress: CGFloat) -> CGRect {
        let t = min(1, max(0, progress))
        return CGRect(x: start.minX + (end.minX - start.minX) * t,
                      y: start.minY + (end.minY - start.minY) * t,
                      width: start.width + (end.width - start.width) * t,
                      height: start.height + (end.height - start.height) * t)
    }

    static func scale(sourceFrame: CGRect, previewSize: CGSize) -> CGSize {
        CGSize(
            width: sourceFrame.width / max(1, previewSize.width),
            height: sourceFrame.height / max(1, previewSize.height)
        )
    }

    static func compensatedCornerRadius(
        displayRadius: CGFloat,
        scale: CGSize,
        maxRadius: CGFloat
    ) -> CGFloat {
        let minimumScale = max(0.001, min(abs(scale.width), abs(scale.height)))
        return min(maxRadius, displayRadius / minimumScale)
    }

    private static func centeredFrame(size: CGSize, viewport: CGSize) -> CGRect {
        CGRect(
            x: (viewport.width - size.width) / 2,
            y: topMargin + (viewport.height - topMargin - bottomMargin - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}
