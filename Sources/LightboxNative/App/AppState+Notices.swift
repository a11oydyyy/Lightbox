import Foundation

// The header's one-line notices, and nudging the cards they are about.
extension AppState {
    var noticeText: NoticeText { NoticeText(appLanguage) }

    var showsHeaderSelection: Bool {
        selectedAssetCount > 1 || (galleryViewMode == .grid && hasExplicitSelection)
    }

    var canPresentHeaderAction: Bool {
        isOverlayChromeVisible && !showsHeaderSelection && !editingHeaderPath && navigationProgressText == nil
    }

    /// The notice to show: a passing one over the newest one still standing.
    var statusNotice: InlineNotice? {
        transientNotice ?? standingNotices.last { notice in
            guard let folder = notice.folderPath else { return true }
            return !isShowingStartPage && !isViewingTrash && currentFolderURL.standardizedFileURL.path == folder
        }
    }

    func showNotice(_ notice: InlineNotice) {
        InlineNotice.announce(notice.text)
        guard notice.lifetime != nil else {
            standingNotices.append(notice)
            return
        }
        noticeExpiryTask?.cancel()
        noticeExpiryTask = nil
        transientNotice = notice
        updateNoticeExpiry()
    }

    /// 進度或路徑輸入佔用狀態位時先保留訊息，重新顯示時才開始計時。
    func updateNoticeExpiry() {
        guard let notice = transientNotice, let lifetime = notice.lifetime else { return }
        guard !editingHeaderPath, headerNotice?.id == notice.id else {
            noticeExpiryTask?.cancel()
            noticeExpiryTask = nil
            return
        }
        guard noticeExpiryTask == nil else { return }
        noticeExpiryTask = Task { [weak self] in
            try? await Task.sleep(for: lifetime)
            guard !Task.isCancelled else { return }
            self?.dismissNotice(notice.id)
        }
    }

    func dismissNotice(_ id: InlineNotice.ID) {
        if transientNotice?.id == id {
            noticeExpiryTask?.cancel()
            noticeExpiryTask = nil
            transientNotice = nil
        }
        if standingNotices.contains(where: { $0.id == id }) {
            standingNotices.removeAll { $0.id == id }
        }
    }

    /// Nudges the cards of `ids` that are on screen.
    func nudgeAssets(_ ids: Set<LightboxAsset.ID>) {
        guard !ids.isEmpty else { return }
        nudgeSerial += 1
        assetNudges = Dictionary(uniqueKeysWithValues: ids.map { ($0, nudgeSerial) })
    }

    func nudgeAssets(at urls: [URL]) {
        let paths = Set(urls.map { $0.standardizedFileURL.path })
        nudgeAssets(Set((assets + (searchResultAssets ?? [])).filter { asset in
            asset.sourceURL.map { paths.contains($0.standardizedFileURL.path) } ?? false
        }.map(\.id)))
    }

    /// Nudges the folder card at `url`, when it is listed.
    func nudgeFolder(at url: URL) {
        let path = url.standardizedFileURL.path
        let ids = activeFolderEntries.filter { $0.url.standardizedFileURL.path == path }.map(\.id)
        guard !ids.isEmpty else { return }
        nudgeSerial += 1
        folderNudges = Dictionary(uniqueKeysWithValues: Set(ids).map { ($0, nudgeSerial) })
    }

    /// An undone or redone rename that could not be done.
    func reportUndoFailure(_ issue: FileRenameIssue, at url: URL?, redoing: Bool) {
        let name = InlineNotice.shortName(url?.lastPathComponent ?? "")
        showNotice(.error(redoing ? noticeText.redoFailed(name) : noticeText.undoFailed(name),
                          detail: renameText.message(for: issue)))
        if let url {
            nudgeAssets(at: [url])
            nudgeFolder(at: url)
        }
    }

    /// Leftover renames found in `folder`, offered until restored.
    func offerUnfinishedRenames(_ urls: [URL], in folder: URL) {
        let path = folder.standardizedFileURL.path
        let announced = urls.filter {
            $0.deletingLastPathComponent().standardizedFileURL.path == path
                && offeredRenamePaths.insert($0.standardizedFileURL.path).inserted
        }
        guard !announced.isEmpty else { return }
        let text = StaleTemporaryItems.Text(appLanguage)
        var notice = InlineNotice(text: text.title(count: announced.count))
        notice.folderPath = path
        let id = notice.id
        notice.action = .init(title: text.restore) { [weak self] in
            guard let self, self.statusNotice?.id == id else { return }
            self.restoreUnfinishedRenames(announced, in: folder, noticeID: id)
        }
        showNotice(notice)
    }

    private func restoreUnfinishedRenames(_ urls: [URL], in folder: URL, noticeID: InlineNotice.ID) {
        dismissNotice(noticeID)
        Task { [weak self] in
            let failed = await Task.detached(priority: .userInitiated) {
                urls.filter { StaleTemporaryItems.restore([$0]).isEmpty }
            }.value
            guard let self else { return }
            offeredRenamePaths.subtract(urls.map { $0.standardizedFileURL.path })
            if !failed.isEmpty {
                offerUnfinishedRenames(failed, in: folder)
                showNotice(.error(noticeText.restoreRenamesFailed))
            }
            guard currentFolderURL.standardizedFileURL.path == folder.standardizedFileURL.path,
                  !isViewingTrash, !isShowingStartPage else { return }
            scheduleLibraryRefresh()
        }
    }
}
