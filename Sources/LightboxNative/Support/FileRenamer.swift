import Darwin
import Foundation

/// A file and the name it should have, in the same folder.
struct FileRenameItem: Equatable, Sendable {
    var url: URL
    var newName: String

    var changesName: Bool { newName != url.lastPathComponent }
    var target: URL { url.deletingLastPathComponent().appendingPathComponent(newName) }
}

/// A rename that happened.
struct FileRenameMove: Equatable, Sendable {
    var from: URL
    var to: URL
}

/// A renamed folder: where anything inside it now is.
struct FolderRenameMove: Equatable, Sendable {
    var from: URL
    var to: URL

    /// `url` under its new path, or nil when it is not the folder or inside it.
    func moved(_ url: URL) -> URL? {
        let fromPath = from.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == fromPath { return to.standardizedFileURL }
        guard path.hasPrefix(fromPath + "/") else { return nil }
        let rest = String(path.dropFirst(fromPath.count + 1))
        return to.standardizedFileURL.appendingPathComponent(rest, isDirectory: url.hasDirectoryPath)
    }

    /// A path string under its new path, as `moved(_:)`.
    func moved(path: String) -> String? {
        moved(URL(fileURLWithPath: path))?.path
    }
}

/// Why a rename cannot go ahead. The names are the new names involved.
enum FileRenameIssue: Error, Equatable, Sendable {
    case empty
    case invalidCharacter
    case leadingDot
    case tooLong
    case duplicate(String)
    case exists(String)
    case failed(String)
}

/// How a batch rename builds the new names. Extensions are always kept.
enum BatchRenameRule: Equatable, Sendable {
    case replace(find: String, with: String)
    case add(text: String, atEnd: Bool)
    /// `name` then a number from `start`, zero-padded to the widest number.
    case format(name: String, start: Int)
}

/// Renames files in place without ever replacing another file. A batch is
/// all or nothing: a failure part-way puts back the renames already done.
enum FileRenamer {
    // MARK: Names

    static func names(for names: [String], rule: BatchRenameRule) -> [String] {
        switch rule {
        case .replace("", _), .add("", _): return names
        default: break
        }
        let width: Int
        if case .format(_, let start) = rule {
            // 起始值可達 Int.max，預覽下一張時仍須能表示完整編號。
            width = String(Int128(start) + Int128(max(0, names.count - 1))).count
        } else { width = 0 }
        return names.enumerated().map { index, name in
            let (base, ext) = split(name)
            let newBase: String
            switch rule {
            case .replace(let find, let replacement):
                newBase = base.replacingOccurrences(of: find, with: replacement)
            case .add(let text, let atEnd):
                newBase = atEnd ? base + text : text + base
            case .format(let prefix, let start):
                let number = String(Int128(start) + Int128(index))
                let padded = String(repeating: "0", count: max(0, width - number.count)) + number
                newBase = prefix.isEmpty ? padded : "\(prefix) \(padded)"
            }
            return ext.isEmpty ? newBase : "\(newBase).\(ext)"
        }
    }

    /// The name before its extension, and the extension (empty when none).
    static func split(_ name: String) -> (base: String, ext: String) {
        let ext = (name as NSString).pathExtension
        guard !ext.isEmpty else { return (name, "") }
        return ((name as NSString).deletingPathExtension, ext)
    }

    // MARK: Checks

    /// Checks names alone, without the disk: shape, length and clashes
    /// within the batch. Clashes with other files are found when renaming.
    static func issue(in items: [FileRenameItem]) -> FileRenameIssue? {
        var seen = Set<String>()
        for item in items {
            if let issue = issue(inName: item.newName) { return issue }
            guard seen.insert(key(item.target)).inserted else { return .duplicate(item.newName) }
        }
        return nil
    }

