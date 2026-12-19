import SwiftUI
import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func previewTargetFrameIsCenteredInViewport() async throws {
    let viewport = CGSize(width: 1600, height: 1000)
    let assetSize = CGSize(width: 750, height: 909)

    let previewSize = PreviewGeometry.previewSize(assetSize: assetSize, viewport: viewport)
    let frame = PreviewGeometry.visibleFrame(
        isPresented: true,
        sourceFrame: CGRect(x: 20, y: 40, width: 200, height: 240),
        previewSize: previewSize,
        viewport: viewport
    )

    let bandMidY = PreviewGeometry.topMargin
        + (viewport.height - PreviewGeometry.topMargin - PreviewGeometry.bottomMargin) / 2
    #expect(abs(frame.midX - viewport.width / 2) < 0.001)
    #expect(abs(frame.midY - bandMidY) < 0.001)
    #expect(frame.minY >= PreviewGeometry.topMargin)
    #expect(frame.maxY <= viewport.height - PreviewGeometry.bottomMargin + 0.001)
}

@Test func previewLoupeReturnsFromPannedPixelsDirectlyToThumbnail() {
    let panned = CGRect(x: -1350, y: -720, width: 3000, height: 2000)
    let thumbnail = CGRect(x: 18, y: 70, width: 228, height: 152)
    #expect(PreviewGeometry.loupeReturnFrame(from: panned, to: thumbnail, progress: 0) == panned)
    #expect(PreviewGeometry.loupeReturnFrame(from: panned, to: thumbnail, progress: 0.5)
        == CGRect(x: -666, y: -325, width: 1614, height: 1076))
    #expect(PreviewGeometry.loupeReturnFrame(from: panned, to: thumbnail, progress: 1) == thumbnail)
}

@Test func previewClosedFrameUsesRecordedCardFrame() async throws {
    let source = CGRect(x: 32, y: 88, width: 206, height: 310)
    let frame = PreviewGeometry.visibleFrame(
        isPresented: false,
        sourceFrame: source,
        previewSize: CGSize(width: 640, height: 820),
        viewport: CGSize(width: 1600, height: 1000)
    )

    #expect(frame == source)
}

@Test func missingSourceFrameFallsBackToCenter() async throws {
    let viewport = CGSize(width: 1600, height: 1000)
    let fallback = CGSize(width: 500, height: 700)
    let frame = PreviewGeometry.sourceFrame(
        recordedFrame: nil,
        fallbackSize: fallback,
        viewport: viewport
    )

    let bandMidY = PreviewGeometry.topMargin
        + (viewport.height - PreviewGeometry.topMargin - PreviewGeometry.bottomMargin) / 2
    #expect(abs(frame.midX - viewport.width / 2) < 0.001)
    #expect(abs(frame.midY - bandMidY) < 0.001)
}

@Test func portraitPreviewFillsTheAsymmetricBand() async throws {
    let viewport = CGSize(width: 1600, height: 1000)
    let size = PreviewGeometry.previewSize(assetSize: CGSize(width: 3000, height: 6000), viewport: viewport)
    #expect(abs(size.height - (viewport.height - 64 - 120)) < 0.001)
}

@Test func previewScaleUsesStablePreviewLayerSize() async throws {
    let previewSize = CGSize(width: 800, height: 600)
    let sourceFrame = CGRect(x: 100, y: 120, width: 200, height: 150)
    let scale = PreviewGeometry.scale(sourceFrame: sourceFrame, previewSize: previewSize)

    #expect(abs(scale.width - 0.25) < 0.001)
    #expect(abs(scale.height - 0.25) < 0.001)
}

@Test func previewCornerRadiusCompensatesForClosingScale() async throws {
    let radius = PreviewGeometry.compensatedCornerRadius(
        displayRadius: 10,
        scale: CGSize(width: 0.25, height: 0.25),
        maxRadius: 200
    )

    #expect(abs(radius - 40) < 0.001)
}

@Test func previewCornerRadiusCompensationIsClamped() async throws {
    let radius = PreviewGeometry.compensatedCornerRadius(
        displayRadius: 10,
        scale: CGSize(width: 0.01, height: 0.01),
        maxRadius: 120
    )

    #expect(abs(radius - 120) < 0.001)
}

@Test func previewSourceRevealHappensJustBeforeCloseFinishes() async throws {
    #expect(MotionTokens.previewSourceRevealDelay < MotionTokens.previewGeometryDuration)
}

