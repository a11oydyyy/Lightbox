import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SidebarSection<Content: View>: View {
    var title: String
    var accessory: SidebarSectionAccessory? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 0) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LightboxColorTokens.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                if let accessory {
                    Button(action: accessory.action) {
                        Image(systemName: accessory.symbol)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(LightboxColorTokens.secondaryText)
                            .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                            .contentShape(Circle())
                    }
                    .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
                    .help(accessory.help)
                    .accessibilityLabel(accessory.label)
                }
            }
            .frame(height: SidebarMetrics.accessorySize)
            .padding(.leading, 10)
            .padding(.trailing, 6)

            content
        }
    }
}

struct SidebarPinnedFolderRow: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var title: String
    var url: URL
    var systemImage: String
    var selectedFolderPath: String?
    var isPinned: Bool
    var isRecentlyUnpinned: Bool
    var togglePin: () -> Void
    var canLocate: Bool
    var locate: () -> Void

    @LightboxViewState private var isHovering = false
    @FocusState private var focusedControl: SidebarRowControl?
    @LightboxViewState private var colorTags: [String] = []

    private var path: String {
        url.standardizedFileURL.path
    }

    private var isSelected: Bool {
        selectedFolderPath == path
    }

    var body: some View {
        HStack(spacing: 4) {
            Button {
                // The keys held now, not `NSApp.currentEvent`: with the row's
                // drag gesture the action can run after another event.
                if NSEvent.modifierFlags.contains(.command) {
                    appState.openSidebarFolderInNewTab(url)
                } else {
                    appState.openSidebarFolder(url)
                }
            } label: {
                HStack(spacing: 10) {
                    SidebarSymbolIcon(symbol: systemImage, tags: colorTags, isEmphasized: isSelected)

                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Spacer(minLength: 6)

                    SidebarTagDots(tags: colorTags)
                }
                .foregroundStyle(rowTextColor)
                .padding(.leading, 8)
                .frame(height: SidebarMetrics.rowHeight)
                .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
            }
            .buttonStyle(.plain)
            .focused($focusedControl, equals: .folder)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(url.path)

            Button {
                withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                    togglePin()
                }
            } label: {
                Image(systemName: isPinned ? "pin.fill" : "pin")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(isPinned ? LightboxColorTokens.secondaryText : LightboxColorTokens.mutedText)
                    .frame(width: 22, height: 22)
                    .opacity(isHovering || focusedControl != nil ? 1 : 0)
                    .contentShape(Circle())
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
            .focused($focusedControl, equals: .pin)
            .accessibilityLabel(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))
            .help(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))
        }
        .padding(.trailing, 6)
        .frame(height: SidebarMetrics.rowHeight)
        .background {
            let shape = RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)
            // Only the active tab row has a fill; the current folder row is
            // marked by its semibold label, so the sidebar shows one highlight.
            if isHovering {
                shape.fill(
                    LightboxColorTokens.primaryText
                        .opacity(LightboxSelectionTokens.hoverFillOpacity)
                )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
        .contextMenu {
            Button(appState.localized(.open)) {
                appState.openSidebarFolder(url)
            }
            Button(appState.localized(.openInNewTab)) {
                appState.openSidebarFolderInNewTab(url)
            }
            Divider()
            Button(appState.localized(.locateInSidebar), action: locate)
                .disabled(!canLocate)
            Button(appState.localized(.showInFinder)) {
                appState.revealSidebarURLInFinder(url)
            }
            Button(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath)) {
                togglePin()
            }
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isSelected)
        .onHover { hovering in
            withAnimation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion)) {
                isHovering = hovering
            }
        }
        .task(id: path) {
            await loadColorTags()
        }
    }

    private var rowTextColor: Color {
        if isRecentlyUnpinned {
            return LightboxColorTokens.mutedText
        }
        return isSelected ? LightboxColorTokens.primaryText : LightboxColorTokens.secondaryText
    }

    @MainActor
    private func loadColorTags() async {
        if let cached = SidebarFolderTagCache.shared.cachedTags(for: url) {
            colorTags = cached
            return
        }

        colorTags = []
        let tags = await SidebarFolderTagCache.shared.tags(for: url)
        guard !Task.isCancelled else { return }
        colorTags = tags
    }
}

