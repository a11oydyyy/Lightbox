import Testing
import Combine
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import SQLite3
@testable import LightboxNative

@Test func fileTransferCopyKeepsExistingFileAndUsesFinderStyleCopyName() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferCopyTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = sourceFolder.appendingPathComponent("rose.jpg")
    let existing = destinationFolder.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)
    try Data("existing".utf8).write(to: existing)
    let request = FileTransferRequest(
        sourceURLs: [source],
        destinationFolderURL: destinationFolder,
        operation: .copy
    )

    let result = FileTransferService.perform(request) { _ in }

    let copied = try #require(result.successes.first?.destinationURL)
    #expect(copied.lastPathComponent == "rose copy.jpg")
    #expect(try Data(contentsOf: existing) == Data("existing".utf8))
    #expect(try Data(contentsOf: copied) == Data("source".utf8))
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func fileTransferMoveUsesNonDestructiveNameOnConflict() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferMoveTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let source = sourceFolder.appendingPathComponent("rose.jpg")
    let existing = destinationFolder.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)
    try Data("existing".utf8).write(to: existing)
    let request = FileTransferRequest(
        sourceURLs: [source],
        destinationFolderURL: destinationFolder,
        operation: .move
    )

    let result = FileTransferService.perform(request) { _ in }

    let moved = try #require(result.successes.first?.destinationURL)
    #expect(moved.lastPathComponent == "rose 2.jpg")
    #expect(!FileManager.default.fileExists(atPath: source.path))
    #expect(try Data(contentsOf: existing) == Data("existing".utf8))
    #expect(try Data(contentsOf: moved) == Data("source".utf8))
}

@Test func fileTransferCancellationBeforeCopyLeavesNoPartialDestination() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferCancelTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = sourceFolder.appendingPathComponent("rose.jpg")
    let destination = destinationFolder.appendingPathComponent("rose.jpg")
    try Data(repeating: 7, count: 1_024).write(to: source)
    let request = FileTransferRequest(
        sourceURLs: [source],
        destinationFolderURL: destinationFolder,
        operation: .copy
    )

    let task = Task.detached {
        try? await Task.sleep(for: .milliseconds(50))
        return FileTransferService.perform(request) { _ in }
    }
    task.cancel()
    let result = await task.value

    #expect(result.wasCancelled)
    #expect(result.successes.isEmpty)
    #expect(result.failures.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func fileTransferCancellationInterruptsAnActiveFileCopy() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxActiveCopyCancelTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = sourceFolder.appendingPathComponent("large.jpg")
    let destination = destinationFolder.appendingPathComponent("large.jpg")
    try Data(repeating: 9, count: 8 * 1_024 * 1_024).write(to: source)
    let request = FileTransferRequest(
        sourceURLs: [source],
        destinationFolderURL: destinationFolder,
        operation: .copy
    )
    let cancellation = FileCopyCancellationProbe(cancelAfterCheck: 4)

    let result = FileTransferService.perform(
        request,
        progress: { _ in },
        shouldCancel: { cancellation.shouldCancel() }
    )

    #expect(result.wasCancelled)
    #expect(result.successes.isEmpty)
    #expect(result.failures.isEmpty)
    #expect(cancellation.checkCount >= 4)
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: destinationFolder.path)
    #expect(leftovers.isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@Test func concurrentCopiesNeverOverwriteEachOther() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxConcurrentCopyTests-\(UUID().uuidString)", isDirectory: true)
    let firstFolder = root.appendingPathComponent("First", isDirectory: true)
    let secondFolder = root.appendingPathComponent("Second", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: firstFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: secondFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstSource = firstFolder.appendingPathComponent("rose.jpg")
    let secondSource = secondFolder.appendingPathComponent("rose.jpg")
    try Data("first".utf8).write(to: firstSource)
    try Data("second".utf8).write(to: secondSource)
    let firstRequest = FileTransferRequest(
        sourceURLs: [firstSource],
        destinationFolderURL: destinationFolder,
        operation: .copy
    )
    let secondRequest = FileTransferRequest(
        sourceURLs: [secondSource],
        destinationFolderURL: destinationFolder,
        operation: .copy
    )

    let firstTask = Task.detached { FileTransferService.perform(firstRequest) { _ in } }
    let secondTask = Task.detached { FileTransferService.perform(secondRequest) { _ in } }
    let results = await [firstTask.value, secondTask.value]
    let destinations = results.flatMap(\.successes).map(\.destinationURL)

    #expect(results.allSatisfy { $0.failures.isEmpty })
    #expect(Set(destinations.map(\.lastPathComponent)).count == 2)
    let copiedContents = try Set(destinations.map { try Data(contentsOf: $0) })
    #expect(copiedContents == [Data("first".utf8), Data("second".utf8)])
}

