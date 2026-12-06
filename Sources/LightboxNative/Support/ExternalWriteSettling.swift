import Foundation

/// Spacing of library refreshes while another program writes into the open
/// folder. A refresh waits for a short quiet spell so a burst becomes one
/// refresh, but never longer than `maxWait` after the first change: a long
/// burst then refreshes about once a second, rather than once at the end.
struct RefreshDebounce {
    var quiet: Duration = .milliseconds(260)
    var maxWait: Duration = .milliseconds(1_000)
    private var firstPending: ContinuousClock.Instant?

    /// How long to wait from `now` for a change that was just reported.
    mutating func delay(now: ContinuousClock.Instant = .now, atLeast minimum: Duration = .zero) -> Duration {
        let first = firstPending ?? now
        firstPending = first
        let remaining = maxWait - first.duration(to: now)
        return max(minimum, max(.zero, min(quiet, remaining)))
    }

    /// The refresh started; the next change begins a new burst.
    mutating func fired() {
        firstPending = nil
    }
}

/// Files another program is still writing: modified a moment ago. They stay as
/// they were (or stay out of the gallery, when new) until they have been quiet
/// for `window`, so a half-written file is not listed with a growing size,
/// probed for dimensions or decoded for a thumbnail.
enum ExternalWriteSettling {
    static let window: TimeInterval = 0.5

    struct Result {
        var assets: [LightboxAsset]
        /// When to look again: how long until the newest unsettled file counts as settled.
        var recheckAfter: TimeInterval?
    }

    static func settle(
        snapshot: [LightboxAsset],
        existing: [LightboxAsset],
        now: Date = Date(),
        window: TimeInterval = ExternalWriteSettling.window,
        key: (LightboxAsset) -> String?
    ) -> Result {
        var unsettledKeys: [String] = []
        var newestAge = window
        for asset in snapshot {
            guard let modified = asset.contentModifiedAt else { continue }
            let age = now.timeIntervalSince(modified)
            // A time in the future (clock skew) counts as being written now.
            guard age < window, let key = key(asset) else { continue }
            unsettledKeys.append(key)
            newestAge = min(newestAge, max(0, age))
        }
        guard !unsettledKeys.isEmpty else { return Result(assets: snapshot, recheckAfter: nil) }
        let unsettled = Set(unsettledKeys)
        let known = Dictionary(existing.compactMap { asset in key(asset).map { ($0, asset) } },
                               uniquingKeysWith: { first, _ in first })
        let assets = snapshot.compactMap { asset -> LightboxAsset? in
            guard let key = key(asset), unsettled.contains(key) else { return asset }
            return known[key]
        }
        return Result(assets: assets, recheckAfter: window - newestAge + 0.05)
    }
}
