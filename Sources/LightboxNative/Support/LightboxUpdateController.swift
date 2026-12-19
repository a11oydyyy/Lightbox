import AppKit
import SwiftUI

/// One update operation for settings, application menus, and background checks.
/// A menu check answers in the header's notice line; the settings button answers
/// beside itself; a background check reports offers and failures in the header.
@MainActor
final class LightboxUpdateController: ObservableObject {
    static let shared = LightboxUpdateController()
    static let automaticKey = "Lightbox.automaticallyChecksForUpdates"
    static let lastAttemptKey = "Lightbox.lastAutomaticUpdateAttempt"
    static let availableVersionKey = "Lightbox.availableUpdateVersion"
    static let availableDigestKey = "Lightbox.availableUpdateDigest"
    static let lastCheckedKey = "Lightbox.lastUpdateCheck"
    static let checkInterval: TimeInterval = 24 * 60 * 60

    /// Where the operation was asked for, which is where it answers.
    enum Origin {
        case menu, settings, automatic

        /// Where a check chosen from the menu answers.
        static func userCheck(libraryWindowOnScreen: Bool) -> Origin {
            libraryWindowOnScreen ? .menu : .settings
        }
    }

    struct Offer: Equatable {
        let version: String
        let digest: String?
    }

    private(set) var offer: Offer?

    private struct Release {
        var version: String
        var assetURL: URL
        var digest: String
    }

    private let defaults: UserDefaults
    private let fetchRelease: @Sendable () async throws -> LightboxUpdateChecker.CheckResult
    private let prepareUpdate: @Sendable (URL, String) async throws -> URL
    private let applyUpdate: @MainActor (URL, String) throws -> Void
    private var operationInProgress = false
    /// What the last check offered; nil after a relaunch, so install checks again.
    private var offeredRelease: Release?
    private var offerNoticeID: InlineNotice.ID?
    @Published private(set) var updateState = UpdateState.idle
    /// The error behind a failed check or install, for a tooltip.
    @Published private(set) var failureDetail: String?
    @Published private(set) var lastChecked: Date?
    @Published var automaticallyChecksForUpdates: Bool {
        didSet { defaults.set(automaticallyChecksForUpdates, forKey: Self.automaticKey) }
    }

    init(
        defaults: UserDefaults = .standard,
        fetchRelease: @escaping @Sendable () async throws -> LightboxUpdateChecker.CheckResult = {
            try await LightboxUpdateChecker.checkLatestRelease()
        },
        prepareUpdate: @escaping @Sendable (URL, String) async throws -> URL = {
            try await LightboxUpdateInstaller.prepareUpdate(from: $0, expectedDigest: $1)
        },
        applyUpdate: @escaping @MainActor (URL, String) throws -> Void = {
            try LightboxUpdateInstaller.installPreparedUpdate($0, expectedVersion: $1)
            NSApplication.shared.terminate(nil)
        }
    ) {
        self.defaults = defaults
        self.fetchRelease = fetchRelease
        self.prepareUpdate = prepareUpdate
        self.applyUpdate = applyUpdate
        automaticallyChecksForUpdates = defaults.object(forKey: Self.automaticKey) as? Bool ?? true
        lastChecked = defaults.object(forKey: Self.lastCheckedKey) as? Date
        if let version = defaults.string(forKey: Self.availableVersionKey),
           LightboxUpdateChecker.isVersion(version, newerThan: LightboxUpdateChecker.currentAppVersion) {
            offer = Offer(version: version, digest: defaults.string(forKey: Self.availableDigestKey))
            updateState = .available(version)
        }
    }

    static func shouldCheckAutomatically(enabled: Bool, lastAttempt: Date?, now: Date) -> Bool {
        guard enabled else { return false }
        guard let lastAttempt else { return true }
        let interval = now.timeIntervalSince(lastAttempt)
        return interval >= checkInterval || interval < 0
    }

    func checkAutomatically(appState: AppState) async {
        guard !operationInProgress, !updateState.isBusy,
              Self.shouldCheckAutomatically(
                enabled: automaticallyChecksForUpdates,
                lastAttempt: defaults.object(forKey: Self.lastAttemptKey) as? Date,
                now: Date()
              ) else { return }
        defaults.set(Date(), forKey: Self.lastAttemptKey)
        await checkForUpdates(appState: appState, origin: .automatic)
    }

    var menuOffer: Offer? {
        guard case .available = updateState else { return nil }
        return offer
    }

    /// 依點擊時選單顯示的版本處理。沒有可顯示進度的主視窗時，由設定頁確認安裝。
    func performMenuAction(offer: Offer?, appState: AppState, origin: Origin) async {
        if let offer {
            if origin == .menu { await install(offer, appState: appState, origin: origin) }
        } else {
            await checkForUpdates(appState: appState, origin: origin)
        }
    }