@MainActor
@Test func queuedFileTransferRunsOffMainActorAndRefreshesTarget() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferQueueTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = sourceFolder.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)

    let appState = makeTestAppState(fileTransferExecutor: { request, progress in
        #expect(!Thread.isMainThread)
        return FileTransferService.perform(request, progress: progress)
    })
    appState.openSidebarFolderInNewTab(destinationFolder)
    let targetTabID = appState.activeTabID

    #expect(appState.enqueueFileTransfer(sourceURLs: [source], to: targetTabID, operation: .copy))
    #expect(await waitForLightboxState {
        FileManager.default.fileExists(atPath: destinationFolder.appendingPathComponent("rose.jpg").path)
            && appState.fileTransferProgress?.phase == .completed
    })
    #expect(appState.fileTransferProgress?.completedCount == 1)
    #expect(appState.fileTransferProgress?.failedCount == 0)
}

// 在同一個主執行緒回合完成，避免把背景執行緒的排程延遲算成傳輸時間。
@MainActor
@Test func completedTransferBeforeAppearanceDelayNeverShowsProgress() async throws {
    let state = makeTestAppState()
    var progress = FileTransferProgress(requestID: UUID(), operation: .copy, phase: .active,
        completedCount: 0, totalCount: 1, failedCount: 0, currentName: "rose.jpg")
    state.fileTransfers.onProgressChange(progress)
    #expect(!state.showsTransferProgress)
    progress.phase = .completed
    progress.completedCount = 1
    state.fileTransfers.onProgressChange(progress)
    #expect(!state.showsTransferProgress)
    try await Task.sleep(for: WorkMotion.appearDelay + .milliseconds(50))
    #expect(!state.showsTransferProgress)
}

// Transfer progress ticks reach the header through BackgroundActivityState;
// the app state publishes only when a transfer starts or finishes.
@MainActor
@Test func fileTransferProgressTicksDoNotRepublishTheAppState() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxTransferPublishTests-\(UUID().uuidString)", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)
    let ticks = 30
    let appState = makeTestAppState(fileTransferExecutor: { request, progress in
        for index in 1...ticks {
            progress(FileTransferProgressUpdate(completedCount: index, totalCount: ticks, currentName: "\(index).jpg"))
            Thread.sleep(forTimeInterval: 0.002)
        }
        return FileTransferResult(requestID: request.id, operation: request.operation,
                                  successes: [], failures: [], wasCancelled: false)
    })
    appState.openSidebarFolderInNewTab(destinationFolder)
    let targetTabID = appState.activeTabID
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })

    var appStateChanges = 0
    var activityChanges = 0
    let appStateObserver = appState.objectWillChange.sink { appStateChanges += 1 }
    let activityObserver = appState.activity.objectWillChange.sink { activityChanges += 1 }
    defer { appStateObserver.cancel(); activityObserver.cancel() }

    #expect(appState.enqueueFileTransfer(sourceURLs: [source], to: targetTabID, operation: .copy))
    #expect(await waitForLightboxState { appState.fileTransferProgress?.phase == .completed })
    #expect(activityChanges >= ticks)
    // Previously each tick republished the app state three times.
    #expect(appStateChanges < 10, "app state published \(appStateChanges) times")
}

@MainActor
@Test func partiallyCommittedMoveRefreshesDestinationAndKeepsSource() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxPartialMoveTests-\(UUID().uuidString)", isDirectory: true)
    let sourceFolder = root.appendingPathComponent("Source", isDirectory: true)
    let destinationFolder = root.appendingPathComponent("Destination", isDirectory: true)
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = sourceFolder.appendingPathComponent("rose.jpg")
    let destination = destinationFolder.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)
    let appState = makeTestAppState(fileTransferExecutor: { request, _ in
        try? Data("source".utf8).write(to: destination)
        return FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: [],
            failures: [
                FileTransferFailure(
                    sourceURL: source,
                    message: "Source could not be removed",
                    committedDestinationURL: destination
                )
            ],
            wasCancelled: false
        )
    })
    appState.openSidebarFolderInNewTab(destinationFolder)
    #expect(await waitForLightboxState { appState.libraryLoadingStatus == nil })

    #expect(appState.enqueueFileTransfer(sourceURLs: [source], to: appState.activeTabID, operation: .move))
    #expect(await waitForLightboxState {
        appState.fileTransferProgress?.phase == .failed
            && appState.activeAssets.contains(where: { $0.sourceURL == destination })
    })
    #expect(FileManager.default.fileExists(atPath: source.path))
    #expect(FileManager.default.fileExists(atPath: destination.path))
}

