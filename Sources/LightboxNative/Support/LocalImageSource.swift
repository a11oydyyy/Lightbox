import Darwin
import Foundation
import OSLog

enum LocalFolderSnapshotUnavailableReason: String, Equatable, Sendable {
    case accessDenied
    case cancelled
    case readFailed
    case sourceUnavailable
}

struct FolderImageSummary: Equatable, Sendable {
    var imageCount: Int
    var coverURL: URL?
}

enum LocalFolderSnapshotAvailability: Equatable, Sendable {
    case available
    case unavailable(LocalFolderSnapshotUnavailableReason)
}

struct LocalFolderSnapshot: Sendable {
    var availability: LocalFolderSnapshotAvailability
    var entryCount: Int
    var folders: [LibraryFolderEntry]
    var assets: [LightboxAsset]
    var directoryReadSeconds: TimeInterval
    var classificationSeconds: TimeInterval
    var metadataProbeSeconds: TimeInterval
    var sortSeconds: TimeInterval
    /// Names of `.lightbox-*` temporary items seen by the directory read.
    var temporaryNames: [String] = []
}

struct SystemTrashSnapshot: Sendable {
    var assets: [LightboxAsset]
    var inaccessibleFolders: [URL]
}

enum LocalImageSource {
    private static let logger = Logger(subsystem: "io.github.a11oydyyy.Lightbox", category: "DirectoryScan")
    private static let pendingMetadataSize = CGSize(width: 1, height: 1)
    private static let folderSnapshotResourceKeys: [URLResourceKey] = [
        .isDirectoryKey,
        .addedToDirectoryDateKey,
        .creationDateKey,
        .contentModificationDateKey,
        .fileSizeKey
    ]

    static func isSupportedImageURL(_ url: URL) -> Bool {
        LightboxAsset.imageExtensions.contains(url.pathExtension.lowercased())
    }

    /// Whether a regular file is listed: images always, other files only
    /// when the gallery shows them.
    static func isListedFileURL(_ url: URL, includesOtherFiles: Bool) -> Bool {
        includesOtherFiles || isSupportedImageURL(url)
    }

    static func folderAvailability(in folder: URL) -> LocalFolderSnapshotAvailability {
        guard !Task.isCancelled else { return .unavailable(.cancelled) }
        guard let directory = opendir(folder.standardizedFileURL.path) else {
            return .unavailable(unavailableReason(forPOSIXError: errno))
        }
        closedir(directory)
        return .available
    }

    static func loadSystemTrashAssets(in folders: [URL]) -> [LightboxAsset] {
        loadSystemTrashSnapshot(in: folders).assets
    }

