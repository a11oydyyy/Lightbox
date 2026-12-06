import Foundation
import CoreServices
import Darwin
import OSLog

final class DirectoryChangeMonitor: @unchecked Sendable {
    private static let logger = Logger(subsystem: "io.github.a11oydyyy.Lightbox", category: "DirectoryMonitor")
    private let url: URL
    private let recursive: Bool
    private let openDirectory: @Sendable (URL) -> Int32
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "Lightbox.DirectoryChangeMonitor", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    /// 遞迴監看一律回報圖片與 XMP 變動；其餘檔案依畫廊設定。
    /// 此值須在 `start` 前設定。
    var includesOtherFiles = false

    init(url: URL, recursive: Bool = false, openDirectory: @escaping @Sendable (URL) -> Int32 = { open($0.path, O_EVTONLY) }) {
        self.url = url
        self.recursive = recursive
        self.openDirectory = openDirectory
    }

    deinit {
        stop()
    }

    func start(
        onInvalidated: @escaping @MainActor @Sendable () -> Void = {},
        onChange: @escaping @MainActor @Sendable () -> Void
    ) {
        let generation = stopCurrent()
        let invalidate: @Sendable (Bool) -> Void = { [weak self] refresh in
            Task { @MainActor in
                guard let self, self.isCurrent(generation) else { return }
                self.stop()
                onInvalidated()
                if refresh { onChange() }
            }
        }
        if recursive {
            startRecursive(generation: generation, invalidate: invalidate, onChange: onChange)
            return
        }

        let url = url
        let openDirectory = openDirectory
        let queue = queue
        let startedAt = Date().timeIntervalSince1970
        queue.async { [weak self] in
            guard self?.isCurrent(generation) == true else { return }
            // Opening a disconnected network directory can block in the kernel.
            // Do not retain the monitor or hold its lock during that operation.
            let descriptor = openDirectory(url)
            guard descriptor >= 0 else {
                Self.logger.error("monitor start failed path=\(url.path, privacy: .public) errno=\(errno)")
                invalidate(false)
                return
            }
            guard let self else { close(descriptor); return }
            let notify: @Sendable () -> Void = { [weak self] in
                Task { @MainActor in
                    guard self?.isCurrent(generation) == true else { return }
                    onChange()
                }
            }
            let source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: queue
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let events: DispatchSource.FileSystemEvent = self.lock.withLock {
                    guard self.generation == generation else { return [] }
                    return self.source?.data ?? []
                }
                guard !events.isEmpty else { return }
                Self.logger.info("monitor event path=\(url.path, privacy: .public)")
                if !events.intersection([.delete, .rename, .revoke]).isEmpty {
                    invalidate(true)
                } else {
                    notify()
                }
            }
            source.setCancelHandler { close(descriptor) }
            let accepted = self.lock.withLock {
                guard self.generation == generation else { return false }
                self.source = source
                return true
            }
            source.resume()
            guard accepted else { source.cancel(); return }
            self.startFileEvents(generation: generation, onChange: onChange)
            Self.logger.info("monitor started path=\(url.path, privacy: .public)")
            // Reconcile directory entries changed before attachment, without
            // turning every successful monitor start into an unsolicited reload.
            var info = stat()
            if fstat(descriptor, &info) == 0 {
                let modifiedAt = TimeInterval(info.st_mtimespec.tv_sec)
                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
                if modifiedAt >= startedAt { notify() }
            }
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        lock.withLock { self.generation == generation }
    }

    private final class CallbackBox: @unchecked Sendable {
        let action: @MainActor @Sendable () -> Void
        let invalidated: @MainActor @Sendable () -> Void
        let includesOtherFiles: Bool
        /// Set for the one-folder monitor: only changes to files directly inside it count.
        let directChildrenOf: String?
        private let lock = NSLock()
        /// File events carry sticky flags (a tag write on a file created a minute ago still says
        /// "created, modified"), so a file counts as rewritten only when its modification time is
        /// after the last time this monitor reported or started.
        private var watermark = Date().timeIntervalSince1970 - 0.5
        func contentChanged(atPath path: String) -> Bool {
            var info = stat()
            guard stat(path, &info) == 0 else { return false }
            let modified = TimeInterval(info.st_mtimespec.tv_sec) + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            return lock.withLock { modified >= watermark }
        }
        func reported() {
            lock.withLock { watermark = Date().timeIntervalSince1970 }
        }
        init(_ action: @escaping @MainActor @Sendable () -> Void,
             invalidated: @escaping @MainActor @Sendable () -> Void,
             includesOtherFiles: Bool,
             directChildrenOf: String? = nil) {
            self.action = action
            self.invalidated = invalidated
            self.includesOtherFiles = includesOtherFiles
            self.directChildrenOf = directChildrenOf
        }
    }