@MainActor
@Test func failedFileTransferPersistsUntilExplicitlyDismissed() async throws {
    let destinationFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferFailureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: destinationFolder) }
    let missingSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("missing-\(UUID().uuidString).jpg")
    let appState = makeTestAppState(fileTransferExecutor: { request, _ in
        FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: [],
            failures: [FileTransferFailure(sourceURL: missingSource, message: "Unavailable")],
            wasCancelled: false
        )
    })
    appState.openSidebarFolderInNewTab(destinationFolder)

    #expect(appState.enqueueFileTransfer(
        sourceURLs: [missingSource],
        to: appState.activeTabID,
        operation: .copy
    ))
    #expect(await waitForLightboxState { appState.fileTransferProgress?.phase == .failed })
    try await Task.sleep(for: .seconds(3.4))
    #expect(appState.fileTransferProgress?.phase == .failed)
    #expect(appState.showsTransferProgress)
    #expect(appState.fileTransferProgress?.currentName == missingSource.lastPathComponent)

    appState.dismissFileTransferStatus()
    #expect(appState.fileTransferProgress == nil)
}

@MainActor
@Test func queuedFileTransfersKeepEarlierFailureInFinalSummary() async throws {
    let destinationFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxQueuedFailureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: destinationFolder) }
    let firstSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("first-missing-\(UUID().uuidString).jpg")
    let secondSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("second-\(UUID().uuidString).jpg")
    let executionCount = TestCounter()
    let firstExecutionGate = DispatchSemaphore(value: 0)
    let appState = makeTestAppState(fileTransferExecutor: { request, _ in
        executionCount.increment()
        if executionCount.count == 1 {
            firstExecutionGate.wait()
            return FileTransferResult(
                requestID: request.id,
                operation: request.operation,
                successes: [],
                failures: [FileTransferFailure(sourceURL: request.sourceURLs[0], message: "Unavailable")],
                wasCancelled: false
            )
        }
        let destination = destinationFolder.appendingPathComponent(request.sourceURLs[0].lastPathComponent)
        return FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: [FileTransferSuccess(sourceURL: request.sourceURLs[0], destinationURL: destination)],
            failures: [],
            wasCancelled: false
        )
    })
    appState.openSidebarFolderInNewTab(destinationFolder)

    #expect(appState.enqueueFileTransfer(sourceURLs: [firstSource], to: appState.activeTabID, operation: .copy))
    #expect(appState.enqueueFileTransfer(sourceURLs: [secondSource], to: appState.activeTabID, operation: .copy))
    firstExecutionGate.signal()

    #expect(await waitForLightboxState {
        executionCount.count == 2 && appState.fileTransferProgress?.phase == .failed
    })
    #expect(appState.fileTransferProgress?.failedCount == 1)
    #expect(appState.fileTransferProgress?.currentName == firstSource.lastPathComponent)
}

@MainActor
@Test func newTransferDoesNotEraseUndismissedFailureSummary() async throws {
    let destinationFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxUndismissedFailureTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: destinationFolder) }
    let firstSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("first-missing-\(UUID().uuidString).jpg")
    let secondSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("second-\(UUID().uuidString).jpg")
    let executionCount = TestCounter()
    let appState = makeTestAppState(fileTransferExecutor: { request, _ in
        executionCount.increment()
        if executionCount.count == 1 {
            return FileTransferResult(
                requestID: request.id,
                operation: request.operation,
                successes: [],
                failures: [FileTransferFailure(sourceURL: request.sourceURLs[0], message: "Unavailable")],
                wasCancelled: false
            )
        }
        return FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: [
                FileTransferSuccess(
                    sourceURL: request.sourceURLs[0],
                    destinationURL: destinationFolder.appendingPathComponent(request.sourceURLs[0].lastPathComponent)
                )
            ],
            failures: [],
            wasCancelled: false
        )
    })
    appState.openSidebarFolderInNewTab(destinationFolder)

    #expect(appState.enqueueFileTransfer(sourceURLs: [firstSource], to: appState.activeTabID, operation: .copy))
    #expect(await waitForLightboxState { appState.fileTransferProgress?.phase == .failed })
    #expect(appState.enqueueFileTransfer(sourceURLs: [secondSource], to: appState.activeTabID, operation: .copy))

    #expect(await waitForLightboxState {
        executionCount.count == 2 && appState.fileTransferProgress?.phase == .failed
    })
    #expect(appState.fileTransferProgress?.failedCount == 1)
    #expect(appState.fileTransferProgress?.currentName == firstSource.lastPathComponent)
}

