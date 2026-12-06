import AppKit
import Foundation
import Testing
@testable import LightboxNative

// The pieces behind stable external writes: refresh spacing, settling of files
// still being written, in-place change detection, and thumbnails that never
// outlive the file they were made from.

// MARK: - Refresh spacing

@Test func refreshDebounceWaitsForQuietButNeverPastTheMaximum() {
    var debounce = RefreshDebounce()
    let start = ContinuousClock.now
    // A change on its own waits the quiet interval.
    #expect(debounce.delay(now: start) == .milliseconds(260))
    // A burst keeps extending it...
    #expect(debounce.delay(now: start.advanced(by: .milliseconds(600))) == .milliseconds(260))
    // ...until the first change has waited the maximum.
    #expect(debounce.delay(now: start.advanced(by: .milliseconds(900))) == .milliseconds(100))
    #expect(debounce.delay(now: start.advanced(by: .milliseconds(1_100))) == .zero)
    // After a refresh runs, the next change starts a new burst.
    debounce.fired()
    #expect(debounce.delay(now: start.advanced(by: .milliseconds(1_200))) == .milliseconds(260))
    // A settling file asks for at least its own delay.
    debounce.fired()
    #expect(debounce.delay(now: start.advanced(by: .seconds(3)), atLeast: .milliseconds(900)) == .milliseconds(900))
}

// MARK: - Settling

private func asset(_ name: String, modified: Date, size: Int64 = 1_000, loaded: Bool = true) -> LightboxAsset {
    LightboxAsset(originalName: name, width: loaded ? 320 : 0, height: loaded ? 240 : 0, tags: [],
                  sourceURL: URL(fileURLWithPath: "/tmp/settle/\(name)"), addedAt: modified,
                  contentModifiedAt: modified, fileSize: size, palette: MockPalette.imported[0], metadataLoaded: loaded)
}

@Test func filesStillBeingWrittenKeepTheirOldStateOrStayOut() {
    let now = Date()
    let old = now.addingTimeInterval(-30)
    let key: (LightboxAsset) -> String? = { $0.sourceURL?.path }
    let existing = [asset("settled.jpg", modified: old), asset("growing.jpg", modified: old, size: 1_000)]
    let snapshot = [
        asset("settled.jpg", modified: old),
        asset("growing.jpg", modified: now.addingTimeInterval(-0.2), size: 40_000), // overwritten a moment ago
        asset("incoming.jpg", modified: now.addingTimeInterval(-0.1), size: 500),   // appeared a moment ago
        asset("older.jpg", modified: now.addingTimeInterval(-5)),
    ]
    let result = ExternalWriteSettling.settle(snapshot: snapshot, existing: existing, now: now, key: key)
    #expect(result.assets.map(\.originalName) == ["settled.jpg", "growing.jpg", "older.jpg"])
    // The overwritten file stays as it was, not at its growing size.
    #expect(result.assets.first { $0.originalName == "growing.jpg" }?.fileSize == 1_000)
    // Look again once the newest of them has been quiet for the window.
    let recheck = try! #require(result.recheckAfter)
    #expect(recheck > 0.3 && recheck <= ExternalWriteSettling.window + 0.1)

    let quiet = ExternalWriteSettling.settle(snapshot: [asset("a.jpg", modified: old)], existing: [], now: now, key: key)
    #expect(quiet.assets.count == 1 && quiet.recheckAfter == nil)
}

// MARK: - Monitor: in-place writes

@MainActor
private final class ChangeCounter {
    var count = 0
}

@Test @MainActor func oneFolderMonitorSeesInPlaceWritesButNotTagsOrSubfolders() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxMonitorInPlace-\(UUID())")
    let child = folder.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appendingPathComponent("photo.jpg")
    let deep = child.appendingPathComponent("deep.jpg")
    try Data(repeating: 1, count: 2_000).write(to: photo)
    try Data(repeating: 1, count: 2_000).write(to: deep)
    // The files must be older than the monitor's start-up slack.
    try await Task.sleep(for: .milliseconds(1_200))

    let monitor = DirectoryChangeMonitor(url: folder)
    let counter = ChangeCounter()
    monitor.start { counter.count += 1 }
    defer { monitor.stop() }
    // Let the directory source attach, and absorb its start-up reconciliation.
    try await Task.sleep(for: .milliseconds(800))
    let baseline = counter.count

    // A Finder tag write (an extended attribute) is not a change to the listing.
    #expect(FinderTagStore.setColorTags(["Green"], for: photo))
    // Nor is a write to a file inside a subfolder.
    let handle = try FileHandle(forWritingTo: deep)
    try handle.write(contentsOf: Data(repeating: 2, count: 500))
    try handle.close()
    try await Task.sleep(for: .milliseconds(1_000))
    #expect(counter.count == baseline, "metadata or subfolder writes counted as changes")

    // Rewriting a file in place leaves the folder's entries as they were; it still counts.
    let rewriter = try FileHandle(forWritingTo: photo)
    try rewriter.truncate(atOffset: 0)
    try rewriter.write(contentsOf: Data(repeating: 3, count: 3_000))
    try rewriter.close()
    await waitWhile(timeout: .seconds(5)) { counter.count == baseline }
    #expect(counter.count > baseline, "an in-place overwrite was not reported")
}