    static func loadSystemTrashSnapshot(in folders: [URL]) -> SystemTrashSnapshot {
        var inaccessibleFolders: [URL] = []
        let assets = folders.flatMap { folder in
            let entries = directoryChildrenResult(
                in: folder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
            let imageURLs = entries.urls.filter(isSupportedImageURL)
            let imageNames = imageURLs
                .prefix(8)
                .map(\.lastPathComponent)
                .joined(separator: ",")
            let folderAssets = imageURLs.enumerated().map { index, url in
                let fallbackSize = MockLibrary.importFallbackSizes[index % MockLibrary.importFallbackSizes.count]
                let size = ImageProbe.dimensions(for: url) ?? fallbackSize
                let values = try? url.resourceValues(forKeys: Set(folderSnapshotResourceKeys))
                let addedAt = addedDate(from: values) ?? .distantPast
                return LightboxAsset(
                    originalName: url.lastPathComponent,
                    width: size.width,
                    height: size.height,
                    tags: FinderTagStore.colorTags(for: url),
                    sourceURL: url,
                    addedAt: addedAt,
                    contentModifiedAt: values?.contentModificationDate,
                    fileSize: fileSize(from: values),
                    palette: MockPalette.imported[index % MockPalette.imported.count],
                    deletedAt: addedAt,
                    metadataLoaded: true
                )
            }
            if entries.accessDenied {
                inaccessibleFolders.append(folder)
            }
            logger.info("system-trash folder scanned path=\(folder.path, privacy: .public) entries=\(entries.urls.count) assets=\(folderAssets.count) denied=\(entries.accessDenied) images=\(imageNames, privacy: .public)")
            return folderAssets
        }
        .sorted(by: sortByAddedDate)

        return SystemTrashSnapshot(assets: assets, inaccessibleFolders: inaccessibleFolders)
    }

    static func searchFolders(
        in folder: URL,
        sourceID: LibrarySource.ID,
        rootURL: URL,
        query: LightboxSearchQuery,
        recursive: Bool,
        showsHiddenItems: Bool = false,
        maxResults: Int = 300,
        maxVisited: Int = 20_000
    ) -> LightboxSearchScanResult {
        let startedAt = Date()
        var folders: [LibraryFolderEntry] = []
        folders.reserveCapacity(min(maxResults, 64))
        var visitedCount = 0
        var limitReached = false
        var directoryReadFailed = false

        func visit(_ url: URL) {
            guard !Task.isCancelled else { return }
            visitedCount += 1
            if visitedCount > maxVisited {
                limitReached = true
                return
            }

            guard query.mayMatchFolderName(url.lastPathComponent) else {
                return
            }

            let folder = LibraryFolderEntry(
                sourceID: sourceID,
                url: url.standardizedFileURL,
                rootURL: rootURL.standardizedFileURL,
                tags: []
            )
            if folders.count < maxResults {
                folders.append(folder)
                return
            }

            limitReached = true
        }

        func directoryEntries(in folder: URL) -> [POSIXDirectoryEntry] {
            let result = searchDirectoryEntries(in: folder, showsHiddenItems: showsHiddenItems)
            if result.availability != .available {
                directoryReadFailed = true
            }
            return result.urls
        }

        func isDirectory(_ entry: POSIXDirectoryEntry) -> Bool {
            if let isDirectory = entry.isDirectory {
                return isDirectory
            }
            let values = try? entry.url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                return false
            }
            return values?.isDirectory == true
        }

        if recursive {
            var stack = [folder.standardizedFileURL]
            while let directory = stack.popLast() {
                guard !Task.isCancelled, !limitReached else { break }
                for entry in directoryEntries(in: directory) {
                    guard !Task.isCancelled, !limitReached else { break }
                    guard isDirectory(entry) else { continue }
                    visit(entry.url)
                    stack.append(entry.url)
                }
            }
        } else {
            for entry in directoryEntries(in: folder) {
                guard isDirectory(entry) else { continue }
                visit(entry.url)
            }
        }

        guard !Task.isCancelled else {
            return LightboxSearchScanResult(assets: [], folders: [], visitedCount: visitedCount, limitReached: true)
        }
        let sortedFolders = sortedSearchFolders(folders)
        let resultsIncomplete = limitReached || directoryReadFailed
        logger.info("folder-search complete path=\(folder.path, privacy: .public) recursive=\(recursive) visited=\(visitedCount) folders=\(sortedFolders.count) limit=\(resultsIncomplete) seconds=\(Date().timeIntervalSince(startedAt), format: .fixed(precision: 2))s")
        return LightboxSearchScanResult(
            assets: [],
            folders: sortedFolders,
            visitedCount: visitedCount,
            limitReached: resultsIncomplete
        )
    }