@MainActor
@Test func earlierFailureRemainsPrimaryWhenLaterTransferIsCancelled() async throws {
    let destinationFolder = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFailureThenCancelTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: destinationFolder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: destinationFolder) }
    let firstSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("first-missing-\(UUID().uuidString).jpg")
    let secondSource = destinationFolder.deletingLastPathComponent()
        .appendingPathComponent("second-\(UUID().uuidString).jpg")
    let executionCount = TestCounter()
    let firstExecutionGate = DispatchSemaphore(value: 0)
    let appState = makeTestAppState(fileTransferExecutor: { request, _ in
        executionCount.increment()
        if executionCount.count == 1 {
            firstExecutionGate.wait()
            return FileTransferResult(
                requestID: request.id,
                operation: request.operation,
                successes: [],
                failures: [FileTransferFailure(sourceURL: request.sourceURLs[0], message: "Unavailable")],
                wasCancelled: false
            )
        }
        while !Task.isCancelled {
            usleep(2_000)
        }
        return FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: [],
            failures: [],
            wasCancelled: true
        )
    })
    appState.openSidebarFolderInNewTab(destinationFolder)

    #expect(appState.enqueueFileTransfer(sourceURLs: [firstSource], to: appState.activeTabID, operation: .copy))
    #expect(appState.enqueueFileTransfer(sourceURLs: [secondSource], to: appState.activeTabID, operation: .copy))
    firstExecutionGate.signal()
    #expect(await waitForLightboxState { executionCount.count == 2 })
    appState.cancelFileTransfer()

    #expect(await waitForLightboxState { appState.fileTransferProgress?.phase == .failed })
    #expect(appState.fileTransferProgress?.failedCount == 1)
    #expect(appState.fileTransferProgress?.currentName == firstSource.lastPathComponent)
}

@MainActor
@Test func movingWithinSameTabIsANoopAndKeepsVisibleAsset() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxFileTransferNoopTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appendingPathComponent("rose.jpg")
    try Data("source".utf8).write(to: source)

    let appState = makeTestAppState()
    let librarySource = LibrarySource.favorites(rootURL: root)
    appState.sources = [librarySource]
    appState.chooseSource(librarySource.id)
    #expect(await waitForLightboxState { appState.assets.count == 1 && appState.libraryLoadingStatus == nil })
    let assetID = try #require(appState.assets.first?.id)

    #expect(appState.enqueueFileTransfer(sourceURLs: [source], to: appState.activeTabID, operation: .move))
    #expect(await waitForLightboxState { appState.fileTransferProgress?.phase == .completed })
    #expect(FileManager.default.fileExists(atPath: source.path))
    #expect(appState.assets.contains(where: { $0.id == assetID }))
}

@MainActor
@Test func draggingSelectedAssetResolvesSelectionOnlyWhenDragBegins() async throws {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("LightboxDragSelectionTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let firstURL = root.appendingPathComponent("a.jpg")
    let secondURL = root.appendingPathComponent("b.jpg")
    try Data("a".utf8).write(to: firstURL)
    try Data("b".utf8).write(to: secondURL)
    let first = previewRouteAsset(id: "first", name: "a.jpg", addedAt: 0, sourceURL: firstURL)
    let second = previewRouteAsset(id: "second", name: "b.jpg", addedAt: 1, sourceURL: secondURL)
    let appState = makeTestAppState()
    appState.assets = [first, second]
    appState.replaceSelection(with: [first.id, second.id])

    #expect(Set(appState.dragSourceURLs(for: first)) == [firstURL.standardizedFileURL, secondURL.standardizedFileURL])
    appState.replaceSelection(with: [second.id])
    #expect(appState.dragSourceURLs(for: first) == [firstURL.standardizedFileURL])
}

private final class FileCopyCancellationProbe: @unchecked Sendable {
    private let lock = NSLock()
    private let cancelAfterCheck: Int
    private var checks = 0

    init(cancelAfterCheck: Int) {
        self.cancelAfterCheck = cancelAfterCheck
    }

    var checkCount: Int {
        lock.withLock { checks }
    }

    func shouldCancel() -> Bool {
        lock.withLock {
            checks += 1
            return checks >= cancelAfterCheck
        }
    }
}

@Test(arguments: [FileTransferOperation.copy, .move])
func fileTransferSkipsDanglingSymlinks(operation: FileTransferOperation) throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxDangling-\(UUID())")
    let sourceFolder = root.appendingPathComponent("Source")
    let destination = root.appendingPathComponent("Destination")
    try FileManager.default.createDirectory(at: sourceFolder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = sourceFolder.appendingPathComponent("rose.jpg")
    try Data("original".utf8).write(to: source)
    let names = ["rose.jpg", operation == .copy ? "rose copy.jpg" : "rose 2.jpg"]
    for name in names {
        try FileManager.default.createSymbolicLink(
            atPath: destination.appendingPathComponent(name).path,
            withDestinationPath: "missing-target"
        )
    }
    let deadline = Date().addingTimeInterval(1)
    let result = FileTransferService.perform(
        FileTransferRequest(sourceURLs: [source], destinationFolderURL: destination, operation: operation),
        progress: { _ in },
        shouldCancel: { Date() >= deadline }
    )
    #expect(!result.wasCancelled)
    #expect(result.failures.isEmpty)
    let output = try #require(result.successes.first?.destinationURL)
    #expect(output.lastPathComponent == (operation == .copy ? "rose copy 2.jpg" : "rose 3.jpg"))
    #expect(try Data(contentsOf: output) == Data("original".utf8))
    #expect(FileManager.default.fileExists(atPath: source.path) == (operation == .copy))
    for name in names {
        #expect(try FileManager.default.destinationOfSymbolicLink(
            atPath: destination.appendingPathComponent(name).path
        ) == "missing-target")
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).count == 3)
}

