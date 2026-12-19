import AppKit
import Foundation
import Testing
@testable import LightboxNative

@MainActor
private func offer(_ text: String, perform: @escaping @MainActor () -> Void = {}) -> InlineNotice {
    var notice = InlineNotice(text: text)
    notice.action = .init(title: "Act", perform: perform)
    return notice
}

@Test @MainActor func noticesReplaceExpireAndUncoverAStandingOffer() async {
    let state = makeTestAppState()
    state.libraryLoadingStatus = nil  // Progress would take the line first.
    let standing = offer("offer")
    state.showNotice(standing)
    #expect(state.statusNotice?.id == standing.id)
    #expect(state.navigationActivityText == "offer ·")

    state.showNotice(.error("first"))
    state.showNotice(.error("second"))
    #expect(state.statusNotice?.text == "second")
    #expect(state.statusNotice?.kind == .error)
    #expect(state.navigationActivityText == "second")

    var brief = InlineNotice.info("brief")
    brief.lifetime = .milliseconds(20)
    state.showNotice(brief)
    #expect(state.statusNotice?.text == "brief")
    await waitWhile { state.transientNotice != nil }
    #expect(state.statusNotice?.id == standing.id)

    state.dismissNotice(standing.id)
    #expect(state.statusNotice == nil)
    #expect(InlineNotice.errorLifetime == .seconds(6))
    #expect(InlineNotice.shortName(String(repeating: "a", count: 80) + ".jpg").count == 32)
}

@Test @MainActor func standingNoticesFollowTheFolderOnScreen() {
    let state = makeTestAppState()
    let first = URL(fileURLWithPath: "/tmp/notice-a", isDirectory: true)
    let second = URL(fileURLWithPath: "/tmp/notice-b", isDirectory: true)
    state.currentFolderURL = first
    var scoped = offer("scoped")
    scoped.folderPath = first.standardizedFileURL.path
    var leaving = offer("leaving")
    leaving.dropsOnLeave = true
    state.showNotice(scoped)
    state.showNotice(leaving)
    #expect(state.statusNotice?.text == "leaving")

    state.currentFolderURL = second
    #expect(state.statusNotice == nil)
    state.currentFolderURL = first
    #expect(state.statusNotice?.text == "scoped")
}

private struct FetchFailure: Error {}

@MainActor
private func updateController(
    fetch: @escaping @Sendable () async throws -> LightboxUpdateChecker.CheckResult,
    prepare: @escaping @Sendable (URL, String) async throws -> URL = { url, _ in url },
    apply: @escaping @MainActor (URL, String) throws -> Void = { _, _ in }
) -> LightboxUpdateController {
    LightboxUpdateController(defaults: LightboxTestUserDefaults()!, fetchRelease: fetch,
                             prepareUpdate: prepare, applyUpdate: apply)
}

private let newerRelease = LightboxUpdateChecker.CheckResult.updateAvailable(
    version: "9.0.0", releaseURL: LightboxUpdateChecker.repositoryURL,
    assetURL: LightboxUpdateChecker.repositoryURL, digest: "sha256:" + String(repeating: "a", count: 64))

