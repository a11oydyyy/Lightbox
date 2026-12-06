import Foundation

/// The culling loop's performance budget: one place for the limits tests check.
/// All figures are milliseconds. Tests run a debug build in parallel with other
/// work, so each limit sits several times above a measured run; they catch a
/// regression in kind (a decode on the main actor, a refresh per file), not a few percent.
///
/// The probes (`InteractionResponsivenessProbeTests`, env-gated, release builds on a
/// real library) enforce `mainActorStall`, `coldStartMainActorStall` and `frameWork`
/// when `LIGHTBOX_ENFORCE_RESPONSIVENESS` / `LIGHTBOX_ENFORCE_FRAME_WORK` are set.
enum PerformanceBudget {
    /// The longest the main actor may be unavailable during one interaction.
    static let mainActorStall = 100.0
    /// The same, while a folder first opens and loads.
    static let coldStartMainActorStall = 500.0
    /// Layout and update work per frame at 60 Hz.
    static let frameWork = 16.67

    /// Main-actor cost of one cheap interaction, such as selecting a card.
    static let interactionMainActor = (p95: 16.67, max: mainActorStall)

    /// From pressing next or previous in the preview until the next image is the one shown.
    static let previewStepShown = 50.0
    /// From pressing P or X until the Finder tag has been written.
    static let markWritten = 150.0
    /// Switching the sort of a 5,000-image library.
    static let resort5000 = 300.0
    /// A 24-megapixel JPEG's gallery thumbnail (1024 px) and preview (2400 px), decoded cold.
    static let largeJPEGThumbnail = 250.0
    static let largeJPEGPreview = 400.0

    /// First gallery thumbnail and the sharper preview for a large TIFF (8000 × 6000, LZW).
    static let largeTIFFFirstThumbnail = 1_000.0
    /// A 16-bit LZW 8000 × 6000 TIFF (~339 MB) costs about 1.3 s of ImageIO full decode on an
    /// M4 Pro (real-app test, 2026-11-20); tier sharing cannot avoid that first decode.
    static let largeTIFF16BitFirstThumbnail = 2_000.0
    static let largeTIFFPreview = 1_500.0
    /// Decoding the same large file for a second quality tier may cost at most this
    /// fraction of its first decode: the first decode should leave the next tier ready.
    static let secondTierDecodeFraction = 0.35

    /// External writes: a 200-file burst written over about four seconds.
    /// Library refreshes may not run per file; the most a burst may cause.
    static let burstRefreshes = 12
    /// How long after the last write the gallery shows every file as it is on disk.
    static let burstSettle = 2_500.0
}