    static func issue(inName name: String) -> FileRenameIssue? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if name.utf8.contains(0) || name.contains("/") || name.contains(":") { return .invalidCharacter }
        if name.hasPrefix(".") { return .leadingDot }
        if name.utf8.count > Int(NAME_MAX) { return .tooLong }
        return nil
    }

    /// File systems on the Mac usually ignore case and Unicode composition.
    private static func key(_ url: URL) -> String {
        url.standardizedFileURL.path.precomposedStringWithCanonicalMapping.lowercased()
    }

    // MARK: Renaming

    /// Renames the items whose names change, and the `.xmp` sidecars of RAW
    /// files with them (`RawSidecar`). Blocks on file I/O; call off the main
    /// thread.
    static func perform(_ items: [FileRenameItem], includingSidecars: Bool = true) -> Result<[FileRenameMove], FileRenameIssue> {
        if let issue = issue(in: items) { return .failure(issue) }
        let expanded = includingSidecars ? RawSidecar.addingSidecars(to: items) : items
        if expanded.count != items.count, let issue = issue(in: expanded) { return .failure(issue) }
        let moves = expanded.filter(\.changesName)
            .map { FileRenameMove(from: $0.url.standardizedFileURL, to: $0.target.standardizedFileURL) }
        guard !moves.isEmpty else { return .success([]) }

        // A name that another file in the batch is giving up, or a change of
        // case only, goes through a temporary name first.
        let sourceKeys = Set(moves.map { key($0.from) })
        var done: [FileRenameMove] = []
        var pending: [(current: URL, move: FileRenameMove)] = []
        // Marked in use, so a stale-item sweep never mistakes them for crash leftovers.
        var inUse: [URL] = []
        defer { inUse.forEach(StaleTemporaryItems.unregisterInUse) }
        for (index, move) in moves.enumerated() {
            guard sourceKeys.contains(key(move.to)) else {
                pending.append((move.from, move))
                continue
            }
            let temporary = move.from.deletingLastPathComponent()
                .appendingPathComponent(StaleTemporaryItems.renameTemporaryName(
                    index: index, original: move.from.lastPathComponent))
            StaleTemporaryItems.registerInUse(temporary)
            inUse.append(temporary)
            if let error = rename(move.from, to: temporary) {
                rollBack(done)
                return .failure(issue(for: error, name: move.to.lastPathComponent))
            }
            done.append(FileRenameMove(from: move.from, to: temporary))
            pending.append((temporary, move))
        }
        for (current, move) in pending {
            if let error = rename(current, to: move.to) {
                rollBack(done)
                return .failure(issue(for: error, name: move.to.lastPathComponent))
            }
            done.append(FileRenameMove(from: current, to: move.to))
        }
        return .success(moves)
    }

    // MARK: Folders

    /// Creates `name` in `parent`; never reuses an existing item. Blocks on
    /// file I/O; call off the main thread.
    static func createFolder(named name: String, in parent: URL) -> Result<URL, FileRenameIssue> {
        if let issue = issue(inName: name) { return .failure(issue) }
        let url = parent.appendingPathComponent(name, isDirectory: true).standardizedFileURL
        let result = url.withUnsafeFileSystemRepresentation { mkdir($0, 0o777) }
        guard result == 0 else { return .failure(issue(for: errno, name: name)) }
        return .success(url)
    }

    /// Removes a folder this app created, only while it is still empty: the
    /// undo of New Folder. Anything put inside keeps it on disk.
    enum FolderRemoval: Equatable {
        case removed, notEmpty, failed(Int32)
    }

    static func removeEmptyFolder(_ url: URL) -> FolderRemoval {
        url.withUnsafeFileSystemRepresentation { path in
            guard rmdir(path) != 0 else { return .removed }
            let code = errno
            return code == ENOTEMPTY || code == EEXIST ? .notEmpty : .failed(code)
        }
    }

    /// 批次改名回報的是目標檔名；多個資料夾有同名檔時不猜來源。
    static func failedSource(for issue: FileRenameIssue, in items: [FileRenameItem]) -> URL? {
        if items.count == 1 { return items.first?.url }
        switch issue {
        case .exists(let name), .failed(let name), .duplicate(let name):
            let matches = items.filter { $0.newName == name }
            return matches.count == 1 ? matches.first?.url : nil
        default: return nil
        }
    }

    /// The renames that put `moves` back.
    static func reversal(of moves: [FileRenameMove]) -> [FileRenameItem] {
        moves.map { FileRenameItem(url: $0.to, newName: $0.from.lastPathComponent) }
    }

    /// Never replaces an existing file.
    private static func rename(_ source: URL, to target: URL) -> Int32? {
        let error = ExclusiveRename.rename(source, to: target)
        return error == 0 ? nil : error
    }

    private static func rollBack(_ done: [FileRenameMove]) {
        for move in done.reversed() {
            _ = rename(move.to, to: move.from)
        }
    }

    private static func issue(for error: Int32, name: String) -> FileRenameIssue {
        error == EEXIST ? .exists(name) : .failed(name)
    }
}
