import SwiftUI

struct GlassSidebar: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var navigation: SidebarNavigationState

    private var visiblePinnedSources: [LibrarySource] {
        var items = appState.pinnedSidebarSources
        for source in navigation.recentlyUnpinnedSources where !items.contains(where: { $0.rootURL.standardizedFileURL.path == source.rootURL.standardizedFileURL.path }) {
            items.append(source)
        }
        return navigation.ordered(items)
    }

    var body: some View {
        let selectedFolderPath = selectedFolderPath

        VStack(spacing: 0) {
            // The window controls and sidebar toggle live in this band.
            Color.clear
                .frame(height: SidebarMetrics.titlebarBandHeight)
                .background(WindowHeaderDragArea())

            ScrollViewReader { scrollProxy in
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 24) {
                    SidebarSection(
                        title: appState.localized(.tabs),
                        accessory: SidebarSectionAccessory(
                            symbol: "plus",
                            label: appState.localized(.newTab),
                            help: "\(appState.localized(.newTab)) (⌘T)",
                            action: { appState.newTab() }
                        )
                    ) {
                        ReorderableSidebarItems(items: appState.tabs, move: appState.reorderTabs) { tab in
                            SidebarTabRow(tab: tab)
                        }
                    }

                    if !visiblePinnedSources.isEmpty {
                        SidebarSection(title: appState.localized(.sidebarPinned)) {
                            ReorderableSidebarItems(items: visiblePinnedSources, move: { ids, target in
                                navigation.reorder(ids, before: target, sources: visiblePinnedSources)
                            }) { source in
                                SidebarPinnedFolderRow(
                                    title: source.displayName,
                                    url: source.rootURL,
                                    systemImage: "folder",
                                    selectedFolderPath: selectedFolderPath,
                                    isPinned: appState.isFolderPinned(source.rootURL),
                                    isRecentlyUnpinned: navigation.recentlyUnpinnedSources.contains(where: { $0.id == source.id }),
                                    togglePin: {
                                        togglePin(source: source)
                                    },
                                    canLocate: revealPlan(for: source.rootURL) != nil,
                                    locate: { locateFolder(source.rootURL) }
                                )
                            }
                        }
                    }

                    if !visiblePinnedSources.isEmpty {
                        Rectangle()
                            .fill(LightboxColorTokens.border.opacity(0.65))
                            .frame(height: 0.7)
                            .padding(.horizontal, 12)
                    }

                    let locations = appState.sidebarLocations.filter { $0 != .volumes }
                    if !locations.isEmpty {
                        SidebarSection(title: appState.localized(.sidebarLocations)) {
                            ForEach(locations) { location in
                                if let directory = appState.sidebarLocationDirectories[location] {
                                    let url = directory.url
                                    SidebarFolderNode(
                                        title: title(for: location),
                                        url: url,
                                        rootURL: url,
                                        path: directory.path,
                                        rootPath: directory.path,
                                        sourceID: "location:\(location.rawValue)",
                                        systemImage: location.systemImage,
                                        depth: 0,
                                        selectedFolderPath: selectedFolderPath,
                                        expandedPaths: $navigation.expandedPaths,
                                        navigation: navigation,
                                        isPinned: appState.isFolderPinned(path: directory.path),
                                        isRecentlyUnpinned: false,
                                        togglePin: {
                                            appState.togglePinFolderURL(url)
                                        }
                                    )
                                }
                            }
                        }
                    }

                    if appState.sidebarVisibleLocationIDs.contains(.volumes), !appState.sidebarVolumes.isEmpty {
                        SidebarSection(title: appState.localized(.sidebarVolumes)) {
                            ForEach(appState.sidebarVolumes) { volume in
                                SidebarFolderNode(
                                    title: volume.displayName,
                                    url: volume.url,
                                    rootURL: volume.url,
                                    path: volume.id,
                                    rootPath: volume.id,
                                    sourceID: "volume:\(volume.id)",
                                    systemImage: "externaldrive",
                                    depth: 0,
                                    selectedFolderPath: selectedFolderPath,
                                    expandedPaths: $navigation.expandedPaths,
                                    navigation: navigation,
                                    isPinned: appState.isFolderPinned(path: volume.id),
                                    isRecentlyUnpinned: false,
                                    togglePin: {
                                        appState.togglePinFolderURL(volume.url)
                                    }
                                )
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, 12)
            }
            .onPreferenceChange(SidebarTreeRowsKey.self) { rows in
                navigation.availableRows = rows
                revealPending(using: scrollProxy, available: rows)
            }
            .onChange(of: navigation.pendingReveal) {
                revealPending(using: scrollProxy, available: navigation.availableRows)
            }
            .onChange(of: navigation.childrenRevision) {
                revealPending(using: scrollProxy, available: navigation.availableRows)
            }
            }

            Divider()
                .opacity(0.34)
                .padding(.horizontal, 12)

            SidebarTrashRow()
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
        }
        .frame(width: appState.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(LightboxColorTokens.sidebar.opacity(appState.glassOpacity * 0.9))
        }
        .background(
            .ultraThinMaterial.opacity(appState.glassOpacity),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(LightboxColorTokens.border.opacity(GlassTokens.sidebarStrokeOpacity(appState.glassOpacity)), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(GlassTokens.sidebarShadowOpacity(appState.glassOpacity)), radius: 10, y: 3)
        .padding(.leading, SidebarMetrics.panelLeadingInset)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .onChange(of: appState.currentFolderURL) {
            navigation.pendingReveal = nil
        }
        .onChange(of: appState.activeTabID) { navigation.pendingReveal = nil }
        .onChange(of: appState.selectedFilter) { navigation.pendingReveal = nil }
        .onChange(of: appState.showsHiddenItems) { navigation.resetReveal() }
        .onChange(of: appState.sidebarVolumes.map(\.id)) { navigation.resetReveal() }
        .onChange(of: appState.sidebarLocations) { navigation.resetReveal() }
    }

    private var selectedFolderPath: String? {
        guard !appState.isViewingTrash, !appState.isShowingStartPage else { return nil }
        return appState.currentFolderURL.standardizedFileURL.path
    }

    private func title(for location: SidebarLocationID) -> String {
        switch location {
        case .applications: appState.localized(.locationApplications)
        case .desktop: appState.localized(.locationDesktop)
        case .documents: appState.localized(.locationDocuments)
        case .downloads: appState.localized(.locationDownloads)
        case .movies: appState.localized(.locationMovies)
        case .music: appState.localized(.locationMusic)
        case .pictures: appState.localized(.locationPictures)
        case .iCloudDrive: "iCloud Drive"
        case .volumes: appState.localized(.sidebarVolumes)
        }
    }

    private func togglePin(source: LibrarySource) {
        let path = source.rootURL.standardizedFileURL.path
        if appState.isFolderPinned(source.rootURL) {
            appState.unpinSource(source.id)
            if !navigation.recentlyUnpinnedSources.contains(where: { $0.rootURL.standardizedFileURL.path == path }) {
                navigation.recentlyUnpinnedSources.append(source)
            }
        } else {
            appState.pinSource(source, selectPinnedFolder: false)
            navigation.recentlyUnpinnedSources.removeAll { $0.rootURL.standardizedFileURL.path == path }
        }
    }

    private func revealPlan(for url: URL) -> SidebarTreeRevealPlan? {
        SidebarTreeRevealPlan(folder: url,
            roots: appState.sidebarLocations.compactMap(\.defaultURL) + appState.sidebarVolumes.map(\.url),
            showsHiddenItems: appState.showsHiddenItems)
    }

    private func locateFolder(_ url: URL) {
        guard let plan = revealPlan(for: url) else { return }
        navigation.expandedPaths.formUnion(plan.ancestors)
        navigation.pendingReveal = plan.row
    }

    private func revealPending(using proxy: ScrollViewProxy, available: Set<SidebarTreeRowID>) {
        guard let target = navigation.pendingReveal else { return }
        let next = navigation.revealStep(for: target, available: available)
        if next == .waitingForChildren { return }
        DispatchQueue.main.async {
            guard navigation.pendingReveal == target else { return }
            switch navigation.revealStep(for: target, available: navigation.availableRows) {
            case .waitingForChildren: break
            case .missing: navigation.pendingReveal = nil
            case .scrollTo(let step):
                let reachedRow = step == target && navigation.availableRows.contains(target)
                proxy.scrollTo(step, anchor: reachedRow ? .center : .top)
                if reachedRow { navigation.pendingReveal = nil }
            }
        }
    }
}

struct SidebarTreeRowID: Hashable {
    var root: String
    var path: String
}

struct SidebarTreeRevealPlan {
    var row: SidebarTreeRowID
    var ancestors: Set<String> = []

    init?(folder: URL, roots: [URL], showsHiddenItems: Bool) {
        let folder = folder.standardizedFileURL
        guard let root = roots.map(\.standardizedFileURL).filter({
            folder.path == $0.path || folder.path.hasPrefix($0.path == "/" ? "/" : $0.path + "/")
        }).max(by: { $0.path.count < $1.path.count }) else { return nil }
        let relativeComponents = folder.pathComponents.dropFirst(root.pathComponents.count)
        guard showsHiddenItems || !relativeComponents.contains(where: { $0.hasPrefix(".") }) else { return nil }
        row = SidebarTreeRowID(root: root.path, path: folder.path)
        var current = folder
        while current.path != root.path {
            current.deleteLastPathComponent()
            ancestors.insert(current.path)
        }
    }
}

struct SidebarTreeRowsKey: PreferenceKey {
    static let defaultValue: Set<SidebarTreeRowID> = []
    static func reduce(value: inout Set<SidebarTreeRowID>, nextValue: () -> Set<SidebarTreeRowID>) {
        value.formUnion(nextValue())
    }
}

enum SidebarRowControl: Hashable {
    case folder, disclosure, pin
}

enum SidebarMetrics {
    /// Band at the top of the panel reserved for the window controls and the
    /// sidebar toggle; the panel starts 8pt below the window edge.
    static let titlebarBandHeight: CGFloat = 40
    /// The panel's inset from the window's leading edge.
    static let panelLeadingInset: CGFloat = 10
    /// Invisible resize strip between the panel and the gallery.
    static let resizeHandleWidth: CGFloat = 8
    static let accessorySize: CGFloat = 22
}

struct SidebarSectionAccessory {
    var symbol: String
    var label: String
    var help: String
    var action: () -> Void
}