@Test @MainActor func previewChromeReturnsWithFolderRevealAndHidesAgainOnReopen() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxChromeReturn-\(UUID().uuidString)", isDirectory: true)
    let folder = root.appendingPathComponent("Photos", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let defaults = try #require(LightboxTestUserDefaults())
    let source = LibrarySource(id: "chrome-return", name: "Photos", rootURL: folder, kind: .external)
    let tab = LightboxTab(source: source, folderURL: folder)
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = makeTestAppState(indexDatabaseURL: root.appendingPathComponent("index.sqlite"), libraryDefaults: defaults)
    try #require(await waitForLightboxState { state.libraryLoadingStatus == nil })
    defer { state.closePreview() }
    let header = NativeNavigationBar(appState: state)
    header.frame = NSRect(x: 0, y: 0, width: 600, height: 40)
    header.refresh()
    let point = NSPoint(x: 300, y: 15)
    try #require(header.hitTest(point) != nil)
    let asset = previewRouteAsset(id: "chrome-return", name: "return.jpg", addedAt: 0)
    state.assets = [asset]
    state.showPreview(for: asset)
    state.hidePreviewSourceForCurrentPreview(asset.id)
    #expect(!state.isOverlayChromeVisible)
    // The test waits between the reveal and the close, so that window must
    // outlast a main-actor stall from the other tests running in parallel.
    let closeDelay = Duration.seconds(3)
    try #require(state.beginPreviewClose(after: closeDelay, revealSourceAfter: .milliseconds(50)))
    // 標題列可跟隨背景恢復，底部工具列必須等縮回中的照片移除。
    #expect(!state.isBottomBarVisible)
    #expect(state.isOverlayChromeVisible)
    #expect(state.previewSourceHiddenAssetID == asset.id)
    try #require(state.isPreviewClosing)
    #expect(state.previewAssetID == asset.id)
    #expect(state.hasActiveOverlay)
    header.refresh()
    #expect(header.layer?.opacity == 1)
    #expect(header.hitTest(point) == nil)
    try #require(await waitForLightboxState { state.previewSourceHiddenAssetID == nil && state.isPreviewClosing })
    #expect(!state.isBottomBarVisible)
    try #require(state.reopenPreviewDuringClose(for: asset.id))
    #expect(!state.isBottomBarVisible)
    #expect(!state.isOverlayChromeVisible)
    header.refresh()
    #expect(header.layer?.opacity == 0)
    try await Task.sleep(for: closeDelay + .milliseconds(100))
    #expect(state.previewAssetID == asset.id)
    #expect(!state.isOverlayChromeVisible)
    state.closePreview()
    #expect(state.isBottomBarVisible)
    #expect(state.isOverlayChromeVisible)
    header.refresh()
    #expect(header.hitTest(point) != nil)
}

@Test func previewHighResolutionUpgradeWaitsForGeometryToSettle() async throws {
    #expect(MotionTokens.previewHighResolutionDelay > MotionTokens.previewGeometryDuration)
}

@MainActor
@Test func previewRootClickClosesOpeningPreviewBeforeOverlayIsReady() async throws {
    let appState = makeTestAppState()
    let asset = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)

    appState.assets = [asset]
    appState.showPreview(for: asset, sourceFrame: CGRect(x: 20, y: 30, width: 120, height: 160))

    #expect(appState.needsPreviewRootClickCatcher)

    appState.handlePreviewRootClick(at: CGPoint(x: 60, y: 90))

    #expect(appState.isPreviewClosing)
    #expect(appState.previewAssetID == asset.id)

    appState.closePreview()
}

@MainActor
@Test func previewRootClickReopensCurrentPreviewDuringEarlyClose() async throws {
    let appState = makeTestAppState()
    let asset = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)

    appState.assets = [asset]
    appState.showPreview(for: asset, sourceFrame: CGRect(x: 20, y: 30, width: 120, height: 160))
    appState.handlePreviewRootClick(at: CGPoint(x: 60, y: 90))
    appState.handlePreviewRootClick(at: CGPoint(x: 60, y: 90))

    #expect(appState.isPreviewPresented)
    #expect(!appState.isPreviewClosing)
    #expect(appState.previewAssetID == asset.id)

    appState.closePreview()
}