@Test func fileTransferRejectsIncompleteDirectoryCopies() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = root.appendingPathComponent("album", isDirectory: true)
    let target = root.appendingPathComponent("target", isDirectory: true)
    try fm.createDirectory(at: source, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    let blocked = source.appendingPathComponent("unreadable.jpg")
    try Data([1]).write(to: blocked)
    try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: blocked.path)
    defer { _ = chmod(blocked.path, 0o600) }
    guard !fm.isReadableFile(atPath: blocked.path) else { return }
    let deadline = Date().addingTimeInterval(2)
    let result = FileTransferService.perform(.init(sourceURLs: [source], destinationFolderURL: target, operation: .copy),
        progress: { _ in }, shouldCancel: { Date() > deadline })
    #expect(!result.wasCancelled)
    #expect(result.successes.isEmpty)
    #expect(result.failures.count == 1)
    #expect(try fm.contentsOfDirectory(atPath: target.path).isEmpty)
}

@Test func fileTransferProtectsTheSourceTreeAndPreservesImageData() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let source = root.appendingPathComponent("album", isDirectory: true)
    let nested = source.appendingPathComponent("nested", isDirectory: true)
    let target = root.appendingPathComponent("target", isDirectory: true)
    let alias = root.appendingPathComponent("alias")
    try fm.createDirectory(at: nested, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    try fm.createSymbolicLink(at: alias, withDestinationURL: nested)
    let photo = source.appendingPathComponent("photo.png")
    let bitmap = try #require(makeTestImage(size: 32)?.representations.first as? NSBitmapImageRep)
    let bytes = try #require(bitmap.representation(using: .png, properties: [:]))
    try bytes.write(to: photo)
    for folder in [source, nested, alias] {
        let deadline = Date().addingTimeInterval(1)
        let result = FileTransferService.perform(.init(sourceURLs: [source], destinationFolderURL: folder, operation: .copy),
            progress: { _ in }, shouldCancel: { Date() > deadline })
        #expect(result.failures.count == 1 && !result.wasCancelled && result.successes.isEmpty)
    }
    #expect(try fm.contentsOfDirectory(atPath: nested.path).isEmpty)
    let result = FileTransferService.perform(.init(sourceURLs: [source], destinationFolderURL: target, operation: .copy),
                                             progress: { _ in })
    let output = try #require(result.successes.first?.destinationURL.appendingPathComponent("photo.png"))
    #expect(try Data(contentsOf: photo) == bytes)
    #expect(try Data(contentsOf: output) == bytes)
    let imageSource = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(imageSource, 0, nil))
    #expect(image.width == 32 && image.height == 32)
}

@Test func fileTransferCopiesALinkWithoutFollowingItsTarget() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let target = root.appendingPathComponent("target")
    try fm.createDirectory(at: target, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("original.jpg")
    try Data([7]).write(to: file)
    let link = root.appendingPathComponent("link.jpg")
    try fm.createSymbolicLink(at: link, withDestinationURL: file)
    let result = FileTransferService.perform(.init(sourceURLs: [link], destinationFolderURL: target, operation: .copy),
                                             progress: { _ in })
    let output = try #require(result.successes.first?.destinationURL)
    #expect(try fm.destinationOfSymbolicLink(atPath: output.path) == fm.destinationOfSymbolicLink(atPath: link.path))
    #expect(try Data(contentsOf: file) == Data([7]))
}
