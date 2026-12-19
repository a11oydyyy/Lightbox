import AppKit
import SwiftUI

/// The row that could not be opened: it says so in place until the pointer
/// leaves it or something else is clicked.
struct UnavailableFolderMark: Equatable {
    private(set) var path: String?
    private var attempts = 0
    private(set) var pendingPath: String?

    mutating func begin(_ path: String) {
        clear()
        pendingPath = path
    }

    mutating func mark(_ path: String) {
        pendingPath = nil
        self.path = path
        attempts += 1
    }

    /// Clears the mark; with a path, only when that row holds it.
    mutating func clear(_ path: String? = nil) {
        if path == nil || path == pendingPath { pendingPath = nil }
        if path == nil || path == self.path { self.path = nil }
    }

    /// Nudges the marked row once for each failed attempt.
    func nudge(for path: String) -> Int {
        self.path == path ? attempts : 0
    }
}

struct NewTabView: View {
    @EnvironmentObject private var appState: AppState
    @LightboxViewState private var unavailable = UnavailableFolderMark()
    @LightboxViewState private var folderRequestID: UUID?

    private var pinned: [LibrarySource] {
        Array(appState.pinnedSidebarSources.sorted {
            $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }.prefix(6))
    }
    private var recent: [URL] {
        Array(appState.recentFolderURLs.filter { url in
            !appState.pinnedSidebarSources.contains { $0.rootURL.standardizedFileURL == url.standardizedFileURL }
        }.prefix(6))
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 40) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(appState.localized(.startBrowsing))
                            .font(.system(size: 28, weight: .semibold))
                            .tracking(-0.3)
                            .foregroundStyle(LightboxColorTokens.primaryText)
                        Text(appState.localized(.startBrowsingHint))
                            .font(.system(size: 14))
                            .foregroundStyle(LightboxColorTokens.secondaryText)
                        openFolderButton
                            .padding(.top, 8)
                    }

                    if geometry.size.width >= 700 {
                        HStack(alignment: .top, spacing: 40) {
                            pinnedSection.frame(maxWidth: .infinity, alignment: .topLeading)
                            recentSection.frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    } else {
                        VStack(alignment: .leading, spacing: 30) {
                            pinnedSection
                            recentSection
                        }
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, 32)
                .padding(.top, max(92, geometry.size.height * 0.17))
                .padding(.bottom, 48)
                // The whole page takes the click that clears a marked row.
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .background {
                    Color.clear.contentShape(Rectangle()).onTapGesture { unavailable.clear() }
                }
            }
        }
        .onDisappear {
            unavailable.clear()
            folderRequestID = nil
            appState.cancelPendingFolderPath()
        }
    }

    @ViewBuilder
    private var openFolderButton: some View {
        let button = Button { unavailable.clear(); appState.addExternalSource() } label: {
            // The style picks the label color: white on the graphite fill, dark
            // on the gray it turns in an inactive window (forced white vanished there).
            Label(appState.localized(.startOpenFolder), systemImage: "folder.badge.plus")
                .padding(.horizontal, 4)
        }
        .controlSize(.large)
        .keyboardShortcut("o", modifiers: .command)
        .help("\(appState.localized(.startOpenFolder)) (⌘O)")
        if #available(macOS 26.0, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var pinnedSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(appState.localized(.sidebarPinned)).padding(.bottom, 4)
            if pinned.isEmpty {
                emptyText(appState.localized(.noPinnedFolders))
            } else {
                ForEach(pinned) { source in
                    folderRow(source.rootURL, title: source.displayName)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            sectionTitle(appState.localized(.recentFolders)).padding(.bottom, 4)
            if recent.isEmpty {
                emptyText(appState.localized(.noRecentFolders))
            } else {
                ForEach(recent, id: \.self) { url in folderRow(url, title: url.lastPathComponent) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func sectionTitle(_ title: String) -> some View {
        // The sidebar's section header style, so the two lists read as one family.
        Text(title).font(.system(size: 11, weight: .semibold))
            .foregroundStyle(LightboxColorTokens.secondaryText)
            .padding(.horizontal, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func emptyText(_ text: String) -> some View {
        Text(text).font(.system(size: 12))
            .foregroundStyle(LightboxColorTokens.secondaryText)
            .padding(.horizontal, 8)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func folderRow(_ url: URL, title: String) -> some View {
        let failed = unavailable.path == url.path
        return Button {
            unavailable.begin(url.path)
            let tabID = appState.activeTabID
            let requestID = UUID()
            folderRequestID = requestID
            Task { @MainActor in
                guard folderRequestID == requestID, !Task.isCancelled else { return }
                let opened = await appState.openFolderPath(url.path)
                guard folderRequestID == requestID, !Task.isCancelled,
                      appState.activeTabID == tabID, appState.isShowingStartPage else { return }
                if opened == .unavailable, unavailable.pendingPath == url.path {
                    unavailable.mark(url.path)
                    InlineNotice.announce(appState.noticeText.folderUnavailable)
                }
            }
        } label: {
            HStack(spacing: 12) {
                SidebarSymbolIcon(symbol: "folder", url: url)
                    .opacity(failed ? 0 : 1)
                    .overlay {
                        if failed {
                            Image(systemName: "exclamationmark.circle.fill")
                                .foregroundStyle(.red)
                                .transition(.opacity)
                        }
                    }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13, weight: .medium))
                        .foregroundStyle(LightboxColorTokens.primaryText)
                    Text(failed ? appState.noticeText.folderUnavailable
                         : (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                        .font(.system(size: 11))
                        .foregroundStyle(failed ? Color.red : LightboxColorTokens.mutedText)
                }
                .lineLimit(1)
                .truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)))
        .help(url.path)
        .animation(.easeInOut(duration: 0.2), value: failed)
        .nudges(on: unavailable.nudge(for: url.path))
        .onHover { if !$0 { unavailable.clear(url.path) } }
    }
}