struct SidebarFolderNode: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    var title: String
    var url: URL
    var rootURL: URL
    var path: String
    var rootPath: String
    var sourceID: String
    var systemImage: String
    var depth: Int
    var selectedFolderPath: String?
    @Binding var expandedPaths: Set<String>
    var navigation: SidebarNavigationState
    var isPinned: Bool
    var isRecentlyUnpinned: Bool
    var togglePin: () -> Void

    @LightboxViewState private var children: [SidebarTreeFolder] = []
    @LightboxViewState private var hasLoadedChildren = false
    @LightboxViewState private var isLoadingChildren = false
    @LightboxViewState private var isHovering = false
    @FocusState private var focusedControl: SidebarRowControl?
    @LightboxViewState private var colorTags: [String] = []

    private var isExpanded: Bool {
        expandedPaths.contains(path)
    }

    private var isSelected: Bool {
        selectedFolderPath == path
    }

    private var childIndent: CGFloat {
        CGFloat(depth) * 13
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
                .id(SidebarTreeRowID(root: rootPath, path: path))
                .preference(key: SidebarTreeRowsKey.self,
                    value: [SidebarTreeRowID(root: rootPath, path: path)])

            // Keep descendants within their subtree while expanding. Collapse is immediate.
            VStack(alignment: .leading, spacing: 0) {
                if isExpanded {
                    Group {
                        if voiceOverEnabled {
                            VStack(alignment: .leading, spacing: 2) { childRows }
                        } else {
                            LazyVStack(alignment: .leading, spacing: 2) { childRows }
                        }
                    }
                    .padding(.top, 2)
                    .transition(.opacity)
                    .task(id: "\(path)|hidden:\(appState.showsHiddenItems)") {
                        navigation.forgetChildren(of: SidebarTreeRowID(root: rootPath, path: path))
                        await loadChildrenIfNeeded(forceReload: true)
                    }
                }
            }
            .compositingGroup()
            .clipped()
        }
        .clipped()
        .animation(isExpanded ? MotionTokens.ifAllowed(MotionTokens.sidebarDisclosure, reduceMotion: reduceMotion) : nil, value: isExpanded)
    }

    private var childRows: some View {
        ForEach(children.map { SidebarTreeChild(root: rootPath, reference: $0) }) { item in
            let reference = item.reference
            let child = reference.folder
            SidebarFolderNode(
                title: child.name, url: child.url, rootURL: rootURL,
                path: reference.path, rootPath: rootPath, sourceID: sourceID,
                systemImage: "folder", depth: depth + 1,
                selectedFolderPath: selectedFolderPath, expandedPaths: $expandedPaths,
                navigation: navigation,
                isPinned: appState.isFolderPinned(path: reference.path),
                isRecentlyUnpinned: false,
                togglePin: { appState.togglePinFolderURL(child.url) }
            )
        }
    }

    private var row: some View {
        HStack(spacing: 4) {
            HStack(spacing: 2) {
                Button {
                    if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                        appState.openSidebarFolderInNewTab(url)
                    } else {
                        appState.openSidebarFolder(url)
                    }
                } label: {
                    HStack(spacing: 10) {
                        SidebarSymbolIcon(symbol: systemImage, tags: colorTags, isEmphasized: isSelected)

                        Text(title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 6)

                        SidebarTagDots(tags: colorTags)
                    }
                    .foregroundStyle(rowTextColor)
                    .padding(.leading, 8)
                    .frame(height: SidebarMetrics.rowHeight)
                    .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
                }
                .buttonStyle(.plain)
                .focused($focusedControl, equals: .folder)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .help(url.path)

                Button {
                    withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                        togglePin()
                    }
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(pinColor)
                        .frame(width: 22, height: 22)
                            .opacity(isHovering || focusedControl != nil ? 1 : 0)
                        .contentShape(Circle())
                }
                .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
                .focused($focusedControl, equals: .pin)
                .accessibilityLabel(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))
                .help(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))

                // Trailing disclosure keeps every sidebar icon on one column.
                Button {
                    toggleExpanded()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(LightboxColorTokens.mutedText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                        .opacity(isHovering || isExpanded || focusedControl != nil ? 1 : 0)
                        .contentShape(Circle())
                }
                .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
                .focused($focusedControl, equals: .disclosure)
                .accessibilityLabel(title)
                .accessibilityValue(appState.localized(isExpanded ? .expandedState : .collapsedState))
            }
            .padding(.trailing, 6)
            .frame(height: SidebarMetrics.rowHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)
                // Only the active tab row has a fill; the current folder row is
                // marked by its semibold label, so the sidebar shows one highlight.
                if isHovering {
                    shape.fill(
                        LightboxColorTokens.primaryText
                            .opacity(LightboxSelectionTokens.hoverFillOpacity)
                    )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
            .contextMenu {
                Button(appState.localized(.open)) {
                    appState.openSidebarFolder(url)
                }
                Button(appState.localized(.openInNewTab)) {
                    appState.openSidebarFolderInNewTab(url)
                }
                Divider()
                Button(appState.localized(.showInFinder)) {
                    appState.revealSidebarURLInFinder(url)
                }
                Button(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath)) {
                    togglePin()
                }
            }
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isSelected)
            .onHover { hovering in
                withAnimation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion)) {
                    isHovering = hovering
                }
            }
        }
        .onMoveCommand { direction in
            guard focusedControl != nil else { return }
            if direction == .right, !isExpanded { toggleExpanded() }
            if direction == .left, isExpanded { toggleExpanded() }
        }
        .padding(.leading, childIndent)
        .task(id: path) {
            await loadColorTags()
        }
    }

    private var rowTextColor: Color {
        if isRecentlyUnpinned {
            return LightboxColorTokens.mutedText
        }
        return isSelected ? LightboxColorTokens.primaryText : LightboxColorTokens.secondaryText
    }

    private var pinColor: Color {
        isPinned ? LightboxColorTokens.secondaryText : LightboxColorTokens.mutedText
    }

    private func toggleExpanded() {
        if isExpanded {
            expandedPaths.remove(path)
        } else {
            expandedPaths.insert(path)
        }
    }

    @MainActor
    private func loadChildrenIfNeeded(forceReload: Bool = false) async {
        guard (!hasLoadedChildren || forceReload), (!isLoadingChildren || forceReload) else { return }
        isLoadingChildren = true
        let folderURL = url
        let folderSourceID = sourceID
        let folderRootURL = rootURL
        let showsHiddenItems = appState.showsHiddenItems
        let loadedChildren = await Task.detached(priority: .utility) {
            LocalImageSource.folders(
                in: folderURL,
                sourceID: folderSourceID,
                rootURL: folderRootURL,
                showsHiddenItems: showsHiddenItems
            ).map { SidebarTreeFolder(folder: $0) }
        }.value
        guard !Task.isCancelled, appState.showsHiddenItems == showsHiddenItems else {
            isLoadingChildren = false
            return
        }
        children = loadedChildren
        navigation.registerChildren(Set(loadedChildren.map {
            SidebarTreeRowID(root: rootPath, path: $0.path)
        }), of: SidebarTreeRowID(root: rootPath, path: path))
        hasLoadedChildren = true
        isLoadingChildren = false
    }

    @MainActor
    private func loadColorTags() async {
        if let cached = SidebarFolderTagCache.shared.cachedTags(for: url) {
            colorTags = cached
            return
        }

        colorTags = []
        let tags = await SidebarFolderTagCache.shared.tags(for: url)
        guard !Task.isCancelled else { return }
        colorTags = tags
    }
}