/// An alert here would block the run: these all return without one.
@Test @MainActor func updateChecksAnswerWhereTheyWereAsked() async {
    let state = makeTestAppState()
    let current = updateController(fetch: {
        .upToDate(version: "1.0.0", releaseURL: LightboxUpdateChecker.repositoryURL)
    })
    await current.checkForUpdates(appState: state, origin: .menu)
    #expect(state.statusNotice?.text == state.noticeText.upToDate)

    let failing = updateController(fetch: { throw FetchFailure() })
    await failing.checkForUpdates(appState: state, origin: .menu)
    #expect(failing.updateState == .checkFailed)
    #expect(state.statusNotice?.text == state.noticeText.updateCheckFailed)
    #expect(state.statusNotice?.kind == .error)
    #expect(state.statusNotice?.detail == failing.failureDetail)

    for origin in [LightboxUpdateController.Origin.settings, .automatic] {
        let quiet = makeTestAppState()
        let controller = updateController(fetch: { newerRelease })
        await controller.checkForUpdates(appState: quiet, origin: origin)
        #expect(controller.updateState == .available("9.0.0"))
        if origin == .settings { #expect(quiet.statusNotice == nil) }
        else { #expect(quiet.statusNotice?.action?.title == quiet.noticeText.install) }
    }
}

@Test @MainActor func updateOfferInstallsFromItsInlineButton() async {
    let state = makeTestAppState()
    var installed: [String] = []
    let controller = updateController(fetch: { newerRelease }, apply: { _, version in installed.append(version) })
    await controller.checkForUpdates(appState: state, origin: .menu)
    #expect(installed.isEmpty, "A check only offers")
    #expect(state.statusNotice?.action?.title == state.noticeText.install)

    state.statusNotice?.action?.perform()
    await waitWhile { installed.isEmpty }
    #expect(installed == ["9.0.0"])
    #expect(state.statusNotice == nil)
}

@Test @MainActor func updateInstallFailureStaysInPlace() async throws {
    let state = makeTestAppState()
    let controller = updateController(fetch: { newerRelease }, prepare: { _, _ in throw FetchFailure() })
    await controller.checkForUpdates(appState: state)
    let offer = try #require(controller.offer)
    await controller.install(offer, appState: state, origin: .menu)
    #expect(controller.updateState == .failed)
    #expect(controller.failureDetail != nil)
    #expect(state.statusNotice?.text == state.localized(.updateCheckFailed))
    #expect(state.statusNotice?.kind == .error)
}

@Test func unavailableFolderMarkClearsOnlyFromItsOwnRow() {
    var mark = UnavailableFolderMark()
    mark.mark("/a")
    #expect(mark.path == "/a")
    #expect(mark.nudge(for: "/a") == 1)
    #expect(mark.nudge(for: "/b") == 0)
    mark.clear("/b")
    #expect(mark.path == "/a")
    mark.clear("/a")
    #expect(mark.path == nil)
    mark.mark("/a")
    #expect(mark.nudge(for: "/a") == 2, "A second failed click nudges again")
    mark.clear()
    #expect(mark.path == nil)
}

@Test @MainActor func failedTrashNudgesTheCardAndSaysSo() async {
    let state = makeTestAppState(systemTrashMover: { _ in false })
    let asset = previewRouteAsset(id: "kept", name: "kept.jpg", addedAt: 0,
                                  sourceURL: URL(fileURLWithPath: "/tmp/kept.jpg"))
    state.moveAssetsToSystemTrash([asset])
    await state.fileOperationTask?.value
    #expect(state.statusNotice?.text == state.noticeText.trashFailed)
    #expect(state.statusNotice?.detail == "kept.jpg")
    #expect(state.assetNudges["kept"] != nil)
}

@Test @MainActor func unfinishedRenameOfferRestoresTheFile() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxOffer-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let leftover = folder.appendingPathComponent(StaleTemporaryItems.renameTemporaryName(index: 0, original: "a.jpg"))
    try Data([1]).write(to: leftover)

    let state = makeTestAppState()
    state.currentFolderURL = folder
    state.offerUnfinishedRenames([leftover], in: folder)
    let notice = try #require(state.statusNotice)
    #expect(notice.text == StaleTemporaryItems.Text(state.appLanguage).title(count: 1))
    notice.action?.perform()
    await waitWhile { !FileManager.default.fileExists(atPath: folder.appendingPathComponent("a.jpg").path) }
    #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("a.jpg").path))
    #expect(state.statusNotice == nil)
}

@Test @MainActor func headerShowsANoticeWithItsButtonAndErrorsInRed() throws {
    let state = makeTestAppState()
    state.libraryLoadingStatus = nil
    let header = NativeNavigationBar(appState: state)
    header.frame = NSRect(x: 0, y: 0, width: 900, height: 52)
    var performed = 0
    state.showNotice(offer("9.0.0") { performed += 1 })
    header.refresh()
    header.layoutSubtreeIfNeeded()

    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    let label = try #require(descendants(header).compactMap { $0 as? NativeProgressLabel }.first)
    let button = try #require(descendants(header).compactMap { $0 as? NSButton }.first { $0.title == "Act" })
    #expect(label.stringValue == "9.0.0 ·")
    #expect(!button.isHidden)
    #expect(button.superview === label.superview)
    #expect(button.frame.minX >= label.frame.maxX)
    #expect(button.frame.width > 0)
    button.performClick(nil)
    #expect(performed == 1)

    state.showNotice(.error("no"))
    header.refresh()
    header.layoutSubtreeIfNeeded()
    #expect(label.stringValue == "no")
    #expect(label.textColor == .systemRed)
    #expect(button.isHidden)
}

@Test @MainActor func addingATagAFileAlreadyHasIsNotAFailure() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTag-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("a.jpg")
    try Data([1]).write(to: file)
    #expect(FinderTagStore.setColorTags(["Red"], for: file))

    let state = makeTestAppState()
    let asset = previewRouteAsset(id: "tagged", name: "a.jpg", addedAt: 0, sourceURL: file)
    state.applyTag("Red", to: asset)
    await state.tagMutationTask?.value
    #expect(state.statusNotice?.text != state.noticeText.tagFailed)
    #expect(state.assetNudges.isEmpty)
    #expect(FinderTagStore.colorTags(for: file) == ["Red"])
}