@Test func fileEventsCountOnlyListedContentChangesDirectlyInsideTheFolder() {
    let folder = "/private/tmp/shoot"
    let modified = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemModified)
    let tagOnly = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemXattrMod)
    let directory = FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemCreated)
    func counts(_ path: String, _ flags: FSEventStreamEventFlags, others: Bool = false) -> Bool {
        DirectoryChangeMonitor.fileEventChangesFolder(path: path, flags: flags, folder: folder, includesOtherFiles: others)
    }
    #expect(counts("\(folder)/a.jpg", modified))
    #expect(counts("\(folder)/a.xmp", modified))
    #expect(!counts("\(folder)/a.jpg", tagOnly))
    #expect(!counts("\(folder)/sub/a.jpg", modified))
    #expect(!counts("\(folder)/notes.txt", modified))
    #expect(counts("\(folder)/notes.txt", modified, others: true))
    #expect(!counts("\(folder)/sub", directory))
}

// MARK: - Thumbnails and half-written files

private final class SignatureSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var calls = 0
    func next(_ url: URL) -> FileContentSignature? {
        // The file grows between the signature read before a decode and the one after it.
        let call = lock.withLock { () -> Int in calls += 1; return calls }
        return FileContentSignature(modificationTime: Date().timeIntervalSince1970 + Double(call), fileSize: 100 * Int64(call))
    }
}

@Test @MainActor func aThumbnailDecodedFromAFileThatChangedDuringTheDecodeIsNotWrittenToDisk() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxHalfWritten-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let diskFolder = folder.appendingPathComponent("thumbs")
    let photo = folder.appendingPathComponent("growing.jpg")
    try ExternalWriteFixtures.jpeg(color: .init(r: 200, g: 60, b: 30), noiseSeed: 1).write(to: photo)

    func entries() -> Int { (try? FileManager.default.contentsOfDirectory(atPath: diskFolder.path).count) ?? 0 }
    func decode(signature: @escaping @Sendable (URL) -> FileContentSignature?) async -> Bool {
        let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: diskFolder), memoryProfile: .init(), fileSignature: signature)
        var done = false
        var shown = false
        cache.image(for: photo, quality: .thumbnailBalanced) { image in shown = image != nil; done = true }
        await waitWhile { !done }
        cache.waitForPendingDiskWrites()
        return shown
    }
    // Changing signature: the picture is shown, but not kept.
    let sequence = SignatureSequence()
    #expect(await decode(signature: { sequence.next($0) }))
    #expect(entries() == 0, "a picture decoded while the file was changing was written to the disk cache")
    // A steady file is kept.
    let steady = FileContentSignature(modificationTime: Date().timeIntervalSince1970, fileSize: 6)
    #expect(await decode(signature: { _ in steady }))
    #expect(entries() == 1)
}

@Test @MainActor func aHalfWrittenFileNeverLeavesABrokenThumbnailBehind() async throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxTruncated-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let cache = ImageCache(diskCache: ThumbnailDiskCache(folder: folder.appendingPathComponent("thumbs")), memoryProfile: .init())
    let photo = folder.appendingPathComponent("shot.jpg")
    let color = ExternalWriteFixtures.RGB(r: 20, g: 180, b: 90)
    let full = ExternalWriteFixtures.jpeg(color: color, noiseSeed: 9)

    func thumbnail() async -> NSImage? {
        let signature = FileContentSignature(url: photo)
        var done = false
        var result: NSImage?
        cache.image(for: photo, quality: .thumbnailBalanced, knownFileSignature: signature) { image in result = image; done = true }
        await waitWhile { !done }
        return result
    }
    // Only a few bytes so far: no thumbnail, and nothing remembered about that.
    try full.prefix(20).write(to: photo)
    #expect(await thumbnail() == nil)
    // Part of the picture: whatever it shows belongs to that version of the file.
    try await Task.sleep(for: .milliseconds(20))
    try full.prefix(full.count / 2).write(to: photo)
    _ = await thumbnail()
    // The finished file shows all of it.
    try await Task.sleep(for: .milliseconds(20))
    try full.write(to: photo)
    let finished = try #require(await thumbnail())
    let bottom = try #require(ExternalWriteFixtures.bottomColor(of: finished))
    #expect(ExternalWriteFixtures.distance(bottom, .init(r: 255 - color.r, g: 255 - color.g, b: 255 - color.b)) <= 24,
            "the finished file still shows a partial picture")
}