struct SidebarTreeChild: Identifiable {
    var root: String
    var reference: SidebarTreeFolder
    var id: SidebarTreeRowID { SidebarTreeRowID(root: root, path: reference.path) }
}

struct SidebarTagDots: View {
    var tags: [String]

    private var visibleTags: [MacColorTag] {
        MacColorTag.all.filter { tags.contains($0.name) }
    }

    var body: some View {
        HStack(spacing: MacTagDotMetrics.sidebarSpacing) {
            ForEach(visibleTags.prefix(3)) { tag in
                Circle()
                    .fill(tag.color)
                    .frame(
                        width: MacTagDotMetrics.sidebarDotDiameter,
                        height: MacTagDotMetrics.sidebarDotDiameter
                    )
            }
        }
        .frame(minWidth: visibleTags.isEmpty ? 0 : 19, alignment: .trailing)
    }
}

struct SidebarTrashRow: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isHovering = false

    private var isSelected: Bool {
        appState.isViewingTrash
    }

    var body: some View {
        Button {
            if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                appState.openTrashInNewTab()
            } else {
                appState.openTrashFromSidebar()
            }
        } label: {
            HStack(spacing: 10) {
                SidebarSymbolIcon(symbol: "trash", isEmphasized: isSelected)

                Text(appState.localized(.trash))
                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1)

                Spacer()
            }
            .foregroundStyle(isSelected ? LightboxColorTokens.primaryText : LightboxColorTokens.secondaryText)
            .padding(.horizontal, 8)
            .frame(height: SidebarMetrics.rowHeight)
            .background {
                let shape = RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)
                // Only the active tab row has a fill; the current folder row is
                // marked by its semibold label, so the sidebar shows one highlight.
                if isHovering {
                    shape.fill(
                        LightboxColorTokens.primaryText
                            .opacity(LightboxSelectionTokens.hoverFillOpacity)
                    )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
        }
        // The row paints its own hover, like the folder rows; a hover style
        // here would add a second fill and make this row darker.
        .buttonStyle(.plain)
        .contextMenu {
            Button(appState.localized(.open)) {
                appState.openTrashFromSidebar()
            }
            Button(appState.localized(.openInNewTab)) {
                appState.openTrashInNewTab()
            }
            Divider()
            Button(appState.localized(.showInFinder)) {
                appState.revealSidebarURLInFinder(LightboxLibraryStore.primarySystemTrashFolder)
            }
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isSelected)
        .onHover { hovering in
            withAnimation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion)) {
                isHovering = hovering
            }
        }
    }
}

