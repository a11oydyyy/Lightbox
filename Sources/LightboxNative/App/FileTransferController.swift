import Foundation

/// Runs copy and move requests one at a time and reports their progress.
///
/// Owns the queue, the running task, the failure count across a batch and the
/// short delay before a finished batch's status goes away. It knows nothing
/// about tabs or the library: `AppState` decides where files go and applies
/// each finished request's results.
@MainActor
final class FileTransferController {
    typealias Executor = @Sendable (
        FileTransferRequest,
        @escaping @Sendable (FileTransferProgressUpdate) -> Void
    ) -> FileTransferResult

    /// The batch's progress, or nil when nothing is shown.
    private(set) var progress: FileTransferProgress? {
        didSet { if progress != oldValue { onProgressChange(progress) } }
    }
    /// Called whenever `progress` changes.
    var onProgressChange: (FileTransferProgress?) -> Void = { _ in }
    /// Called with each request's result, before progress moves on.
    var onResult: (FileTransferResult) -> Void = { _ in }

    private let executor: Executor
    private var queue: [FileTransferRequest] = []
    private var task: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var failures: [FileTransferFailure] = []

    init(executor: @escaping Executor) {
        self.executor = executor
    }

    deinit {
        task?.cancel()
        dismissTask?.cancel()
    }

    func enqueue(_ request: FileTransferRequest) {
        // A new batch starts counting failures afresh, unless the last one
        // failed and its status is still showing.
        if task == nil, queue.isEmpty, progress?.phase != .failed {
            failures = []
        }
        dismissTask?.cancel()
        dismissTask = nil
        queue.append(request)
        startNextIfNeeded()
    }

    func cancel() {
        queue = []
        task?.cancel()
    }

    /// Hides a finished batch's status. An active transfer keeps showing.
    func dismissStatus() {
        guard progress?.phase != .active else { return }
        dismissTask?.cancel()
        dismissTask = nil
        progress = nil
        failures = []
    }

    private func startNextIfNeeded() {
        guard task == nil, !queue.isEmpty else { return }
        let request = queue.removeFirst()
        progress = FileTransferProgress(
            requestID: request.id,
            operation: request.operation,
            phase: .active,
            completedCount: 0,
            totalCount: request.sourceURLs.count,
            failedCount: failures.count,
            currentName: request.sourceURLs.first?.lastPathComponent ?? "",
            failures: failures
        )

        let executor = executor
        let progressHandler: @Sendable (FileTransferProgressUpdate) -> Void = { [weak self] update in
            Task { @MainActor in
                self?.apply(update, requestID: request.id)
            }
        }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            let result = executor(request, progressHandler)
            await self?.finish(result, request: request)
        }
    }

    private func apply(_ update: FileTransferProgressUpdate, requestID: UUID) {
        guard var progress, progress.requestID == requestID, progress.phase == .active else { return }
        // One assignment, so each update publishes once.
        progress.completedCount = update.completedCount
        progress.totalCount = update.totalCount
        progress.currentName = update.currentName
        self.progress = progress
    }

    private func finish(_ result: FileTransferResult, request: FileTransferRequest) {
        guard var progress, progress.requestID == result.requestID else {
            task = nil
            startNextIfNeeded()
            return
        }

        onResult(result)
        failures += result.failures
        task = nil
        guard queue.isEmpty else {
            startNextIfNeeded()
            return
        }

        // 取消時只計已處理的主檔，附檔失敗不能算成下一張照片。
        if result.wasCancelled && !result.failures.isEmpty {
            let sources = Set(request.sourceURLs)
            progress.completedCount = result.successes.count + result.failures.count { sources.contains($0.sourceURL) }
        } else {
            progress.completedCount = result.wasCancelled ? result.successes.count : progress.totalCount
        }
        progress.failedCount = failures.count
        progress.failures = failures
        if let first = failures.first {
            progress.phase = .failed
            progress.currentName = first.sourceURL.lastPathComponent
        } else {
            progress.phase = result.wasCancelled ? .cancelled : .completed
        }
        self.progress = progress

        // Failures stay until dismissed; anything else goes away by itself.
        if failures.isEmpty {
            let requestID = result.requestID
            dismissTask?.cancel()
            dismissTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.4))
                guard !Task.isCancelled, let self, self.progress?.requestID == requestID else { return }
                self.progress = nil
            }
        }
    }
}
