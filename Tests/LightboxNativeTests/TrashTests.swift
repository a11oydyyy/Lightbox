import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@MainActor
private func trashPreviewAsset(_ index: Int) -> LightboxAsset {
    var asset = previewRouteAsset(id: "trash-preview-\(index)", name: "\(index).png",
        addedAt: Double(index), sourceURL: URL(fileURLWithPath: "/tmp/lightbox-trash-preview/\(index).png"))
    asset.metadataLoaded = true
    return asset
}

@MainActor
@Test(arguments: [(3, 0, 1), (3, 1, 2), (3, 2, 1), (1, 0, -1)])
func previewTrashContinuesWithoutReopening(count: Int, index: Int, next: Int) async throws {
    let state = makeTestAppState(systemTrashMover: { _ in true })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    state.sortField = .fileName
    state.sortDirection = .ascending
    let assets = (0..<count).map(trashPreviewAsset)
    state.assets = assets
    state.showPreview(for: assets[index])
    let session = state.previewSessionID
    defer { state.closePreview() }

    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { !state.assets.contains { $0.id == assets[index].id } })
    if next < 0 {
        #expect(state.previewAssetID == nil)
        #expect(!state.isPreviewPresented)
    } else {
        #expect(state.previewAssetID == assets[next].id)
        #expect(state.selectedAssetID == assets[next].id)
        #expect(state.isPreviewPresented)
        #expect(state.previewSessionID == session)
        #expect(state.previewStepDirection == (next > index ? .next : .previous))
    }
}

@MainActor
@Test func previewTrashUsesVisibleSortAndFilter() async throws {
    let state = makeTestAppState(systemTrashMover: { _ in true })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    var first = trashPreviewAsset(0)
    let hidden = trashPreviewAsset(1)
    var middle = trashPreviewAsset(2)
    var last = trashPreviewAsset(3)
    first.tags = ["Red"]
    middle.tags = ["Red"]
    last.tags = ["Red"]
    state.selectedFilter = .tag("Red")
    state.sortField = .fileName
    state.sortDirection = .descending
    state.assets = [first, hidden, middle, last]
    #expect(state.activeAssets.map(\.id) == [last.id, middle.id, first.id])
    state.showPreview(for: middle)
    defer { state.closePreview() }
    state.markDeleted(middle)
    #expect(await waitForLightboxState { !state.assets.contains { $0.id == middle.id } })
    #expect(state.previewAssetID == first.id)
    #expect(state.previewStepDirection == .next)
    #expect(state.assets.contains { $0.id == hidden.id })
}

@MainActor
@Test func previewTrashFailureKeepsCurrentImage() async throws {
    let calls = LockedCounter()
    let state = makeTestAppState(systemTrashMover: { _ in calls.increment(); return false })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    let current = trashPreviewAsset(0)
    state.assets = [current, trashPreviewAsset(1)]
    state.showPreview(for: current)
    defer { state.closePreview() }
    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { calls.value == 1 })
    try await Task.sleep(for: .milliseconds(50))
    #expect(state.previewAssetID == current.id)
    #expect(state.assets.count == 2)
    #expect(state.isPreviewPresented)
}

@MainActor
@Test func previewTrashDoesNotReplaceImageUserAlreadyOpened() async throws {
    let gate = DispatchSemaphore(value: 0)
    let started = LockedCounter()
    defer { gate.signal() }
    let state = makeTestAppState(systemTrashMover: { _ in started.increment(); gate.wait(); return true })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    let assets = (0..<3).map(trashPreviewAsset)
    state.assets = assets
    state.showPreview(for: assets[0])
    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { started.value == 1 })
    state.showPreview(for: assets[2])
    let session = state.previewSessionID
    defer { state.closePreview() }
    gate.signal()
    #expect(await waitForLightboxState { !state.assets.contains { $0.id == assets[0].id } })
    #expect(state.previewAssetID == assets[2].id)
    #expect(state.previewSessionID == session)
}

@MainActor
@Test func previewTrashResolvesNextImageWithoutClosingOverlay() async throws {
    let state = makeTestAppState(previewDimensionProbe: { _ in
        Thread.sleep(forTimeInterval: 0.15)
        return CGSize(width: 400, height: 300)
    }, systemTrashMover: { _ in true })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    let current = trashPreviewAsset(0)
    var next = trashPreviewAsset(1)
    next.width = 1
    next.height = 1
    next.metadataLoaded = false
    state.sortField = .fileName
    state.sortDirection = .ascending
    state.assets = [current, next]
    state.showPreview(for: current)
    var closedDuringSwitch = false
    let subscription = state.preview.$assetID.dropFirst().sink { if $0 == nil { closedDuringSwitch = true } }
    defer { subscription.cancel(); state.closePreview() }
    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { state.previewAssetID == next.id && state.previewAsset?.metadataLoaded == true })
    #expect(state.previewAsset?.width == 400)
    #expect(state.previewAsset?.height == 300)
    #expect(!closedDuringSwitch)
}