@Test @MainActor func aTagThatCannotBeWrittenNudgesTheCardAndSaysSo() async throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTag-\(UUID()).jpg")
    try Data([1]).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let state = makeTestAppState(finderTagWriter: { _, _ in false })
    let asset = previewRouteAsset(id: "locked", name: "a.jpg", addedAt: 0, sourceURL: file)
    state.applyTag("Red", to: asset)
    await state.tagMutationTask?.value
    #expect(state.statusNotice?.text == state.noticeText.tagFailed)
    #expect(state.assetNudges["locked"] != nil)
}

@Test func aMenuCheckAnswersInSettingsWithoutALibraryWindow() {
    #expect(LightboxUpdateController.Origin.userCheck(libraryWindowOnScreen: true) == .menu)
    #expect(LightboxUpdateController.Origin.userCheck(libraryWindowOnScreen: false) == .settings)
}

@Test @MainActor func blockedNoticeKeepsItsLifetimeAndSurvivesStandingOffers() async throws {
    let state = makeTestAppState()
    await state.libraryLoadTask?.value
    state.libraryLoadingStatus = .init(phase: .preparingPreviews, processed: 1, total: 3)
    var error = InlineNotice.error("failed")
    error.lifetime = .milliseconds(30)
    state.showNotice(error)
    state.showNotice(offer("other"))
    #expect(state.headerNotice == nil)
    try await Task.sleep(for: .milliseconds(80))
    #expect(state.libraryLoadingStatus != nil)
    #expect(state.transientNotice?.id == error.id)
    state.editingHeaderPath = true
    state.libraryLoadingStatus = nil
    try await Task.sleep(for: .milliseconds(80))
    #expect(state.transientNotice?.id == error.id)
    state.editingHeaderPath = false
    #expect(state.headerNotice?.id == error.id)
    await waitWhile { state.transientNotice != nil }
    #expect(state.headerNotice?.text == "other")
}

@Test @MainActor func changedReleaseRequiresANewConfirmationAfterRestart() async throws {
    for (version, digest) in [("8.9.0", "old"), ("9.0.0", "changed")] {
        let defaults = try #require(LightboxTestUserDefaults())
        defaults.set(version, forKey: LightboxUpdateController.availableVersionKey)
        defaults.set(digest, forKey: LightboxUpdateController.availableDigestKey)
        var installed: [String] = []
        let state = makeTestAppState()
        let updater = LightboxUpdateController(defaults: defaults, fetchRelease: { newerRelease },
            prepareUpdate: { url, _ in url }, applyUpdate: { _, version in installed.append(version) })
        let original = try #require(updater.offer)
        await updater.install(original, appState: state, origin: .settings)
        #expect(installed.isEmpty)
        #expect(updater.updateState == .available("9.0.0"))
        let current = try #require(updater.offer)
        #expect(current != original)
        await updater.install(original, appState: state, origin: .settings)
        #expect(installed.isEmpty)
        await updater.install(current, appState: state, origin: .settings)
        #expect(installed == ["9.0.0"])
    }
}

@Test @MainActor func automaticCheckReplacesStaleActionsAndReportsFailure() async throws {
    let state = makeTestAppState()
    var installed = false
    let updater = updateController(fetch: { newerRelease }, apply: { _, _ in installed = true })
    await updater.checkForUpdates(appState: state)
    let old = try #require(state.statusNotice)
    await updater.checkForUpdates(appState: state, origin: .automatic)
    #expect(state.statusNotice?.id != old.id)
    #expect(state.standingNotices.count == 1)
    old.action?.perform()
    await Task.yield()
    #expect(!installed)
    let failing = updateController(fetch: { throw FetchFailure() })
    await failing.checkForUpdates(appState: state, origin: .automatic)
    #expect(state.transientNotice?.text == state.noticeText.updateCheckFailed)
    #expect(state.transientNotice?.kind == .error)
}