@MainActor
@Test func previewRootClickSwitchesTargetDuringEarlyClose() async throws {
    let appState = makeTestAppState()
    let first = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)
    let second = previewRouteAsset(id: "asset-b", name: "b.jpg", addedAt: 1)
    let firstFrame = CGRect(x: 20, y: 30, width: 120, height: 160)
    let secondFrame = CGRect(x: 180, y: 30, width: 120, height: 160)

    appState.assets = [first, second]
    appState.updatePreviewSpaceAssetFrames([
        first.id: firstFrame,
        second.id: secondFrame
    ])
    appState.showPreview(for: first, sourceFrame: firstFrame)
    appState.handlePreviewRootClick(at: CGPoint(x: 60, y: 90))
    appState.handlePreviewRootClick(at: CGPoint(x: 220, y: 90))

    #expect(appState.isPreviewPresented)
    #expect(!appState.isPreviewClosing)
    #expect(appState.previewAssetID == second.id)
    #expect(appState.previewSourceFrame == secondFrame)

    appState.closePreview()
}

@MainActor
@Test func previewSpaceFrameReturnsLatestFrame() async throws {
    let appState = makeTestAppState()
    let asset = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)
    let firstFrame = CGRect(x: 20, y: 30, width: 120, height: 160)
    let secondFrame = CGRect(x: 260, y: 30, width: 120, height: 160)

    appState.assets = [asset]
    appState.updatePreviewSpaceAssetFrames([asset.id: firstFrame])
    #expect(appState.previewSpaceFrame(for: asset.id) == firstFrame)

    appState.updatePreviewSpaceAssetFrames([asset.id: secondFrame])
    #expect(appState.previewSpaceFrame(for: asset.id) == secondFrame)
}

@MainActor
@Test func previewCanOpenAssetOutsideCurrentFolderSnapshot() async throws {
    let appState = makeTestAppState()
    let searchResultAsset = previewRouteAsset(id: "search-result-a", name: "result.jpg", addedAt: 0)

    appState.assets = []
    appState.showPreview(for: searchResultAsset, sourceFrame: CGRect(x: 40, y: 80, width: 120, height: 160))

    #expect(appState.previewAssetID == searchResultAsset.id)
    #expect(appState.previewAsset?.id == searchResultAsset.id)

    appState.closePreview()
}

@MainActor
@Test func previewCanResolveAndOpenAssetOutsideCurrentFolderSnapshot() async throws {
    let appState = makeTestAppState(previewDimensionProbe: { _ in
        CGSize(width: 640, height: 480)
    })
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    let imageURL = URL(fileURLWithPath: "/tmp/lightbox-preview-search-result.jpg")
    let searchResultAsset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 1,
        height: 1,
        tags: [],
        sourceURL: imageURL,
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: false
    )

    appState.assets = []
    appState.showPreview(for: searchResultAsset)

    #expect(await waitForLightboxState {
        appState.previewAssetID == searchResultAsset.id
            && appState.previewAsset?.metadataLoaded == true
    })
    #expect(appState.previewAsset?.width == 640)
    #expect(appState.previewAsset?.height == 480)
    appState.closePreview()
}

@MainActor
@Test func previewDimensionResolveDoesNotBlockMainActorAndPresentsCorrectSize() async throws {
    let probeGate = DispatchSemaphore(value: 0)
    let appState = makeTestAppState(previewDimensionProbe: { _ in
        probeGate.wait()
        return CGSize(width: 640, height: 480)
    })
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    let imageURL = URL(fileURLWithPath: "/tmp/lightbox-preview-background-probe.jpg")
    let asset = LightboxAsset(
        originalName: imageURL.lastPathComponent,
        width: 1,
        height: 1,
        tags: [],
        sourceURL: imageURL,
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: false
    )
    appState.assets = [asset]

    Task.detached {
        try? await Task.sleep(for: .milliseconds(300))
        probeGate.signal()
    }

    let clock = ContinuousClock()
    let startedAt = clock.now
    appState.showPreview(for: asset, sourceFrame: CGRect(x: 20, y: 30, width: 120, height: 160))
    let callDuration = startedAt.duration(to: clock.now)

    #expect(callDuration < .milliseconds(100))
    #expect(await waitForLightboxState {
        appState.previewAsset?.metadataLoaded == true
    })
    #expect(appState.previewAsset?.width == 640)
    #expect(appState.previewAsset?.height == 480)
    appState.closePreview()
}