struct SidebarSymbolIcon: View {
    var symbol: String
    var tags: [String] = []
    var url: URL?
    /// The current row (or active tab): the symbol fills in and takes its
    /// color. At rest every symbol is a graphite outline, so the column reads
    /// as names, and a location's hue marks only where you are.
    var isEmphasized = false
    @LightboxViewState private var loadedTags: [String] = []

    private var filledSymbol: String {
        switch symbol {
        case "folder": "folder.fill"
        case "app": "square.stack.3d.up.fill"
        case "doc": "doc.text.fill"
        case "arrow.down.circle": "arrow.down.circle.fill"
        case "film": "film.fill"
        case "photo.on.rectangle": "photo.on.rectangle.angled"
        case "icloud": "icloud.fill"
        case "externaldrive": "externaldrive.fill"
        case "trash": "trash.fill"
        case "plus.square": "plus.square.fill"
        default: symbol
        }
    }
    private var outlineSymbol: String {
        switch symbol {
        case "app": "square.stack.3d.up"
        case "doc": "doc.text"
        // desktopcomputer draws a filled screen; display is its outline.
        case "desktopcomputer": "display"
        default: symbol
        }
    }
    private var tagColor: Color? {
        guard symbol == "folder" else { return nil }
        return MacColorTag.all.first(where: { (tags.isEmpty ? loadedTags : tags).contains($0.name) })?.color
    }
    private var color: Color {
        if let tagColor { return tagColor }
        if isEmphasized { return LightboxColorTokens.locationColor(symbol) ?? LightboxColorTokens.primaryText }
        return LightboxColorTokens.glyph
    }
    /// Finder-tagged folders stay filled in their tag color: the tag is
    /// information, not decoration.
    private var isFilled: Bool { isEmphasized || tagColor != nil }

    var body: some View {
        Image(systemName: isFilled ? filledSymbol : outlineSymbol)
            .font(.system(size: 14, weight: isFilled ? .medium : .regular))
            .symbolRenderingMode(isFilled ? .hierarchical : .monochrome)
            .foregroundStyle(color)
            .frame(width: 20, height: 20)
            .accessibilityHidden(true)
            .task(id: url) {
                guard let url, symbol == "folder" else { return }
                loadedTags = await SidebarFolderTagCache.shared.tags(for: url)
            }
    }
}

struct SidebarTabRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var appState: AppState
    var tab: LightboxTab
    @LightboxViewState private var hovering = false
    @LightboxViewState private var fileDropTargetID: UUID?
    private var active: Bool { appState.activeTabID == tab.id }

    var body: some View {
        HStack(spacing: 6) {
            Button { appState.selectTab(tab.id) } label: {
                HStack(spacing: 8) {
                    SidebarSymbolIcon(symbol: tab.isStartPage ? "plus.square" : "folder", url: tab.isStartPage ? nil : tab.folderURL, isEmphasized: active)
                    Text(appState.tabTitle(tab))
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: SidebarMetrics.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(active ? .isSelected : [])

            Button { appState.closeTab(tab.id) } label: {
                // Same size and column as the section's + button.
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                    .contentShape(Circle())
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
            // On hover only, the active tab too: at rest the list is names alone.
            .opacity(hovering ? 1 : 0)
            .help(appState.localized(.closeTab))
            .accessibilityLabel(appState.localized(.closeTab))
        }
        .foregroundStyle(LightboxColorTokens.primaryText)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)
            if fileDropTargetID == tab.id {
                // A graphite fill alone reads as a second active tab; the stroke
                // marks the drop, matching the header path segments.
                LightboxSelectionSurface(
                    shape: shape,
                    fillOpacity: LightboxSelectionTokens.dropFillOpacity,
                    strokeOpacity: LightboxSelectionTokens.emphasisStrokeOpacity,
                    lineWidth: LightboxSelectionTokens.emphasisLineWidth
                )
            } else {
                shape.fill(active ? LightboxColorTokens.navigationSelection : LightboxColorTokens.primaryText.opacity(hovering ? LightboxSelectionTokens.hoverFillOpacity : 0))
            }
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: hovering)
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: active)
        .onHover { hovering = $0 }
        .help(appState.tabPath(tab))
        .contextMenu { TabContextMenu(tab: tab) }
        .onDrop(of: [UTType(exportedAs: LightboxPasteboardTypes.internalAssetDragIdentifier)], delegate: TabAssetDropDelegate(targetTabID: tab.id, fileDropTargetID: $fileDropTargetID, appState: appState))
    }
}