@Test @MainActor func menuCheckUsesSettingsWhenHeaderIsOccupied() {
    let state = makeTestAppState()
    state.libraryLoadingStatus = nil
    #expect(state.canPresentHeaderAction)
    state.selectedAssetIDs = ["a", "b"]
    #expect(!state.canPresentHeaderAction)
    state.selectedAssetIDs = []
    state.editingHeaderPath = true
    #expect(!state.canPresentHeaderAction)
    state.editingHeaderPath = false
    state.showPreview(for: previewRouteAsset(id: "a", name: "a.jpg", addedAt: 0))
    #expect(!state.canPresentHeaderAction)
}

@Test @MainActor func failedCullNeverPublishesASuccessBadge() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("Cull-\(UUID()).jpg")
    try Data([1]).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let state = makeTestAppState(finderTagWriter: { _, _ in false })
    let asset = previewRouteAsset(id: "last", name: "last.jpg", addedAt: 0, sourceURL: url)
    state.showPreview(for: asset)
    state.markPreviewAsset(.keep)
    #expect(state.cullFeedback == nil)
    await state.tagMutationTask?.value
    let failure = try #require(state.transientNotice)
    #expect(failure.text == state.noticeText.tagFailed)
    state.dismissNotice(failure.id)
    #expect(state.cullFeedback == nil)
    #expect(state.pendingCullFeedbackID == nil)
}

@Test @MainActor func restoreIgnoresTrashAndRetriesOnlyFailedRenames() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Restore-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let first = folder.appendingPathComponent(StaleTemporaryItems.renameTemporaryName(index: 0, original: "a.jpg"))
    let second = folder.appendingPathComponent(StaleTemporaryItems.renameTemporaryName(index: 1, original: "b.jpg"))
    try Data([1]).write(to: first)
    let state = makeTestAppState()
    state.currentFolderURL = folder
    state.offerUnfinishedRenames([first, second], in: folder)
    let original = try #require(state.statusNotice)
    state.selectedFilter = .trash
    #expect(state.statusNotice == nil)
    original.action?.perform()
    #expect(state.standingNotices.count == 1)
    state.selectedFilter = .all
    original.action?.perform()
    original.action?.perform()
    await waitWhile { state.transientNotice == nil }
    let failure = try #require(state.transientNotice)
    #expect(failure.text == state.noticeText.restoreRenamesFailed)
    state.dismissNotice(failure.id)
    let retry = try #require(state.statusNotice)
    #expect(retry.id != original.id)
    #expect(retry.text == StaleTemporaryItems.Text(state.appLanguage).title(count: 1))
    try Data([2]).write(to: second)
    retry.action?.perform()
    await waitWhile { !state.offeredRenamePaths.isEmpty }
    #expect(try Data(contentsOf: folder.appendingPathComponent("a.jpg")) == Data([1]))
    #expect(try Data(contentsOf: folder.appendingPathComponent("b.jpg")) == Data([2]))
    #expect(state.statusNotice == nil)
}

@Test @MainActor func unavailableFilesFailedOpenAndPinAreReported() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Open-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("a.jpg")
    let state = AppState(indexDatabaseURL: folder.appendingPathComponent("index.sqlite"),
                         libraryDefaults: LightboxTestUserDefaults()!, directoryProbe: { _ in false },
                         defaultApplicationOpener: { _ in false })
    let asset = previewRouteAsset(id: "missing", name: "a.jpg", addedAt: 0, sourceURL: url)
    for exists in [false, true] {
        if exists { try Data([1]).write(to: url) }
        state.openInDefaultApplication(asset)
        await state.fileActionTask?.value
        let failure = try #require(state.statusNotice)
        #expect(failure.text == state.noticeText.openFailed("a.jpg"))
        state.dismissNotice(failure.id)
    }
    state.togglePinFolderURL(folder)
    await state.pendingPinTasks[folder.path]?.task.value
    #expect(state.statusNotice?.text == state.noticeText.folderUnavailable)
}

@Test @MainActor func trashReportsASidecarLeftBehind() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Trash-\(UUID())", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let raw = folder.appendingPathComponent("photo.CR3")
    let sidecar = folder.appendingPathComponent("photo.xmp")
    for url in [raw, sidecar] { try Data([1]).write(to: url) }
    let state = makeTestAppState(systemTrashMover: { $0 == raw })
    state.moveAssetsToSystemTrash([previewRouteAsset(id: "raw", name: "photo.CR3", addedAt: 0, sourceURL: raw)])
    await state.fileOperationTask?.value
    #expect(state.statusNotice?.detail == "photo.xmp")
    #expect(state.assetNudges["raw"] == nil)
}