    static func loadFolderSnapshot(
        in folder: URL,
        sourceID: LibrarySource.ID,
        rootURL: URL,
        probeMetadata: Bool = true,
        probeFolderTags: Bool = true,
        initialMetadataLimit: Int = 0,
        showsHiddenItems: Bool = false,
        includesOtherFiles: Bool = false,
        cachedDimensions: [String: StoredImageDimensions] = [:]
    ) -> LocalFolderSnapshot {
        let readStartedAt = Date()
        let posixResult = posixDirectoryEntries(
            in: folder.standardizedFileURL,
            options: showsHiddenItems ? [] : [.skipsHiddenFiles]
        )
        var entries = visibleDirectoryEntries(posixResult.urls, showsHiddenItems: showsHiddenItems)
        var availability = posixResult.availability
        if case .unavailable(.cancelled) = availability {
            let directoryReadSeconds = Date().timeIntervalSince(readStartedAt)
            return LocalFolderSnapshot(
                availability: availability,
                entryCount: entries.count,
                folders: [],
                assets: [],
                directoryReadSeconds: directoryReadSeconds,
                classificationSeconds: 0,
                metadataProbeSeconds: 0,
                sortSeconds: 0
            )
        }
        if case .unavailable = availability {
            let fallbackResult = directoryChildrenResult(
                in: folder,
                includingPropertiesForKeys: [],
                options: showsHiddenItems ? [] : [.skipsHiddenFiles]
            )
            entries = fallbackResult.urls.map {
                POSIXDirectoryEntry(url: $0, isDirectory: nil, isRegularFile: nil)
            }
            entries = visibleDirectoryEntries(entries, showsHiddenItems: showsHiddenItems)
            availability = fallbackResult.availability
        }
        let directoryReadSeconds = Date().timeIntervalSince(readStartedAt)
        guard availability == .available else {
            return LocalFolderSnapshot(
                availability: availability,
                entryCount: entries.count,
                folders: [],
                assets: [],
                directoryReadSeconds: directoryReadSeconds,
                classificationSeconds: 0,
                metadataProbeSeconds: 0,
                sortSeconds: 0
            )
        }
        let classificationKeys = Set(folderSnapshotClassificationKeys(probeMetadata: probeMetadata))

        var folders: [LibraryFolderEntry] = []
        var assets: [LightboxAsset] = []
        folders.reserveCapacity(min(entries.count, 64))
        assets.reserveCapacity(entries.count)

        let classifyStartedAt = Date()
        for entry in entries {
            guard !Task.isCancelled else { break }
            let url = entry.url
            let values = try? url.resourceValues(forKeys: classificationKeys)
            if entry.isDirectory ?? (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                // Apps, Photos libraries and other packages are files to the
                // user, as in Finder: never opened, summarized or tag-read as
                // folders (a Photos library also asks for Photos access).
                if isPackageURL(url) { continue }
                folders.append(LibraryFolderEntry(
                    sourceID: sourceID,
                    url: url.standardizedFileURL,
                    rootURL: rootURL.standardizedFileURL,
                    tags: probeFolderTags ? FinderTagStore.colorTags(for: url) : []
                ))
                continue
            }

            let isImage = isSupportedImageURL(url)
            guard isImage || includesOtherFiles else {
                continue
            }
            if let isRegularFile = entry.isRegularFile, !isRegularFile {
                continue
            }

            let index = assets.count
            let fallbackSize = MockLibrary.importFallbackSizes[index % MockLibrary.importFallbackSizes.count]
            let bytes = fileSize(from: values)
            let size: CGSize
            let metadataLoaded: Bool
            if !isImage {
                // Other files are square tiles; nothing to probe.
                size = Self.pendingMetadataSize
                metadataLoaded = true
            } else if probeMetadata {
                size = ImageProbe.dimensions(for: url) ?? fallbackSize
                metadataLoaded = true
            } else if !cachedDimensions.isEmpty, let cached = cachedDimensions[url.standardizedFileURL.path],
                      let listed = FileContentSignature(modificationTime: values?.contentModificationDate?.timeIntervalSince1970,
                                                        fileSize: bytes),
                      cached.signature.matchesStoredMetadata(listed) {
                size = CGSize(width: cached.width, height: cached.height)
                metadataLoaded = true
            } else {
                size = Self.pendingMetadataSize
                metadataLoaded = false
            }
            let addedAt = addedDate(from: values) ?? .distantPast
            assets.append(LightboxAsset(
                originalName: url.lastPathComponent,
                width: size.width,
                height: size.height,
                tags: probeMetadata ? FinderTagStore.colorTags(for: url) : [],
                sourceURL: url,
                addedAt: addedAt,
                contentModifiedAt: values?.contentModificationDate,
                fileSize: bytes,
                palette: MockPalette.imported[index % MockPalette.imported.count],
                metadataLoaded: metadataLoaded
            ))
        }
        let classificationSeconds = Date().timeIntervalSince(classifyStartedAt)

        if Task.isCancelled {
            return LocalFolderSnapshot(
                availability: .unavailable(.cancelled),
                entryCount: entries.count,
                folders: [],
                assets: [],
                directoryReadSeconds: directoryReadSeconds,
                classificationSeconds: classificationSeconds,
                metadataProbeSeconds: 0,
                sortSeconds: 0
            )
        }

        let sortStartedAt = Date()
        let sortedFolders = folders.sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        var sortedAssets = assets.sorted(by: sortByAddedDate)
        let sortSeconds = Date().timeIntervalSince(sortStartedAt)

        let metadataProbeStartedAt = Date()
        var metadataProbeCount = 0
        if !probeMetadata, initialMetadataLimit > 0 {
            for index in sortedAssets.indices {
                guard !Task.isCancelled else { break }
                guard metadataProbeCount < initialMetadataLimit else { break }
                guard !sortedAssets[index].metadataLoaded else { continue }
                guard let url = sortedAssets[index].sourceURL else {
                    continue
                }
                metadataProbeCount += 1
                guard
                      let size = ImageProbe.dimensions(for: url)
                else {
                    continue
                }
                guard !Task.isCancelled else { break }
                sortedAssets[index].width = size.width
                sortedAssets[index].height = size.height
                sortedAssets[index].metadataLoaded = true
            }
        }
        let metadataProbeSeconds = Date().timeIntervalSince(metadataProbeStartedAt)
        if Task.isCancelled {
            return LocalFolderSnapshot(
                availability: .unavailable(.cancelled),
                entryCount: entries.count,
                folders: [],
                assets: [],
                directoryReadSeconds: directoryReadSeconds,
                classificationSeconds: classificationSeconds,
                metadataProbeSeconds: metadataProbeSeconds,
                sortSeconds: sortSeconds
            )
        }

        logger.info("folder-scan complete path=\(folder.path, privacy: .public) probe=\(probeMetadata) cachedDimensions=\(cachedDimensions.count) initialProbe=\(metadataProbeCount)/\(initialMetadataLimit) entries=\(entries.count) folders=\(sortedFolders.count) assets=\(sortedAssets.count) read=\(directoryReadSeconds, format: .fixed(precision: 2))s classify=\(classificationSeconds, format: .fixed(precision: 2))s metadataProbe=\(metadataProbeSeconds, format: .fixed(precision: 2))s sort=\(sortSeconds, format: .fixed(precision: 2))s")

        return LocalFolderSnapshot(
            availability: .available,
            entryCount: entries.count,
            folders: sortedFolders,
            assets: sortedAssets,
            directoryReadSeconds: directoryReadSeconds,
            classificationSeconds: classificationSeconds,
            metadataProbeSeconds: metadataProbeSeconds,
            sortSeconds: sortSeconds,
            temporaryNames: posixResult.temporaryNames
        )
    }