@MainActor
@Test func consecutivePreviewStepsAdvancePastPendingSlowProbe() async throws {
    let appState = makeTestAppState(previewDimensionProbe: { url in
        Thread.sleep(forTimeInterval: 0.2)
        return url.lastPathComponent == "b.jpg"
            ? CGSize(width: 200, height: 100)
            : CGSize(width: 300, height: 100)
    })
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })
    let root = URL(fileURLWithPath: "/tmp/lightbox-preview-step-sequence", isDirectory: true)
    let first = LightboxAsset(
        originalName: "a.jpg",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: root.appendingPathComponent("a.jpg"),
        addedAt: Date(timeIntervalSince1970: 3),
        palette: MockPalette.imported[0],
        metadataLoaded: true
    )
    let second = LightboxAsset(
        originalName: "b.jpg",
        width: 1,
        height: 1,
        tags: [],
        sourceURL: root.appendingPathComponent("b.jpg"),
        addedAt: Date(timeIntervalSince1970: 2),
        palette: MockPalette.imported[1],
        metadataLoaded: false
    )
    let third = LightboxAsset(
        originalName: "c.jpg",
        width: 1,
        height: 1,
        tags: [],
        sourceURL: root.appendingPathComponent("c.jpg"),
        addedAt: Date(timeIntervalSince1970: 1),
        palette: MockPalette.imported[2],
        metadataLoaded: false
    )
    appState.assets = [first, second, third]
    appState.showPreview(for: first)

    appState.stepPreview(.next)
    appState.stepPreview(.next)

    #expect(await waitForLightboxState {
        appState.previewAssetID == third.id && appState.previewAsset?.metadataLoaded == true
    })
    #expect(appState.previewAsset?.width == 300)
    appState.closePreview()
}

@MainActor
@Test func previewDimensionResolveDoesNotOpenOldAssetAfterFolderNavigation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxPreviewFolderNavigationTests-\(UUID().uuidString)", isDirectory: true)
    let nextFolder = root.appendingPathComponent("Next", isDirectory: true)
    try FileManager.default.createDirectory(at: nextFolder, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let probeStarted = DispatchSemaphore(value: 0)
    let probeGate = DispatchSemaphore(value: 0)
    defer { probeGate.signal() }
    let appState = makeTestAppState(previewDimensionProbe: { _ in
        probeStarted.signal()
        probeGate.wait()
        return CGSize(width: 640, height: 480)
    })
    let source = LibrarySource.favorites(rootURL: root)
    appState.sources = [source]
    appState.chooseSource(source.id)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })

    let oldAsset = LightboxAsset(
        originalName: "old.jpg",
        width: 1,
        height: 1,
        tags: [],
        sourceURL: root.appendingPathComponent("old.jpg"),
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: false
    )
    appState.assets = [oldAsset]
    appState.showPreview(for: oldAsset)
    #expect(await waitForLightboxState {
        probeStarted.wait(timeout: .now()) == .success
    })

    appState.openFolder(LibraryFolderEntry(
        sourceID: source.id,
        url: nextFolder,
        rootURL: root
    ))
    #expect(await waitForLightboxState {
        appState.currentFolderURL == nextFolder.standardizedFileURL
            && appState.libraryLoadingStatus == nil
    })
    probeGate.signal()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(appState.previewAssetID == nil)
}

@MainActor
@Test func previewDimensionResolveDoesNotOpenOldAssetAfterSourceNavigation() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxPreviewSourceNavigationTests-\(UUID().uuidString)", isDirectory: true)
    let firstRoot = root.appendingPathComponent("First", isDirectory: true)
    let secondRoot = root.appendingPathComponent("Second", isDirectory: true)
    try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: root)
    }

    let probeStarted = DispatchSemaphore(value: 0)
    let probeGate = DispatchSemaphore(value: 0)
    defer { probeGate.signal() }
    let appState = makeTestAppState(previewDimensionProbe: { _ in
        probeStarted.signal()
        probeGate.wait()
        return CGSize(width: 640, height: 480)
    })
    let firstSource = LibrarySourceStore.makeExternalSource(rootURL: firstRoot)
    let secondSource = LibrarySourceStore.makeExternalSource(rootURL: secondRoot)
    appState.sources = [firstSource, secondSource]
    appState.chooseSource(firstSource.id)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })

    let oldAsset = LightboxAsset(
        originalName: "old.jpg",
        width: 1,
        height: 1,
        tags: [],
        sourceURL: firstRoot.appendingPathComponent("old.jpg"),
        addedAt: .now,
        palette: MockPalette.imported[0],
        metadataLoaded: false
    )
    appState.assets = [oldAsset]
    appState.showPreview(for: oldAsset)
    #expect(await waitForLightboxState {
        probeStarted.wait(timeout: .now()) == .success
    })

    appState.chooseSource(secondSource.id)
    #expect(await waitForLightboxState {
        appState.selectedSourceID == secondSource.id
            && appState.currentFolderURL == secondRoot.standardizedFileURL
            && appState.libraryLoadingStatus == nil
    })
    probeGate.signal()
    try? await Task.sleep(for: .milliseconds(100))
    #expect(appState.previewAssetID == nil)
}