@Test func reversalNamesOnlyTheUnambiguousFile() {
    let x = URL(fileURLWithPath: "/files/x.jpg")
    let y = URL(fileURLWithPath: "/files/y.jpg")
    let items = [FileRenameItem(url: x, newName: "a.jpg"), FileRenameItem(url: y, newName: "b.jpg")]
    #expect(FileRenamer.failedSource(for: .exists("b.jpg"), in: items) == y)
    #expect(FileRenamer.failedSource(for: .failed("b.jpg"), in: items) == y)
    #expect(FileRenamer.failedSource(for: .duplicate("b.jpg"), in: items + [items[1]]) == nil)
}

@Test func leavingARowInvalidatesItsDelayedFailure() {
    var mark = UnavailableFolderMark()
    mark.begin("a")
    mark.clear("b")
    #expect(mark.pendingPath == "a")
    mark.clear("a")
    #expect(mark.pendingPath == nil)
    mark.begin("b")
    mark.clear()
    #expect(mark.pendingPath == nil)
}

@Test @MainActor func longHeaderNoticeFitsBetweenNavigationAndSearch() throws {
    let state = makeTestAppState()
    state.libraryLoadingStatus = nil
    state.sidebarCollapsed = false
    state.sidebarWidth = 360
    let header = NativeNavigationBar(appState: state)
    header.frame = NSRect(x: 0, y: 0, width: 828, height: 52)
    state.searchFocusGeneration += 1
    let text = String(repeating: "寬", count: 40) + "1.jpg"
    state.showNotice(offer(text))
    header.refresh()
    header.layoutSubtreeIfNeeded()
    func descendants(_ view: NSView) -> [NSView] { view.subviews + view.subviews.flatMap(descendants) }
    let label = try #require(descendants(header).compactMap { $0 as? NativeProgressLabel }.first)
    let action = try #require(descendants(header).compactMap { $0 as? HeaderIconButton }.first { $0.title == "Act" })
    let search = try #require(descendants(header).compactMap { $0 as? NSSearchField }.first)
    #expect(label.convert(label.bounds, to: header).minX >= 360 + 18 + 108)
    #expect(action.convert(action.bounds, to: header).maxX < search.frame.minX)
    #expect(label.stringValue == text + " ·")
    #expect(label.frame.width < label.intrinsicContentSize.width)
    let layer = try #require(label.layer?.sublayers?.first?.sublayers?.first as? CATextLayer)
    let visible = try #require((layer.string as? NSAttributedString)?.string)
    #expect(visible.contains("…"))
    #expect(visible.hasSuffix(".jpg ·"))
    #expect(layer.frame.width <= label.bounds.width)
    header.frame.size.width = 1500
    header.layoutSubtreeIfNeeded()
    #expect(label.frame.width >= label.intrinsicContentSize.width)
}

@Test @MainActor func narrowHeaderPaintsVisibleErrorText() throws {
    let label = NativeProgressLabel()
    label.font = .systemFont(ofSize: 14, weight: .semibold)
    label.textColor = .systemRed
    label.frame = NSRect(x: 0, y: 0, width: 270, height: 19)
    label.availableWidth = label.frame.width
    label.setText("無法復原：" + String(repeating: "圖", count: 30) + "02.png", animated: false)
    label.layoutSubtreeIfNeeded()
    let layer = try #require(label.layer)
    let context = try #require(CGContext(data: nil, width: 270, height: 19, bitsPerComponent: 8,
        bytesPerRow: 270 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    layer.render(in: context)
    let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
    let redPixels = (0..<(270 * 19)).count { index in
        let offset = index * 4
        return pixels[offset] > 80 && pixels[offset] > pixels[offset + 1]
    }
    #expect(redPixels > 100)
}

@Test @MainActor func updateMenuInstallsOnlyTheVersionShownAtClick() async throws {
    let state = makeTestAppState()
    var installed: [String] = []
    let controller = updateController(fetch: { newerRelease }, apply: { _, version in installed.append(version) })
    #expect(controller.menuOffer == nil)
    await controller.performMenuAction(offer: nil, appState: state, origin: .menu)
    let offer = try #require(controller.menuOffer)
    #expect(offer.version == "9.0.0" && installed.isEmpty)
    await controller.performMenuAction(offer: offer, appState: state, origin: .settings)
    #expect(installed.isEmpty)
    await controller.performMenuAction(offer: offer, appState: state, origin: .menu)
    #expect(installed == ["9.0.0"])
}