    /// Traverse a large library with bounded directory I/O. Each child is a structured
    /// task, so cancellation reaches its existing per-entry checks; no worker survives
    /// the scan. Image decoding and Finder xattrs remain outside enumeration.
    static func scanRecursiveAssets(
        in folder: URL,
        sourceID: LibrarySource.ID,
        rootURL: URL,
        showsHiddenItems: Bool = false,
        includesOtherFiles: Bool = false,
        concurrentDirectoryLimit: Int = 4,
        onProgress: (@Sendable (LightboxSearchScanResult) -> Void)? = nil
    ) async -> LightboxSearchScanResult {
        let startedAt = Date()
        var result = LightboxSearchScanResult(assets: [], folders: [], visitedCount: 0, limitReached: false)
        let progress = onProgress.map { RecursiveScanProgress(onProgress: $0) }
        let concurrency = min(4, max(1, concurrentDirectoryLimit))

        await withTaskGroup(of: LightboxSearchScanResult.self) { group in
            var pending = [folder.standardizedFileURL]
            var running = 0

            func enqueue(_ directory: URL) {
                group.addTask(priority: .utility) {
                    let child = searchAssets(
                        in: directory, sourceID: sourceID, rootURL: rootURL,
                        query: .parse(""), recursive: false, showsHiddenItems: showsHiddenItems,
                        includesOtherFiles: includesOtherFiles, skipsPackages: true, maxResults: .max, maxFolderResults: .max, maxVisited: .max,
                        loadsFinderTags: false,
                        onProgress: { progress?.update(directory: directory, snapshot: $0) }
                    )
                    progress?.update(directory: directory, snapshot: child)
                    return child
                }
            }

            while !Task.isCancelled {
                while running < concurrency, let directory = pending.popLast() {
                    enqueue(directory)
                    running += 1
                }
                guard running > 0, let child = await group.next() else { break }
                running -= 1
                guard !Task.isCancelled else { break }
                result.assets.append(contentsOf: child.assets)
                result.folders.append(contentsOf: child.folders)
                result.visitedCount += child.visitedCount
                result.limitReached = result.limitReached || child.limitReached
                // Descend promptly instead of visiting every top-level folder before
                // reaching images in a deep tree. Keep the pending queue small too.
                pending.append(contentsOf: child.folders.reversed().map(\.url))
            }
            group.cancelAll()
        }

        guard !Task.isCancelled else {
            return LightboxSearchScanResult(assets: [], visitedCount: result.visitedCount, limitReached: true)
        }
        logger.info("recursive scan complete directories=\(result.folders.count) images=\(result.assets.count) visited=\(result.visitedCount) workers=\(concurrency) incomplete=\(result.limitReached) seconds=\(Date().timeIntervalSince(startedAt), format: .fixed(precision: 2))s")
        return result
    }

