import Foundation

enum FileTransferOperation: String, Equatable, Sendable {
    case copy
    case move
}

struct FileTransferRequest: Identifiable, Equatable, Sendable {
    let id = UUID()
    let sourceURLs: [URL]
    let destinationFolderURL: URL
    let operation: FileTransferOperation

    init(sourceURLs: [URL], destinationFolderURL: URL, operation: FileTransferOperation) {
        // 佇列與實際傳輸共用同一份清單，RAW 附檔不另計進度。
        var seen = Set<String>()
        let files = sourceURLs.compactMap { url -> URL? in
            guard url.isFileURL else { return nil }
            let file = url.standardizedFileURL
            return seen.insert(file.path).inserted ? file : nil
        }
        self.sourceURLs = RawSidecar.withoutCompanions(files)
        self.destinationFolderURL = destinationFolderURL.standardizedFileURL
        self.operation = operation
    }
}

struct FileTransferProgressUpdate: Equatable, Sendable {
    var completedCount: Int
    var totalCount: Int
    var currentName: String
}

struct FileTransferSuccess: Equatable, Sendable {
    var sourceURL: URL
    var destinationURL: URL
}

struct FileTransferFailure: Equatable, Sendable {
    var sourceURL: URL
    var message: String
    var committedDestinationURL: URL?

    init(sourceURL: URL, message: String, committedDestinationURL: URL? = nil) {
        self.sourceURL = sourceURL
        self.message = message
        self.committedDestinationURL = committedDestinationURL
    }
}

struct FileTransferResult: Equatable, Sendable {
    var requestID: UUID
    var operation: FileTransferOperation
    var successes: [FileTransferSuccess]
    var failures: [FileTransferFailure]
    var wasCancelled: Bool
}

struct FileTransferProgress: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case active
        case completed
        case failed
        case cancelled
    }

    var requestID: UUID
    var operation: FileTransferOperation
    var phase: Phase
    var completedCount: Int
    var totalCount: Int
    var failedCount: Int
    var currentName: String
    /// The batch's failures so far, each with its reason.
    var failures: [FileTransferFailure] = []

    var fractionCompleted: Double {
        guard totalCount > 0 else { return phase == .active ? 0 : 1 }
        return min(1, max(0, Double(completedCount) / Double(totalCount)))
    }
}