@MainActor
@Test func previewTrashSurvivesDirectoryRefreshBeforeMoveCompletion() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTrashRefresh-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in ["0.jpg", "1.jpg"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
    let gate = DispatchSemaphore(value: 0)
    let removed = LockedCounter()
    defer { gate.signal(); try? FileManager.default.removeItem(at: root) }
    let state = makeTestAppState(previewDimensionProbe: { _ in CGSize(width: 400, height: 300) },
        systemTrashMover: { url in
            do { try FileManager.default.removeItem(at: url) } catch { return false }
            removed.increment()
            gate.wait()
            return true
        })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    state.sortField = .fileName
    state.sortDirection = .ascending
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.activeAssets.count == 2 })
    let current = try #require(state.activeAssets.first)
    let next = try #require(state.activeAssets.last)
    state.showPreview(for: current)
    #expect(await waitForLightboxState { state.previewAssetID == current.id })
    let session = state.previewSessionID
    defer { state.closePreview() }
    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { removed.value == 1 })
    state.refreshLibrary(preservingVisibleSnapshot: true)
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil && state.activeAssets.count == 1 })
    #expect(state.previewAssetID == current.id)
    gate.signal()
    #expect(await waitForLightboxState { state.previewAssetID == next.id })
    #expect(state.previewSessionID == session)
    #expect(state.isPreviewPresented)
}

@MainActor
@Test func previewTrashKeepsPendingPreviousNavigationDirection() async throws {
    let gate = DispatchSemaphore(value: 0)
    let started = LockedCounter()
    defer { gate.signal() }
    let state = makeTestAppState(previewDimensionProbe: { _ in
        Thread.sleep(forTimeInterval: 0.15)
        return CGSize(width: 400, height: 300)
    }, systemTrashMover: { _ in started.increment(); gate.wait(); return true })
    #expect(await waitForLightboxState { state.libraryLoadingStatus == nil })
    var previous = trashPreviewAsset(0)
    previous.metadataLoaded = false
    previous.width = 1
    previous.height = 1
    let current = trashPreviewAsset(1)
    state.sortField = .fileName
    state.sortDirection = .ascending
    state.assets = [previous, current, trashPreviewAsset(2)]
    state.showPreview(for: current)
    defer { state.closePreview() }
    state.deleteSelectedAssets()
    #expect(await waitForLightboxState { started.value == 1 })
    state.stepPreview(.previous)
    gate.signal()
    #expect(await waitForLightboxState { state.previewAssetID == previous.id })
    #expect(state.previewStepDirection == .previous)
}

@MainActor
@Test func movingSelectionToTrashDoesNotBlockAndKeepsFailures() async throws {
    let successURL = URL(fileURLWithPath: "/tmp/lightbox-trash-success.jpg")
    let failureURL = URL(fileURLWithPath: "/tmp/lightbox-trash-failure.jpg")
    let appState = makeTestAppState(systemTrashMover: { url in
        if url.standardizedFileURL == successURL.standardizedFileURL {
            Thread.sleep(forTimeInterval: 0.3)
            return true
        }
        return false
    })
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    let success = LightboxAsset(
        originalName: successURL.lastPathComponent,
        width: 100,
        height: 100,
        tags: [],
        sourceURL: successURL,
        addedAt: Date(timeIntervalSince1970: 2),
        palette: MockPalette.imported[0]
    )
    let failure = LightboxAsset(
        originalName: failureURL.lastPathComponent,
        width: 100,
        height: 100,
        tags: [],
        sourceURL: failureURL,
        addedAt: Date(timeIntervalSince1970: 1),
        palette: MockPalette.imported[1]
    )
    appState.assets = [success, failure]
    appState.selectedAssetIDs = [success.id, failure.id]
    appState.selectedAssetID = success.id

    let clock = ContinuousClock()
    let startedAt = clock.now
    appState.deleteSelectedAssets()
    let callDuration = startedAt.duration(to: clock.now)

    #expect(callDuration < .milliseconds(100))
    #expect(await waitForLightboxState {
        appState.assets.map(\.id) == [failure.id]
    })
    #expect(appState.selectedAssetIDs == [failure.id])
    #expect(appState.selectedAssetID == failure.id)
}

@MainActor
@Test func movingAssetsToTrashQueuesSecondOperation() async throws {
    let firstURL = URL(fileURLWithPath: "/tmp/lightbox-trash-queue-first.jpg")
    let secondURL = URL(fileURLWithPath: "/tmp/lightbox-trash-queue-second.jpg")
    let firstStarted = DispatchSemaphore(value: 0)
    let firstGate = DispatchSemaphore(value: 0)
    let secondStarted = LockedCounter()
    defer { firstGate.signal() }
    let appState = makeTestAppState(systemTrashMover: { url in
        if url.standardizedFileURL == firstURL.standardizedFileURL {
            firstStarted.signal()
            firstGate.wait()
            return true
        }
        if url.standardizedFileURL == secondURL.standardizedFileURL {
            secondStarted.increment()
            return true
        }
        return false
    })
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    let first = LightboxAsset(
        originalName: firstURL.lastPathComponent,
        width: 100,
        height: 100,
        tags: [],
        sourceURL: firstURL,
        addedAt: Date(timeIntervalSince1970: 2),
        palette: MockPalette.imported[0]
    )
    let second = LightboxAsset(
        originalName: secondURL.lastPathComponent,
        width: 100,
        height: 100,
        tags: [],
        sourceURL: secondURL,
        addedAt: Date(timeIntervalSince1970: 1),
        palette: MockPalette.imported[1]
    )
    appState.assets = [first, second]

    appState.markDeleted(first)
    #expect(await waitForLightboxState {
        firstStarted.wait(timeout: .now()) == .success
    })
    appState.markDeleted(second)

    #expect(secondStarted.value == 0)
    firstGate.signal()
    #expect(await waitForLightboxState { appState.assets.isEmpty })
    #expect(secondStarted.value == 1)
}
