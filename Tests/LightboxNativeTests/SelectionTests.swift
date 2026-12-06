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
@Test func shiftSelectionKeepsMultiSelectActiveForPlainClicks() async throws {
    let appState = makeTestAppState()
    let first = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)
    let second = previewRouteAsset(id: "asset-b", name: "b.jpg", addedAt: 1)

    appState.assets = [first, second]
    appState.handleAssetClick(first, modifiers: [.shift], sourceFrame: nil)
    appState.handleAssetClick(second, modifiers: [], sourceFrame: nil)

    #expect(appState.selectedAssetIDs == [first.id, second.id])
    #expect(appState.previewAssetID == nil)
}

@MainActor
@Test func plainClickExitsMultiSelectAfterTogglingLastAssetOff() async throws {
    let appState = makeTestAppState()
    let asset = previewRouteAsset(id: "asset-a", name: "a.jpg", addedAt: 0)

    appState.assets = [asset]
    appState.handleAssetClick(asset, modifiers: [.shift], sourceFrame: nil)
    appState.handleAssetClick(asset, modifiers: [], sourceFrame: nil)

    #expect(appState.selectedAssetIDs.isEmpty)
    #expect(appState.previewAssetID == nil)

    appState.handleAssetClick(asset, modifiers: [], sourceFrame: nil)

    #expect(appState.previewAssetID == asset.id)
    appState.closePreview()
}

@Test func rubberBandLayerIgnoresClicksAboveFirstAsset() async throws {
    let assetFrames = [
        CGRect(x: 40, y: 240, width: 180, height: 220),
        CGRect(x: 240, y: 260, width: 180, height: 220)
    ]

    #expect(RubberBandSelectionView.isAboveSelectableAssetArea(
        CGPoint(x: 80, y: 180),
        assetFrames: assetFrames
    ))
    #expect(!RubberBandSelectionView.isAboveSelectableAssetArea(
        CGPoint(x: 80, y: 300),
        assetFrames: assetFrames
    ))
}

@Test func rubberBandLayerMapsAppKitPointIntoGalleryCoordinates() async throws {
    let assetFrames = [
        CGRect(x: 320, y: 260, width: 180, height: 220)
    ]
    let mappedPoint = RubberBandSelectionView.selectionPoint(
        from: CGPoint(x: 360, y: 700),
        boundsHeight: 1_000
    )

    #expect(mappedPoint == CGPoint(x: 360, y: 300))
    #expect(RubberBandSelectionView.isInsideAssetFrame(
        mappedPoint,
        assetFrames: assetFrames
    ))
}

@Test @MainActor func galleryKeyboardRangeSelectionAllAndEscape() {
    let appState = makeTestAppState()
    appState.assets = (0..<3).map { index in
        previewRouteAsset(id: "keyboard-\(index)", name: "\(index).jpg", addedAt: Double(index))
    }
    let ids = appState.activeAssets.map(\.id)
    appState.handleGalleryKey(124, modifiers: .shift, from: ids[0])
    #expect(appState.selectedAssetIDs == Set(ids.prefix(2)))
    #expect(appState.galleryKeyboardFocusID == ids[1])
    appState.handleGalleryKey(124, modifiers: .shift, from: ids[1])
    #expect(appState.selectedAssetIDs == Set(ids))
    appState.handleGalleryKey(123, modifiers: [], from: ids[2])
    #expect(appState.selectedAssetIDs == [ids[1]])
    appState.handleGalleryKey(0, modifiers: .command, from: ids[1])
    #expect(appState.selectedAssetIDs == Set(ids))
    appState.handleGalleryKey(53, modifiers: [], from: ids[1])
    #expect(appState.selectedAssetIDs.isEmpty)
}

@Test @MainActor func galleryFolderAndImageSelectionAreMutuallyExclusive() {
    let state = makeTestAppState()
    let a = previewRouteAsset(id: "select-a", name: "a.jpg", addedAt: 0)
    let b = previewRouteAsset(id: "select-b", name: "b.jpg", addedAt: 1)
    state.assets = [a, b]
    state.replaceSelection(with: [a.id, b.id])
    state.galleryKeyboardFocusID = b.id
    state.selectGalleryFolder("folder-a")
    #expect(state.selectedAssetIDs.isEmpty)
    #expect(state.selectedAssetID == nil)
    #expect(state.galleryKeyboardFocusID == nil)
    #expect(!state.canMoveSelectionToTrash)
    #expect(state.selectedGalleryFolderID == "folder-a")
    state.handleAssetClick(a, modifiers: .command, sourceFrame: nil)
    #expect(state.selectedGalleryFolderID == nil)
    #expect(state.selectedAssetIDs == [a.id])
    state.selectGalleryFolder("folder-a")
    state.replaceSelection(with: [b.id])
    #expect(state.selectedGalleryFolderID == nil)
}

@MainActor
@Test func repeatedRubberBandSelectionDoesNotRepublishUnchangedState() {
    let state = makeTestAppState()
    state.assets = (0..<10_000).map { index in
        previewRouteAsset(id: "selection-\(index)", name: "\(index).jpg", addedAt: Double(index))
    }
    let selected = Set(state.activeAssetIDList.suffix(4))
    state.replaceSelection(with: selected)
    let primary = state.selectedAssetID
    var publications = 0
    let subscription = state.objectWillChange.sink { publications += 1 }
    for _ in 0..<100 { state.replaceSelection(with: selected) }
    subscription.cancel()
    #expect(publications == 0)
    #expect(state.selectedAssetIDs == selected)
    #expect(state.selectedAssetID == primary)
    state.replaceSelection(with: [])
    #expect(state.selectedAssetIDs.isEmpty)
    #expect(state.selectedAssetID == nil)
}
