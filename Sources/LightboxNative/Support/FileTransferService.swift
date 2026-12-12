import Darwin
import Foundation

enum FileTransferService {
    static func perform(
        _ request: FileTransferRequest,
        progress: @escaping @Sendable (FileTransferProgressUpdate) -> Void,
        shouldCancel: @escaping @Sendable () -> Bool = { Task.isCancelled },
        flush: @escaping @Sendable (URL) -> Int32? = { ExclusiveRename.flushTree(at: $0) }
    ) -> FileTransferResult {
        let fileManager = FileManager.default
        let destinationFolder = request.destinationFolderURL
        var successes: [FileTransferSuccess] = []
        var failures: [FileTransferFailure] = []
        var wasCancelled = false
        let sourceURLs = request.sourceURLs

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: destinationFolder.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return FileTransferResult(
                requestID: request.id,
                operation: request.operation,
                successes: [],
                failures: sourceURLs.map {
                    FileTransferFailure(sourceURL: $0, message: "Destination folder is unavailable")
                },
                wasCancelled: false
            )
        }

        for (index, source) in sourceURLs.enumerated() {
            if shouldCancel() {
                wasCancelled = true
                break
            }
            func report(_ completed: Int) {
                progress(.init(completedCount: completed, totalCount: sourceURLs.count,
                               currentName: source.lastPathComponent))
            }
            report(index)
            defer { if !wasCancelled { report(index + 1) } }

            var info = stat()
            guard lstat(source.path, &info) == 0 else {
                failures.append(FileTransferFailure(sourceURL: source, message: "Source item is unavailable"))
                continue
            }

            if request.operation == .move,
               source.deletingLastPathComponent().standardizedFileURL.path == destinationFolder.path {
                successes.append(FileTransferSuccess(sourceURL: source, destinationURL: source))
                continue
            }

            do {
                if info.st_mode & S_IFMT == S_IFDIR {
                    var relationship = FileManager.URLRelationship.other
                    try fileManager.getRelationship(&relationship, ofDirectoryAt: source.resolvingSymlinksInPath(),
                                                    toItemAt: destinationFolder.resolvingSymlinksInPath())
                    guard relationship == .other else { throw POSIXError(.EINVAL) }
                }
                let sidecars = info.st_mode & S_IFMT == S_IFREG ? RawSidecar.existing(for: source) : []
                func sidecarDestinations(for destination: URL) -> [URL] {
                    sidecars.map { destination.deletingLastPathComponent().appendingPathComponent(
                        RawSidecar.name(of: $0, for: source, whenNamed: destination.lastPathComponent)) }
                }
                // A name free for the sidecars too, so they keep matching the RAW.
                let preferredDestination = try availableDestinationURL(
                    for: source,
                    in: destinationFolder,
                    operation: request.operation,
                    shouldCancel: shouldCancel,
                    alsoFree: sidecarDestinations
                )
                let outcome = try transferItem(
                    from: source,
                    to: preferredDestination,
                    operation: request.operation,
                    shouldCancel: shouldCancel,
                    flush: flush,
                    alsoFree: sidecarDestinations
                )
                if let failureMessage = outcome.failureMessage {
                    failures.append(
                        FileTransferFailure(
                            sourceURL: source,
                            message: failureMessage,
                            committedDestinationURL: outcome.destinationURL
                        )
                    )
                } else {
                    successes.append(FileTransferSuccess(sourceURL: source, destinationURL: outcome.destinationURL))
                    // Not counted as items of their own; only a sidecar left behind is reported.
                    for (sidecar, destination) in zip(sidecars, sidecarDestinations(for: outcome.destinationURL)) {
                        let sidecarOutcome = try? transferItem(from: sidecar, to: destination, operation: request.operation,
                                                               shouldCancel: { false }, flush: flush)
                        if sidecarOutcome?.destinationURL != destination || sidecarOutcome?.failureMessage != nil {
                            failures.append(FileTransferFailure(
                                sourceURL: sidecar,
                                message: "The photo was transferred, but its develop settings (.xmp) were not",
                                committedDestinationURL: sidecarOutcome?.destinationURL
                            ))
                        }
                    }
                }
            } catch is CancellationError {
                wasCancelled = true
                break
            } catch {
                failures.append(FileTransferFailure(sourceURL: source, message: error.localizedDescription))
            }
        }