    static func searchAssets(
        in folder: URL,
        sourceID: LibrarySource.ID,
        rootURL: URL,
        query: LightboxSearchQuery,
        recursive: Bool,
        showsHiddenItems: Bool = false,
        includesOtherFiles: Bool = false,
        collectsFolders: Bool = true,
        probeDimensions: Bool = false,
        skipsPackages: Bool = false,
        maxResults: Int = 2_000,
        maxFolderResults: Int = 300,
        maxVisited: Int = 20_000,
        dimensionCache: RecursiveImageDimensionCache = .shared,
        dimensionResolver: (URL) -> CGSize? = { ImageProbe.dimensions(for: $0) },
        loadsFinderTags: Bool = true,
        onProgress: ((LightboxSearchScanResult) -> Void)? = nil
    ) -> LightboxSearchScanResult {
        let startedAt = Date()

        var assets: [LightboxAsset] = []
        assets.reserveCapacity(min(maxResults, 256))
        var folders: [LibraryFolderEntry] = []
        folders.reserveCapacity(min(maxFolderResults, 64))
        var visitedCount = 0
        var traversalLimitReached = false
        var resultLimitReached = false
        var lastProgressAt: Date?
        var publishedVisitedCount = 0

        func publishProgressIfNeeded() {
            guard let onProgress, !Task.isCancelled,
                  visitedCount > publishedVisitedCount else { return }
            let now = Date()
            if let lastProgressAt, now.timeIntervalSince(lastProgressAt) < 0.5 { return }
            if lastProgressAt == nil, assets.isEmpty, now.timeIntervalSince(startedAt) < 0.5 { return }
            lastProgressAt = now
            publishedVisitedCount = visitedCount
            onProgress(LightboxSearchScanResult(
                assets: assets, folders: folders,
                visitedCount: visitedCount, limitReached: resultLimitReached
            ))
        }

        func directoryEntries(in folder: URL) -> [POSIXDirectoryEntry] {
            let result = searchDirectoryEntries(in: folder, showsHiddenItems: showsHiddenItems)
            if result.availability != .available {
                resultLimitReached = true
            }
            return result.urls
        }

        func isDirectory(_ entry: POSIXDirectoryEntry) -> Bool {
            if let isDirectory = entry.isDirectory {
                return isDirectory
            }
            let values = try? entry.url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                return false
            }
            return values?.isDirectory == true
        }

        func visit(_ entry: POSIXDirectoryEntry, knownIsDirectory: Bool? = nil) -> Bool {
            guard !Task.isCancelled else { return true }
            let url = entry.url
            visitedCount += 1
            defer { publishProgressIfNeeded() }
            if visitedCount > maxVisited {
                traversalLimitReached = true
                resultLimitReached = true
                return true
            }

            let mayMatchFolder = collectsFolders && query.mayMatchFolderName(url.lastPathComponent)
            let isImage = isSupportedImageURL(url)
            let mayMatchAsset = (isImage || includesOtherFiles) && query.mayMatchAssetName(url.lastPathComponent)
            guard mayMatchFolder || mayMatchAsset else {
                return false
            }

            let entryIsDirectory = knownIsDirectory ?? isDirectory(entry)
            if entryIsDirectory {
                guard mayMatchFolder else { return false }
                if !recursive, skipsPackages,
                   (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return false }
                let folder = LibraryFolderEntry(
                    sourceID: sourceID,
                    url: url.standardizedFileURL,
                    rootURL: rootURL.standardizedFileURL,
                    tags: []
                )
                if folders.count < maxFolderResults {
                    folders.append(folder)
                } else {
                    resultLimitReached = true
                }
                return false
            }

            guard mayMatchAsset else { return false }
            if let isRegularFile = entry.isRegularFile {
                if !isRegularFile { return false }
            } else {
                let kind = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard kind?.isSymbolicLink != true, kind?.isRegularFile == true else { return false }
            }

            let fallbackSize = (recursive || !loadsFinderTags) && !probeDimensions
                ? pendingMetadataSize
                : MockLibrary.importFallbackSizes[assets.count % MockLibrary.importFallbackSizes.count]
            let dimensions = probeDimensions && isImage ? autoreleasepool {
                recursive
                    ? dimensionCache.dimensions(for: url, resolver: dimensionResolver)
                    : dimensionResolver(url)
            } : nil
            guard !Task.isCancelled else { return true }
            let values = try? url.resourceValues(forKeys: [
                .addedToDirectoryDateKey,
                .creationDateKey,
                .contentModificationDateKey,
                .fileSizeKey
            ])
            guard !Task.isCancelled else { return true }
            // Extended attributes cost a separate SMB round trip per image. Recursive
            // browsing can load them with dimensions after the list is available.
            let tags = loadsFinderTags ? FinderTagStore.colorTags(for: url) : []
            guard !Task.isCancelled else { return true }
            let asset = LightboxAsset(
                originalName: url.lastPathComponent,
                width: dimensions?.width ?? fallbackSize.width,
                height: dimensions?.height ?? fallbackSize.height,
                tags: tags,
                sourceURL: url,
                addedAt: addedDate(from: values) ?? .distantPast,
                contentModifiedAt: values?.contentModificationDate,
                fileSize: fileSize(from: values),
                palette: MockPalette.imported[assets.count % MockPalette.imported.count],
                metadataLoaded: dimensions != nil
            )

            assets.append(asset)
            publishProgressIfNeeded()
            if assets.count >= maxResults {
                traversalLimitReached = true
                resultLimitReached = true
                return true
            }
            return false
        }