@Test func assetIDIsStableForFileURL() async throws {
    let url = URL(fileURLWithPath: "/tmp/lightbox/example.jpg")
    let first = LightboxAsset(
        originalName: "example.jpg",
        width: 100,
        height: 100,
        tags: [],
        sourceURL: url,
        addedAt: .distantPast,
        palette: MockPalette.imported[0]
    )
    let second = LightboxAsset(
        originalName: "renamed-label.jpg",
        width: 200,
        height: 120,
        tags: ["Red"],
        sourceURL: url,
        addedAt: .now,
        palette: MockPalette.imported[1]
    )

    #expect(first.id == second.id)
}

// Opening and closing never scroll the gallery. Each step asks it to reveal
// the new image underneath (it only scrolls when that card is out of view), so
// closing returns to the card of the image that was showing.
@Test @MainActor func previewReturnsFocusToLastImageWithoutScrollingDuringOpenOrClose() async throws {
    let state = makeTestAppState()
    let a = previewRouteAsset(id: "return-a", name: "a.jpg", addedAt: 0)
    let b = previewRouteAsset(id: "return-b", name: "b.jpg", addedAt: 1)
    state.sortField = .fileName
    state.sortDirection = .ascending
    state.assets = [a, b]
    let initialGeneration = state.galleryKeyboardScrollGeneration
    let clippedFrame = CGRect(x: 120, y: 12, width: 180, height: 240)
    state.showPreview(for: a, sourceFrame: clippedFrame)
    #expect(state.galleryKeyboardScrollGeneration == initialGeneration)
    #expect(state.previewSourceFrame == clippedFrame)
    state.stepPreview(.next)
    #expect(await waitForLightboxState { state.previewAssetID == b.id })
    #expect(state.galleryKeyboardScrollGeneration == initialGeneration + 1)
    #expect(state.galleryKeyboardFocusID == b.id)
    state.closePreview()
    #expect(state.galleryKeyboardFocusID == b.id)
    #expect(state.galleryKeyboardScrollGeneration == initialGeneration + 1)
    state.closePreview()
    #expect(state.galleryKeyboardScrollGeneration == initialGeneration + 1)
    // Restoring focus preserves the viewport; an explicit arrow key still reveals
    // its next target through the gallery scroll request.
    state.handleGalleryKey(123, modifiers: [], from: b.id)
    #expect(state.galleryKeyboardFocusID == a.id)
    #expect(state.galleryKeyboardScrollGeneration == initialGeneration + 2)
}

@MainActor
@Test func previewEscapeLeavesLoupeBeforeClosingPreview() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxLoupe-\(UUID()).png")
    let bitmap = try #require(makeTestImage()?.representations.first as? NSBitmapImageRep)
    try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let state = makeTestAppState()
    state.libraryLoadTask?.cancel()
    let asset = previewRouteAsset(id: "zoom", name: url.lastPathComponent, addedAt: 0, sourceURL: url)
    state.assets = [asset]
    state.showPreview(for: asset)
    try #require(await waitForLightboxState(timeout: .seconds(3)) { state.previewAssetID == asset.id })
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 680),
                          styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.alphaValue = 0
    window.ignoresMouseEvents = true
    let host = NSHostingView(rootView: PreviewOverlay(asset: asset, presentation: state.preview).environmentObject(state))
    window.contentView = host
    defer { state.closePreview(); window.close() }
    window.orderFrontRegardless()
    func containsLoupe(_ view: NSView) -> Bool {
        view is PreviewLoupeView || view.subviews.contains { containsLoupe($0) }
    }
    try #require(await waitForLightboxState(timeout: .seconds(3)) { window.firstResponder is PreviewKeyboardView && state.previewPhase == .open })
    func press(_ code: UInt16, _ key: String) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
        window.sendEvent(event)
    }
    try press(6, "z")
    try #require(await waitForLightboxState(timeout: .seconds(3)) { containsLoupe(host) })
    try press(53, "\u{1b}")
    try #require(await waitForLightboxState(timeout: .seconds(3)) { !containsLoupe(host) })
    #expect(state.previewPhase == .open)
    try press(53, "\u{1b}")
    #expect(await waitForLightboxState(timeout: .seconds(3)) { state.previewPhase == .closed })
}