        return FileTransferResult(
            requestID: request.id,
            operation: request.operation,
            successes: successes,
            failures: failures,
            wasCancelled: wasCancelled
        )
    }

    private static func transferItem(
        from sourceURL: URL,
        to destinationURL: URL,
        operation: FileTransferOperation,
        shouldCancel: @escaping @Sendable () -> Bool,
        flush: @escaping @Sendable (URL) -> Int32?,
        alsoFree: ((URL) -> [URL])? = nil
    ) throws -> FileTransferItemOutcome {
        let folder = destinationURL.deletingLastPathComponent()
        // RAW 每次避開撞名都要重查 XMP。附檔只能用已確定的名稱，否則留在來源。
        func commit(_ item: URL) throws -> URL {
            var target = destinationURL
            while true {
                guard !shouldCancel() else { throw CancellationError() }
                let error = ExclusiveRename.rename(item, to: target)
                if error == 0 { return target }
                guard error == EEXIST, let alsoFree else {
                    throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
                }
                target = try availableDestinationURL(for: sourceURL, in: folder, operation: operation,
                                                     shouldCancel: shouldCancel, alsoFree: alsoFree)
            }
        }

        if operation == .move {
            do { return FileTransferItemOutcome(destinationURL: try commit(sourceURL)) }
            catch let error as POSIXError where error.code == .EXDEV { /* 跨磁碟需先拷貝 */ }
        }

        guard !shouldCancel() else { throw CancellationError() }
        let original = operation == .move ? try MoveSnapshot(at: sourceURL, shouldCancel: shouldCancel) : nil
        let temporaryURL = folder.appendingPathComponent(
            ".lightbox-transfer-\(UUID().uuidString)",
            isDirectory: sourceURL.hasDirectoryPath
        )
        // A long copy keeps the folder's mtime old; say it is in use.
        StaleTemporaryItems.registerInUse(temporaryURL)
        defer { StaleTemporaryItems.unregisterInUse(temporaryURL) }
        do {
            try copyItemWithCancellation(from: sourceURL, to: temporaryURL, shouldCancel: shouldCancel)
            let committedDestination = try commit(temporaryURL)
            if let original {
                // 先把複本寫入磁碟，才移除來源；失敗則保留來源並回報。
                if let flushError = flush(committedDestination) {
                    return FileTransferItemOutcome(
                        destinationURL: committedDestination,
                        failureMessage: "Copied to destination, but it could not be flushed to disk, so the source item was kept: \(String(cString: strerror(flushError)))"
                    )
                }
                do {
                    try original.verify(source: sourceURL, copy: committedDestination, shouldCancel: shouldCancel)
                    try original.removeVerifiedItems(at: sourceURL)
                } catch {
                    return FileTransferItemOutcome(
                        destinationURL: committedDestination,
                        failureMessage: "Copied to destination, but the source item could not be removed: \(error.localizedDescription)"
                    )
                }
            }
            return FileTransferItemOutcome(destinationURL: committedDestination)
        } catch {
            try? FileManager.default.removeItem(at: temporaryURL)
            throw error
        }
    }

    private static func copyItemWithCancellation(
        from sourceURL: URL,
        to destinationURL: URL,
        shouldCancel: @escaping @Sendable () -> Bool
    ) throws {
        guard let state = copyfile_state_alloc() else {
            throw POSIXError(.ENOMEM)
        }
        defer { copyfile_state_free(state) }

        let cancellationContext = Unmanaged.passRetained(
            FileCopyCancellationContext(shouldCancel: shouldCancel)
        )
        defer { cancellationContext.release() }
        let callback: copyfile_callback_t = { _, stage, _, _, _, context in
            // CONTINUE 會略過無法讀取的子檔案，甚至讓不完整的複本被當成搬移成功。
            if stage == COPYFILE_ERR { return Int32(COPYFILE_QUIT) }
            guard let context else { return Int32(COPYFILE_CONTINUE) }
            let cancellation = Unmanaged<FileCopyCancellationContext>
                .fromOpaque(context)
                .takeUnretainedValue()
            return cancellation.shouldCancel()
                ? Int32(COPYFILE_QUIT)
                : Int32(COPYFILE_CONTINUE)
        }
        let callbackPointer = unsafeBitCast(callback, to: UnsafeRawPointer.self)
        guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), callbackPointer) == 0,
              copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), cancellationContext.toOpaque()) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        var info = stat()
        guard lstat(sourceURL.path, &info) == 0 else { throw POSIXError(.ENOENT) }
        var flags = copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
        if info.st_mode & S_IFMT == S_IFDIR {
            flags |= copyfile_flags_t(COPYFILE_RECURSIVE)
        }

        let copyResult = sourceURL.withUnsafeFileSystemRepresentation { sourcePath in
            destinationURL.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else { return Int32(-1) }
                return copyfile(sourcePath, destinationPath, state, flags)
            }
        }
        guard copyResult == 0 else {
            let copyError = errno
            if shouldCancel() {
                throw CancellationError()
            }
            throw POSIXError(POSIXErrorCode(rawValue: copyError) ?? .EIO)
        }
    }

    static func availableDestinationURL(
        for sourceURL: URL,
        in destinationFolderURL: URL,
        operation: FileTransferOperation,
        shouldCancel: @Sendable () -> Bool = { Task.isCancelled },
        alsoFree: (URL) -> [URL] = { _ in [] }
    ) throws -> URL {
        guard !shouldCancel() else { throw CancellationError() }
        let source = sourceURL.standardizedFileURL
        let destinationFolder = destinationFolderURL.standardizedFileURL
        let directDestination = destinationFolder.appendingPathComponent(
            source.lastPathComponent,
            isDirectory: source.hasDirectoryPath
        )
        func isFree(_ candidate: URL) throws -> Bool {
            try !destinationEntryExists(at: candidate) && alsoFree(candidate).allSatisfy { try !destinationEntryExists(at: $0) }
        }
        if try isFree(directDestination) {
            return directDestination
        }

        let pathExtension = source.pathExtension
        let baseName = source.deletingPathExtension().lastPathComponent
        let firstSuffix = operation == .copy ? " copy" : " 2"
        var suffix = firstSuffix
        var index = 2

        while true {
            guard !shouldCancel() else { throw CancellationError() }
            let filename = pathExtension.isEmpty
                ? baseName + suffix
                : baseName + suffix + "." + pathExtension
            let candidate = destinationFolder.appendingPathComponent(
                filename,
                isDirectory: source.hasDirectoryPath
            )
            if try isFree(candidate) {
                return candidate
            }
            suffix = operation == .copy ? " copy \(index)" : " \(index + 1)"
            index += 1
        }
    }

    // fileExists follows symlinks, but an exclusive rename treats even a
    // dangling symlink as an occupied directory entry.
    private static func destinationEntryExists(at url: URL) throws -> Bool {
        var info = stat()
        if lstat(url.path, &info) == 0 { return true }
        if errno == ENOENT { return false }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

private struct FileTransferItemOutcome: Sendable {
    var destinationURL: URL
    var failureMessage: String?
}

private final class FileCopyCancellationContext: @unchecked Sendable {
    let shouldCancel: @Sendable () -> Bool

    init(shouldCancel: @escaping @Sendable () -> Bool) {
        self.shouldCancel = shouldCancel
    }
}

/// 只在跨磁碟搬移時保留來源狀態。改寫子檔案不會改變父資料夾的時間。
private struct MoveSnapshot {
    private let info: stat
    private var children: [String: MoveSnapshot] = [:]

    init(at url: URL, shouldCancel: () -> Bool) throws {
        guard !shouldCancel() else { throw CancellationError() }
        var status = stat()
        guard lstat(url.path, &status) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        info = status
        switch status.st_mode & S_IFMT {
        case S_IFREG, S_IFLNK: break
        case S_IFDIR:
            for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                guard children[name] == nil else { throw POSIXError(.EEXIST) }
                children[name] = try MoveSnapshot(at: url.appendingPathComponent(name), shouldCancel: shouldCancel)
            }
        default: throw POSIXError(.ENOTSUP)
        }
    }

    func verify(source: URL, copy: URL, shouldCancel: () -> Bool) throws {
        guard !shouldCancel() else { throw CancellationError() }
        var target = stat()
        let type = info.st_mode & S_IFMT
        guard lstat(copy.path, &target) == 0, target.st_mode & S_IFMT == type,
              type == S_IFDIR || target.st_size == info.st_size else { throw POSIXError(.EIO) }
        for (name, child) in children {
            try child.verify(source: source.appendingPathComponent(name), copy: copy.appendingPathComponent(name),
                             shouldCancel: shouldCancel)
        }
        guard info.stillMatches(source.path) else { throw POSIXError(.ESTALE) }
    }

    /// 只移除已核對的項目。檢查後才加入的檔案會讓 rmdir 失敗，不能遞迴刪掉它。
    func removeVerifiedItems(at url: URL) throws {
        guard info.stillMatches(url.path) else { throw POSIXError(.ESTALE) }
        for (name, child) in children {
            try child.removeVerifiedItems(at: url.appendingPathComponent(name))
        }
        let result = info.st_mode & S_IFMT == S_IFDIR ? rmdir(url.path) : unlink(url.path)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