        if recursive {
            var stack = [folder.standardizedFileURL]
            while let directory = stack.popLast() {
                guard !Task.isCancelled, !traversalLimitReached else { break }
                for entry in directoryEntries(in: directory) {
                    guard !Task.isCancelled, !traversalLimitReached else { break }
                    let entryIsDirectory = isDirectory(entry)
                    if entryIsDirectory {
                        if skipsPackages, (try? entry.url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { continue }
                        if visit(entry, knownIsDirectory: true) {
                            break
                        }
                        stack.append(entry.url)
                    } else if visit(entry, knownIsDirectory: false) {
                        break
                    }
                }
            }
        } else {
            for entry in directoryEntries(in: folder) {
                if visit(entry) {
                    break
                }
            }
        }

        guard !Task.isCancelled else {
            return LightboxSearchScanResult(assets: [], folders: [], visitedCount: visitedCount, limitReached: true)
        }
        let sortedAssets = assets.map { asset in
            (asset: asset, parent: asset.sourceURL?.deletingLastPathComponent().path ?? "")
        }.sorted { lhs, rhs in
            if lhs.parent != rhs.parent {
                return lhs.parent.localizedStandardCompare(rhs.parent) == .orderedAscending
            }
            return lhs.asset.originalName.localizedStandardCompare(rhs.asset.originalName) == .orderedAscending
        }.map(\.asset)
        let sortedFolders = sortedSearchFolders(folders)
        guard !Task.isCancelled else {
            return LightboxSearchScanResult(assets: [], folders: [], visitedCount: visitedCount, limitReached: true)
        }
        logger.info("search scan complete path=\(folder.path, privacy: .public) recursive=\(recursive) visited=\(visitedCount) folders=\(sortedFolders.count) results=\(sortedAssets.count) limit=\(resultLimitReached) seconds=\(Date().timeIntervalSince(startedAt), format: .fixed(precision: 2))s")
        return LightboxSearchScanResult(
            assets: sortedAssets,
            folders: sortedFolders,
            visitedCount: visitedCount,
            limitReached: resultLimitReached
        )
    }

    private static func folderSnapshotClassificationKeys(probeMetadata: Bool) -> [URLResourceKey] {
        guard probeMetadata else {
            return [
                .isDirectoryKey,
                .addedToDirectoryDateKey,
                .creationDateKey,
                .contentModificationDateKey,
                .fileSizeKey
            ]
        }
        return folderSnapshotResourceKeys
    }

    private static func sortedSearchFolders(
        _ folders: [LibraryFolderEntry]
    ) -> [LibraryFolderEntry] {
        folders.sorted {
            return $0.relativePath.localizedStandardCompare($1.relativePath) == .orderedAscending
        }
    }

    static func imageURLs(in folder: URL) -> [URL] {
        imageURLs(in: folder, recursive: true)
    }

    static func imageURLs(in folder: URL, recursive: Bool) -> [URL] {
        let urls: [URL]

        if recursive {
            guard let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else {
                return []
            }

            urls = enumerator.compactMap { $0 as? URL }
        } else {
            urls = directoryChildren(
                in: folder,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            )
        }

        return urls
            .filter { url in
                isSupportedImageURL(url)
            }
            .sorted { lhs, rhs in
                lhs.lastPathComponent.localizedStandardCompare(rhs.lastPathComponent) == .orderedAscending
            }
    }

    private static func directoryChildren(
        in folder: URL,
        includingPropertiesForKeys keys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions
    ) -> [URL] {
        directoryChildrenResult(
            in: folder,
            includingPropertiesForKeys: keys,
            options: options
        ).urls
    }

    private struct DirectoryChildrenResult {
        var urls: [URL]
        var availability: LocalFolderSnapshotAvailability

        var accessDenied: Bool {
            availability == .unavailable(.accessDenied)
        }
    }

    private struct POSIXDirectoryEntry {
        var url: URL
        var isDirectory: Bool?
        var isRegularFile: Bool?
    }