    func checkForUpdates(appState: AppState, origin: Origin = .menu) async {
        guard !operationInProgress, !updateState.isBusy else { return }
        operationInProgress = true
        defer { operationInProgress = false }
        guard origin != .automatic || automaticallyChecksForUpdates else { return }
        let previousState = updateState
        let previousDetail = failureDetail
        if origin != .automatic { dismissOffer(in: appState) }
        updateState = .checking
        failureDetail = nil
        // A check that ends within 0.2 s shows only its answer.
        let stopWaiting = origin == .menu
            ? showWork(appState.localized(.checkingForUpdates), after: WorkMotion.appearDelay, in: appState)
            : {}

        do {
            let result = try await fetchRelease()
            stopWaiting()
            if origin == .automatic && !automaticallyChecksForUpdates {
                updateState = previousState
                failureDetail = previousDetail
                return
            }
            dismissOffer(in: appState)
            record(result)
            guard origin != .settings else { return }
            if let offer { offerInstall(offer, in: appState) }
            else if origin == .menu { appState.showNotice(.info(appState.noticeText.upToDate)) }
        } catch {
            stopWaiting()
            if origin == .automatic && !automaticallyChecksForUpdates {
                updateState = previousState
                failureDetail = previousDetail
                return
            }
            dismissOffer(in: appState)
            updateState = .checkFailed
            failureDetail = error.localizedDescription
            guard origin != .settings else { return }
            appState.showNotice(.error(appState.noticeText.updateCheckFailed, detail: failureDetail))
        }
    }

    /// Downloads and installs the offered release, then quits for the relaunch.
    func install(_ confirmed: Offer, appState: AppState, origin: Origin) async {
        guard !operationInProgress, !updateState.isBusy, offer == confirmed,
              updateState == .available(confirmed.version) || updateState == .failed else { return }
        operationInProgress = true
        defer { operationInProgress = false }
        dismissOffer(in: appState)
        updateState = .downloading
        failureDetail = nil
        let stopWaiting = origin == .menu
            ? showWork(appState.localized(.downloadingUpdate), after: WorkMotion.appearDelay, in: appState)
            : {}

        do {
            if offeredRelease == nil {
                record(try await fetchRelease())
            }
            guard let release = offeredRelease else {
                stopWaiting()
                if origin == .menu { appState.showNotice(.info(appState.noticeText.upToDate)) }
                return
            }
            // 重啟後重新確認版本。發行內容變更時，只更新邀請，等使用者再次按下安裝。
            guard release.version == confirmed.version,
                  confirmed.digest == nil || confirmed.digest == release.digest else {
                stopWaiting()
                if origin == .menu, let offer { offerInstall(offer, in: appState) }
                return
            }
            updateState = .downloading
            let stagedAppURL = try await prepareUpdate(release.assetURL, release.digest)
            updateState = .installing
            try applyUpdate(stagedAppURL, release.version)
            stopWaiting()
        } catch {
            stopWaiting()
            updateState = .failed
            failureDetail = error.localizedDescription
            guard origin == .menu else { return }
            appState.showNotice(.error(appState.localized(.updateCheckFailed), detail: failureDetail))
        }
    }

    private func record(_ result: LightboxUpdateChecker.CheckResult) {
        lastChecked = Date()
        defaults.set(lastChecked, forKey: Self.lastCheckedKey)
        switch result {
        case let .updateAvailable(version, _, assetURL, digest):
            offeredRelease = Release(version: version, assetURL: assetURL, digest: digest)
            offer = Offer(version: version, digest: digest)
            defaults.set(digest, forKey: Self.availableDigestKey)
            defaults.set(version, forKey: Self.availableVersionKey)
            updateState = .available(version)
        case let .upToDate(version, _):
            offeredRelease = nil
            offer = nil
            defaults.removeObject(forKey: Self.availableDigestKey)
            defaults.removeObject(forKey: Self.availableVersionKey)
            updateState = .upToDate(version)
        }
    }

    private func offerInstall(_ offer: Offer, in appState: AppState) {
        dismissOffer(in: appState)
        var notice = InlineNotice(text: String(format: appState.localized(.updateAvailableStatus), offer.version))
        notice.dropsOnLeave = true
        let id = notice.id
        notice.action = .init(title: appState.noticeText.install) { [weak self, weak appState] in
            Task { @MainActor in
                guard let self, let appState, self.offerNoticeID == id, appState.statusNotice?.id == id else { return }
                await self.install(offer, appState: appState, origin: .menu)
            }
        }
        offerNoticeID = notice.id
        appState.showNotice(notice)
    }

    private func dismissOffer(in appState: AppState) {
        if let offerNoticeID { appState.dismissNotice(offerNoticeID) }
        offerNoticeID = nil
    }

    /// Stands a "working" line in the header until the returned closure runs.
    private func showWork(_ text: String, after delay: Duration,
                          in appState: AppState) -> @MainActor () -> Void {
        let notice = InlineNotice(text: text)
        let task = Task { @MainActor in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            appState.showNotice(notice)
        }
        return {
            task.cancel()
            appState.dismissNotice(notice.id)
        }
    }
}

enum UpdateState: Equatable {
    case idle
    case checking
    case downloading
    case installing
    case available(String)
    case upToDate(String)
    case checkFailed
    /// The install failed.
    case failed

    var isBusy: Bool {
        switch self {
        case .checking, .downloading, .installing:
            return true
        case .idle, .available, .upToDate, .checkFailed, .failed:
            return false
        }
    }
}