    private func startRecursive(generation: UInt64, invalidate: @escaping @Sendable (Bool) -> Void,
                                onChange: @escaping @MainActor @Sendable () -> Void) {
        let box = CallbackBox({ [weak self] in
            guard self?.isCurrent(generation) == true else { return }
            onChange()
        }, invalidated: { invalidate(true) }, includesOtherFiles: includesOtherFiles)
        guard let stream = makeStream(box: box, latency: 0.5, watchesRoot: true) else {
            invalidate(false)
            return
        }
        guard installStream(stream, generation: generation) else { return }
    }

    /// A directory's own write events do not cover a file rewritten in place (the folder's
    /// entries are unchanged), nor one still growing after it appeared. File events do.
    /// Added beside the directory source for the one-folder monitor; only content and
    /// entry changes count, never Finder tag or other metadata writes.
    private func startFileEvents(generation: UInt64, onChange: @escaping @MainActor @Sendable () -> Void) {
        let box = CallbackBox({ [weak self] in
            guard self?.isCurrent(generation) == true else { return }
            onChange()
        }, invalidated: {}, includesOtherFiles: includesOtherFiles,
        directChildrenOf: url.resolvingSymlinksInPath().standardizedFileURL.path)
        guard let stream = makeStream(box: box, latency: 0.25, watchesRoot: false) else { return }
        _ = installStream(stream, generation: generation)
    }

    /// Keeps `stream` unless the monitor was stopped or restarted meanwhile.
    private func installStream(_ stream: FSEventStreamRef, generation: UInt64) -> Bool {
        let accepted = lock.withLock { () -> Bool in
            guard self.generation == generation else { return false }
            self.stream = stream
            return true
        }
        if !accepted {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        return accepted
    }

    private func makeStream(box: CallbackBox, latency: CFTimeInterval, watchesRoot: Bool) -> FSEventStreamRef? {
        var context = FSEventStreamContext(version: 0,
            info: Unmanaged.passUnretained(box).toOpaque(),
            retain: { pointer in
                guard let pointer else { return nil }
                _ = Unmanaged<CallbackBox>.fromOpaque(pointer).retain()
                return pointer
            },
            release: { pointer in
                if let pointer { Unmanaged<CallbackBox>.fromOpaque(pointer).release() }
            }, copyDescription: nil)
        var flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        if watchesRoot { flags |= FSEventStreamCreateFlags(kFSEventStreamCreateFlagWatchRoot) }
        guard let stream = FSEventStreamCreate(nil, { _, info, count, paths, flags, _ in
            guard let info else { return }
            let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
            let changedPaths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
            let includesOtherFiles = box.includesOtherFiles
            let needsRefresh = (0..<count).contains { index in
                let flag = flags[index]
                if let folder = box.directChildrenOf {
                    return DirectoryChangeMonitor.fileEventChangesFolder(path: changedPaths[index], flags: flag, folder: folder,
                                                       includesOtherFiles: includesOtherFiles)
                        && box.contentChanged(atPath: changedPaths[index])
                }
                let rescanFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged)
                if flag & rescanFlags != 0 { return true }
                let directoryChanges = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed)
                if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 {
                    return flag & directoryChanges != 0
                }
                let url = URL(fileURLWithPath: changedPaths[index])
                // 隱藏的 XMP 仍影響 RAW 的調整標記與篩選結果。
                return url.pathExtension.lowercased() == "xmp"
                    || LocalImageSource.isListedFileURL(url, includesOtherFiles: includesOtherFiles)
            }
            guard needsRefresh else { return }
            if box.directChildrenOf != nil { box.reported() }
            let rootChanged = (0..<count).contains {
                flags[$0] & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
            }
            let action = rootChanged ? box.invalidated : box.action
            Task { @MainActor in action() }
        }, &context, [url.path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), latency, flags) else {
            return nil
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        return stream
    }

    /// Whether a file event inside a watched folder may mean its listing is out of date: a
    /// listed file (or XMP sidecar) directly in the folder. The flags only rule out events
    /// that carry no content or entry change at all; they are sticky, so the caller also
    /// checks the file's modification time (see `CallbackBox.contentChanged`).
    static func fileEventChangesFolder(path: String, flags: FSEventStreamEventFlags, folder: String,
                                       includesOtherFiles: Bool) -> Bool {
        let contentFlags = FSEventStreamEventFlags(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemModified)
        guard flags & contentFlags != 0,
              flags & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) == 0
        else { return false }
        let url = URL(fileURLWithPath: path)
        guard url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == folder else { return false }
        return url.pathExtension.lowercased() == "xmp"
            || LocalImageSource.isListedFileURL(url, includesOtherFiles: includesOtherFiles)
    }

    func stop() {
        _ = stopCurrent()
    }

    private func stopCurrent() -> UInt64 {
        let (generation, source, stream) = lock.withLock {
            self.generation &+= 1
            let previous = self.source
            self.source = nil
            let previousStream = self.stream
            self.stream = nil
            return (self.generation, previous, previousStream)
        }
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        if source != nil {
            Self.logger.info("monitor stopped path=\(self.url.path, privacy: .public)")
        }
        source?.cancel()
        return generation
    }
}