    private struct POSIXDirectoryEntriesResult {
        var urls: [POSIXDirectoryEntry]
        var availability: LocalFolderSnapshotAvailability
        var temporaryNames: [String] = []
    }

    private static func directoryChildrenResult(
        in folder: URL,
        includingPropertiesForKeys keys: [URLResourceKey],
        options: FileManager.DirectoryEnumerationOptions
    ) -> DirectoryChildrenResult {
        let standardizedFolder = folder.standardizedFileURL
        let fileManager = FileManager.default
        do {
            let urls = try fileManager.contentsOfDirectory(
                at: standardizedFolder,
                includingPropertiesForKeys: keys,
                options: options
            )
            return DirectoryChildrenResult(urls: urls, availability: .available)
        } catch {
            logger.error("directory url read failed path=\(standardizedFolder.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }

        do {
            let names = try fileManager.contentsOfDirectory(atPath: standardizedFolder.path)
            let urls = childURLs(from: names, folder: standardizedFolder, options: options)
            return DirectoryChildrenResult(urls: urls, availability: .available)
        } catch {
            logger.error("directory path read failed path=\(standardizedFolder.path, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
        }

        let posixResult = posixDirectoryChildren(in: standardizedFolder, options: options)
        return posixResult
    }

    private static func childURLs(
        from names: [String],
        folder: URL,
        options: FileManager.DirectoryEnumerationOptions
    ) -> [URL] {
        return names
            .filter { name in
                !(options.contains(.skipsHiddenFiles) && name.hasPrefix("."))
            }
            .map { name in
                folder.appendingPathComponent(name)
            }
    }

    private static func posixDirectoryChildren(
        in folder: URL,
        options: FileManager.DirectoryEnumerationOptions
    ) -> DirectoryChildrenResult {
        let entries = posixDirectoryEntries(in: folder, options: options)
        return DirectoryChildrenResult(
            urls: entries.urls.map(\.url),
            availability: entries.availability
        )
    }

    private static func searchDirectoryEntries(
        in folder: URL,
        showsHiddenItems: Bool
    ) -> POSIXDirectoryEntriesResult {
        let options: FileManager.DirectoryEnumerationOptions = showsHiddenItems ? [] : [.skipsHiddenFiles]
        let posixResult = posixDirectoryEntries(in: folder, options: options)
        if posixResult.availability == .unavailable(.cancelled) {
            return posixResult
        }
        guard posixResult.availability != .available else {
            return POSIXDirectoryEntriesResult(
                urls: visibleDirectoryEntries(posixResult.urls, showsHiddenItems: showsHiddenItems),
                availability: posixResult.availability
            )
        }

        let fallbackResult = directoryChildrenResult(
            in: folder,
            includingPropertiesForKeys: [],
            options: options
        )
        return POSIXDirectoryEntriesResult(
            urls: visibleDirectoryEntries(fallbackResult.urls.map {
                POSIXDirectoryEntry(url: $0, isDirectory: nil, isRegularFile: nil)
            }, showsHiddenItems: showsHiddenItems),
            availability: fallbackResult.availability
        )
    }

    private static func visibleDirectoryEntries(
        _ entries: [POSIXDirectoryEntry],
        showsHiddenItems: Bool
    ) -> [POSIXDirectoryEntry] {
        guard !showsHiddenItems else { return entries }
        return entries.filter { !isHiddenItemURL($0.url) }
    }

    private static func posixDirectoryEntries(
        in folder: URL,
        options: FileManager.DirectoryEnumerationOptions
    ) -> POSIXDirectoryEntriesResult {
        guard !Task.isCancelled else {
            return POSIXDirectoryEntriesResult(urls: [], availability: .unavailable(.cancelled))
        }

        let path = folder.path
        guard let directory = opendir(path) else {
            let errorCode = errno
            logger.error("directory posix read failed path=\(path, privacy: .public) errno=\(errorCode)")
            return POSIXDirectoryEntriesResult(
                urls: [],
                availability: .unavailable(unavailableReason(forPOSIXError: errorCode))
            )
        }
        defer {
            closedir(directory)
        }

        var entries: [POSIXDirectoryEntry] = []
        var temporaryNames: [String] = []
        while true {
            guard !Task.isCancelled else {
                return POSIXDirectoryEntriesResult(
                    urls: entries,
                    availability: .unavailable(.cancelled)
                )
            }

            errno = 0
            guard let entry = readdir(directory) else {
                let errorCode = errno
                if errorCode != 0 {
                    logger.error("directory posix iteration failed path=\(path, privacy: .public) errno=\(errorCode)")
                    return POSIXDirectoryEntriesResult(
                        urls: entries,
                        availability: .unavailable(unavailableReason(forPOSIXError: errorCode))
                    )
                }
                break
            }
            let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            guard name != ".", name != ".." else {
                continue
            }
            if name.hasPrefix(".lightbox-"), StaleTemporaryItems.kind(ofName: name) != nil {
                temporaryNames.append(name)
            }
            guard !(options.contains(.skipsHiddenFiles) && name.hasPrefix(".")) else {
                continue
            }

            let type = entry.pointee.d_type
            let isDirectory: Bool?
            let isRegularFile: Bool?
            switch type {
            case UInt8(DT_DIR):
                isDirectory = true
                isRegularFile = false
            case UInt8(DT_REG):
                isDirectory = false
                isRegularFile = true
            default:
                isDirectory = nil
                isRegularFile = nil
            }
            entries.append(POSIXDirectoryEntry(
                url: folder.appendingPathComponent(name),
                isDirectory: isDirectory,
                isRegularFile: isRegularFile
            ))
        }

        return POSIXDirectoryEntriesResult(urls: entries, availability: .available, temporaryNames: temporaryNames)
    }

    private static func unavailableReason(forPOSIXError errorCode: Int32) -> LocalFolderSnapshotUnavailableReason {
        switch errorCode {
        case EACCES, EPERM:
            return .accessDenied
        case ECANCELED:
            return .cancelled
        case ENOENT, ENODEV, ENXIO, ENOTDIR, ESTALE, ENOTCONN, ETIMEDOUT:
            return .sourceUnavailable
        default:
            return .readFailed
        }
    }

    /// Image count and cover (first image in Finder name order) of a folder's
    /// direct children, from one directory read. Nil when it cannot be read.
    static func folderImageSummary(in folder: URL, showsHiddenItems: Bool = false) -> FolderImageSummary? {
        let result = posixDirectoryEntries(
            in: folder.standardizedFileURL,
            options: showsHiddenItems ? [] : [.skipsHiddenFiles]
        )
        guard result.availability == .available else { return nil }
        let images = visibleDirectoryEntries(result.urls, showsHiddenItems: showsHiddenItems)
            .filter { $0.isDirectory != true && isSupportedImageURL($0.url) }
        let cover = images.min {
            $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending
        }
        return FolderImageSummary(imageCount: images.count, coverURL: cover?.url)
    }

    static func folders(
        in folder: URL,
        sourceID: LibrarySource.ID,
        rootURL: URL,
        showsHiddenItems: Bool = false
    ) -> [LibraryFolderEntry] {
        let options: FileManager.DirectoryEnumerationOptions = showsHiddenItems ? [] : [.skipsHiddenFiles]
        let entries = visibleDirectoryEntries(
            posixDirectoryEntries(in: folder.standardizedFileURL, options: options).urls,
            showsHiddenItems: showsHiddenItems
        )
        return entries.compactMap { entry in
            let isDirectory = entry.isDirectory
                ?? (try? entry.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory)
                ?? false
            guard isDirectory, !isPackageURL(entry.url) else {
                return nil
            }

            return LibraryFolderEntry(
                sourceID: sourceID,
                url: entry.url.standardizedFileURL,
                rootURL: rootURL.standardizedFileURL,
                tags: []
            )
        }
        .sorted { lhs, rhs in
            lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// A directory Finder shows as a file: an app, a Photos library, a bundle.
    static func isPackageURL(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    static func isHiddenItemURL(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix(".")
    }

    static func tags(for size: CGSize, base: [String] = []) -> [String] {
        base
    }

    private static func addedDate(from values: URLResourceValues?) -> Date? {
        values?.addedToDirectoryDate ?? values?.creationDate ?? values?.contentModificationDate
    }

    static func addedDate(for url: URL) -> Date? {
        guard let values = try? url.resourceValues(forKeys: [
            .addedToDirectoryDateKey,
            .creationDateKey,
            .contentModificationDateKey
        ]) else {
            return nil
        }

        return addedDate(from: values)
    }

    static func fileSize(for url: URL) -> Int64? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]) else {
            return nil
        }

        return fileSize(from: values)
    }

    static func contentModifiedDate(for url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    private static func fileSize(from values: URLResourceValues?) -> Int64? {
        values?.fileSize.map(Int64.init)
    }

    private static func sortByAddedDate(_ lhs: LightboxAsset, _ rhs: LightboxAsset) -> Bool {
        if lhs.addedAt != rhs.addedAt {
            return lhs.addedAt > rhs.addedAt
        }

        return lhs.originalName.localizedStandardCompare(rhs.originalName) == .orderedAscending
    }
}
