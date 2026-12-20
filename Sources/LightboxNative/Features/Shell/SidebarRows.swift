import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct SidebarSection<Content: View>: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var id: SidebarSectionID
    var title: String
    var itemCount: Int
    @ObservedObject var navigation: SidebarNavigationState
    private var isCollapsed: Bool { navigation.collapsedSections.contains(id) }
    var accessory: SidebarSectionAccessory? = nil
    @ViewBuilder var content: Content

    @LightboxViewState private var isHoveringHeader = false
    @LightboxViewState private var isRevealing = false
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 0) {
                Button(action: toggleAnimated) {
                    HStack(spacing: 4) {
                        Text(title)
                            .font(.system(size: 11, weight: .medium))
                            .tracking(0.3)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        SidebarDisclosureChevron(isOpen: !isCollapsed)
                            .opacity(isCollapsed || isHoveringHeader || isTitleFocused ? 1 : 0)
                        Spacer(minLength: 0)
                        if isCollapsed {
                            Text(itemCount, format: .number)
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(LightboxColorTokens.mutedText)
                                .frame(minWidth: SidebarMetrics.accessorySize)
                        }
                    }
                    .frame(height: SidebarMetrics.sectionHeaderHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(LightboxTextHoverStyle(rest: LightboxColorTokens.mutedText))
                .onHover { isHoveringHeader = $0 }
                .focused($isTitleFocused)
                .accessibilityAddTraits(.isHeader)
                .accessibilityLabel(title)
                .accessibilityValue(appState.localized(isCollapsed ? .collapsedState : .expandedState))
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
            .frame(height: SidebarMetrics.sectionHeaderHeight)
            .padding(.leading, 8)
            .padding(.trailing, 6)


            VStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                if !isCollapsed {
                    content
                        .transition(.opacity)
                }
            }
            // Clip only while opening: a row dragged to reorder may leave the section.
            .clipShape(Rectangle().inset(by: isRevealing ? 0 : -1_000))
        }
    }

    /// Like folder disclosure: opening fades and clips, collapsing is immediate.
    private func toggleAnimated() {
        guard isCollapsed,
              let animation = MotionTokens.ifAllowed(MotionTokens.sidebarDisclosure, reduceMotion: reduceMotion)
        else {
            isRevealing = false
            navigation.toggleSection(id)
            return
        }
        isRevealing = true
        withAnimation(animation) {
            navigation.toggleSection(id)
        } completion: {
            isRevealing = false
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
    @LightboxViewState private var isPressed = false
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
                HStack(spacing: 8) {
                    SidebarSymbolIcon(symbol: systemImage, isEmphasized: isSelected, compact: true)

                    Text(title)
                        .font(.system(size: 13, weight: isSelected ? .medium : .regular))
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
            .buttonStyle(SidebarRowPressStyle(isPressed: $isPressed))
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
                    .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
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
        // Only the active tab row has a fill; the current folder row is marked
        // by its label and icon, so the sidebar shows one highlight.
        .sidebarRowSurface(isHovering: isHovering, isPressed: isPressed)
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
    var guide = SidebarTreeGuide()

    @LightboxViewState private var isPressed = false
    @LightboxViewState private var children: [SidebarTreeFolder] = []
    @LightboxViewState private var hasLoadedChildren = false
    @LightboxViewState private var isLoadingChildren = false
    @LightboxViewState private var isHovering = false
    @FocusState private var focusedControl: SidebarRowControl?
    @LightboxViewState private var colorTags: [String] = []
    @Environment(\.sidebarHoverPreviewPath) private var hoverPreviewPath

    private var isExpanded: Bool {
        expandedPaths.contains(path)
    }

    private var isSelected: Bool {
        selectedFolderPath == path
    }

    private var isHighlighted: Bool {
        isHovering || hoverPreviewPath == path
    }

    private var visibleDepth: Int {
        SidebarTreeGuide.visibleDepth(depth, sidebarWidth: appState.sidebarWidth)
    }

    private var childIndent: CGFloat {
        CGFloat(visibleDepth) * SidebarMetrics.treeIndent
    }

    private var labelSpace: CGFloat {
        appState.sidebarWidth - 2 * SidebarMetrics.horizontalInset - childIndent - SidebarMetrics.folderChromeWidth
    }

    // On narrow rows the dots can use the pin's slot while the pin is hidden.
    private var tagsUsePinSlot: Bool {
        !colorTags.isEmpty && labelSpace < SidebarMetrics.minimumLabelWidth + 8 + SidebarTagDots.width
    }

    private var titleSpace: CGFloat {
        colorTags.isEmpty || tagsUsePinSlot ? labelSpace : labelSpace - 8 - SidebarTagDots.width
    }

    private var showsPin: Bool {
        isHighlighted || focusedControl != nil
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
                            VStack(alignment: .leading, spacing: 0) { childRows }
                        } else {
                            LazyVStack(alignment: .leading, spacing: 0) { childRows }
                        }
                    }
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
        let activeIndex = children.firstIndex { SidebarTreeGuide.leads($0.path, to: selectedFolderPath) }
        let items = children.enumerated().map { SidebarTreeChild(root: rootPath, reference: $1, index: $0) }
        return ForEach(items) { item in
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
                togglePin: { appState.togglePinFolderURL(child.url) },
                guide: guide.child(parentDepth: depth, index: item.index, count: items.count, activeIndex: activeIndex)
            )
        }
    }

    private var row: some View {
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                Button {
                    if NSApp.currentEvent?.modifierFlags.contains(.command) == true {
                        appState.openSidebarFolderInNewTab(url)
                    } else {
                        appState.openSidebarFolder(url)
                    }
                } label: {
                    HStack(spacing: titleSpace < 40 ? 4 : 8) {
                        SidebarSymbolIcon(symbol: systemImage, isEmphasized: isSelected, compact: true)

                        Text(title)
                            .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                            .lineLimit(1)
                            // Middle truncation can leave just an ellipsis on a narrow row.
                            .truncationMode(titleSpace < 56 ? .tail : .middle)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if !colorTags.isEmpty && !tagsUsePinSlot {
                            SidebarTagDots(tags: colorTags)
                        }
                    }
                    .foregroundStyle(rowTextColor)
                    .padding(.leading, 8)
                    .frame(height: SidebarMetrics.rowHeight)
                    .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
                }
                .buttonStyle(SidebarRowPressStyle(isPressed: $isPressed))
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
                        .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                        .opacity(showsPin ? 1 : 0)
                        .contentShape(Circle())
                }
                .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
                .overlay {
                    if tagsUsePinSlot && !showsPin {
                        SidebarTagDots(tags: colorTags)
                            .allowsHitTesting(false)
                    }
                }
                .transaction { if tagsUsePinSlot { $0.animation = nil } }
                .focused($focusedControl, equals: .pin)
                .accessibilityLabel(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))
                .help(isPinned ? appState.localized(.unpinFolder) : appState.localized(.pinCurrentPath))

                // Trailing disclosure keeps every sidebar icon on one column.
                Button {
                    toggleExpanded()
                } label: {
                    SidebarDisclosureChevron(isOpen: isExpanded)
                        .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                        .opacity(isHighlighted || isExpanded || focusedControl != nil ? 1 : 0)
                        .contentShape(Circle())
                }
                .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
                .focused($focusedControl, equals: .disclosure)
                .accessibilityLabel(title)
                .accessibilityValue(appState.localized(isExpanded ? .expandedState : .collapsedState))
            }
            .padding(.trailing, 6)
            .frame(height: SidebarMetrics.rowHeight)
            // Only the active tab row has a fill; the current folder row is marked
            // by its label and icon, so the sidebar shows one highlight.
            .sidebarRowSurface(isHovering: isHighlighted, isPressed: isPressed)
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
        // Outside the surface: a nested row's hover fill, hover area and context
        // menu start at its indent, leaving the guide lines out of the fill.
        .padding(.leading, childIndent)
        .onMoveCommand { direction in
            guard focusedControl != nil else { return }
            if direction == .right, !isExpanded { toggleExpanded() }
            if direction == .left, isExpanded { toggleExpanded() }
        }
        // A nested row carries the gap above it, so its guide can cross the gap
        // inside the subtree's clip.
        .padding(.top, depth > 0 ? SidebarMetrics.rowSpacing : 0)
        // Over the row, outside its press scale: the lines stay put.
        .overlay {
            if visibleDepth > 0 {
                let childDepth = SidebarTreeGuide.visibleDepth(depth + 1, sidebarWidth: appState.sidebarWidth)
                let joinsChild = childDepth == visibleDepth && isExpanded && !children.isEmpty
                SidebarTreeGuideLines(guide: guide, depth: visibleDepth,
                                      childRail: joinsChild ? (guide.branch == .target && !isSelected ? .active : .faint) : .none)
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
    var index: Int
    var id: SidebarTreeRowID { SidebarTreeRowID(root: root, path: reference.path) }
}

struct SidebarTagDots: View {
    static let width: CGFloat = 3 * MacTagDotMetrics.sidebarDotDiameter + 2 * MacTagDotMetrics.sidebarSpacing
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
        .frame(minWidth: visibleTags.isEmpty ? 0 : Self.width, alignment: .trailing)
    }
}

struct SidebarTrashRow: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var isHovering = false
    @LightboxViewState private var isPressed = false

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
            HStack(spacing: 8) {
                SidebarSymbolIcon(symbol: "trash", isEmphasized: isSelected, compact: true)

                Text(appState.localized(.trash))
                    .font(.system(size: 13, weight: isSelected ? .medium : .regular))
                    .lineLimit(1)

                Spacer()
            }
            .foregroundStyle(isSelected ? LightboxColorTokens.primaryText : LightboxColorTokens.secondaryText)
            .padding(.horizontal, 8)
            .frame(height: SidebarMetrics.rowHeight)
            .contentShape(RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous))
        }
        // The row paints its own hover, like the folder rows; a hover style
        // here would add a second fill and make this row darker.
        .buttonStyle(SidebarRowPressStyle(isPressed: $isPressed))
        .sidebarRowSurface(isHovering: isHovering, isPressed: isPressed)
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
    var url: URL?
    var isEmphasized = false
    var compact = false
    private var pointSize: CGFloat { compact ? 13 : 14 }
    private var side: CGFloat { compact ? SidebarMetrics.iconSide : 20 }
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
    static func outlineSymbol(for symbol: String) -> String {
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
        return MacColorTag.all.first(where: { loadedTags.contains($0.name) })?.color
    }
    private var color: Color {
        if let tagColor { return tagColor }
        if isEmphasized { return LightboxColorTokens.primaryText }
        return LightboxColorTokens.glyph
    }
    /// Finder-tagged folders stay filled in their tag color: the tag is
    /// information, not decoration.
    private var isFilled: Bool { isEmphasized || tagColor != nil }

    var body: some View {
        Image(systemName: isFilled ? filledSymbol : Self.outlineSymbol(for: symbol))
            .font(.system(size: pointSize, weight: isFilled ? .medium : .regular))
            .symbolRenderingMode(isFilled ? .hierarchical : .monochrome)
            .foregroundStyle(color)
            .frame(width: side, height: side)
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
    @LightboxViewState private var isPressed = false
    @LightboxViewState private var fileDropTargetID: UUID?
    @Environment(\.sidebarHoverPreviewPath) private var hoverPreviewPath
    private var active: Bool { appState.activeTabID == tab.id }
    private var isHighlighted: Bool {
        // The path is only built for snapshots.
        hovering || (hoverPreviewPath != nil && hoverPreviewPath == appState.tabPath(tab))
    }

    var body: some View {
        HStack(spacing: 2) {
            Button { appState.selectTab(tab.id) } label: {
                HStack(spacing: 8) {
                    SidebarSymbolIcon(symbol: tab.isStartPage ? "plus.square" : "folder", isEmphasized: active, compact: true)
                    Text(appState.tabTitle(tab))
                        .font(.system(size: 13, weight: active ? .semibold : .regular))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, minHeight: SidebarMetrics.rowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowPressStyle(isPressed: $isPressed))
            .accessibilityAddTraits(active ? .isSelected : [])
            .padding(.trailing, 4)

            if appState.canPinTabFolder(tab) {
                pinButton
            }

            Button { appState.closeTab(tab.id) } label: {
                // Same size and column as the section's + button.
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .medium))
                    .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                    .contentShape(Circle())
            }
            .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
            // On hover only, the active tab too: at rest the list is names alone.
            .opacity(isHighlighted ? 1 : 0)
            .help(appState.localized(.closeTab))
            .accessibilityLabel(appState.localized(.closeTab))
        }
        .foregroundStyle(LightboxColorTokens.primaryText)
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .sidebarRowSurface(isHovering: isHighlighted, isPressed: isPressed, isActive: active, isDropTarget: fileDropTargetID == tab.id)
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: active)
        .onHover { hovering = $0 }
        .help(appState.tabPath(tab))
        .contextMenu { TabContextMenu(tab: tab) }
        .onDrop(of: [UTType(exportedAs: LightboxPasteboardTypes.internalAssetDragIdentifier)], delegate: TabAssetDropDelegate(targetTabID: tab.id, fileDropTargetID: $fileDropTargetID, appState: appState))
    }

    /// Pins the tab's folder, with the same mark as the folder rows.
    private var pinButton: some View {
        let isPinned = appState.isFolderPinned(tab.folderURL)
        let label = appState.localized(isPinned ? .unpinFolder : .pinCurrentPath)
        return Button {
            withAnimation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion)) {
                appState.toggleTabFolderPin(tab.id)
            }
        } label: {
            Image(systemName: isPinned ? "pin.fill" : "pin")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isPinned ? LightboxColorTokens.secondaryText : LightboxColorTokens.mutedText)
                .frame(width: SidebarMetrics.accessorySize, height: SidebarMetrics.accessorySize)
                .contentShape(Circle())
        }
        .buttonStyle(LightboxButtonHoverStyle(shape: Circle()))
        .opacity(isHighlighted ? 1 : 0)
        .help(label)
        .accessibilityLabel(label)
    }
}

/// Reports a row button's press to the row, which draws the feedback across its
/// whole width. Dims when disabled, as the plain style does.
struct SidebarRowPressStyle: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        SidebarRowPressBody(configuration: configuration, isPressed: $isPressed)
    }
}

private struct SidebarRowPressBody: View {
    let configuration: ButtonStyle.Configuration
    @Binding var isPressed: Bool
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.5)
            .onChange(of: configuration.isPressed) { isPressed = configuration.isPressed }
            .onDisappear { isPressed = false }
    }
}

/// The one hover, press and active treatment of every sidebar row.
private struct SidebarRowSurface: ViewModifier {
    @Environment(\.sidebarReorderPressed) private var reorderPressed
    var isHovering: Bool
    var buttonPressed: Bool
    private var isPressed: Bool { buttonPressed || reorderPressed }
    var isActive: Bool
    var isDropTarget: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var tintOpacity: Double {
        // The active row already has a fill; pressing deepens it one step.
        if isActive { return isPressed ? LightboxControlMetrics.hoverOpacity : 0 }
        if isPressed { return LightboxControlMetrics.pressedOpacity }
        return isHovering ? LightboxSelectionTokens.hoverFillOpacity : 0
    }

    func body(content: Content) -> some View {
        content
            .background {
                let shape = RoundedRectangle(cornerRadius: RadiusTokens.control, style: .continuous)
                if isDropTarget {
                    // A graphite fill alone reads as a second active tab; the stroke
                    // marks the drop, matching the header path segments.
                    LightboxSelectionSurface(
                        shape: shape,
                        fillOpacity: LightboxSelectionTokens.dropFillOpacity,
                        strokeOpacity: LightboxSelectionTokens.emphasisStrokeOpacity,
                        lineWidth: LightboxSelectionTokens.emphasisLineWidth
                    )
                } else {
                    ZStack {
                        shape.fill(LightboxColorTokens.navigationSelection).opacity(isActive ? 1 : 0)
                        shape.fill(LightboxColorTokens.primaryText.opacity(tintOpacity))
                    }
                }
            }
            .scaleEffect(isPressed && !reduceMotion ? 0.985 : 1)
            .animation(MotionTokens.ifAllowed(MotionTokens.press(isPressed), reduceMotion: reduceMotion), value: isPressed)
            .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isHovering)
    }
}

extension EnvironmentValues {
    /// A folder or tab row drawn as hovered, for snapshots that have no pointer.
    @Entry var sidebarHoverPreviewPath: String?
}

extension View {
    fileprivate func sidebarRowSurface(
        isHovering: Bool, isPressed: Bool, isActive: Bool = false, isDropTarget: Bool = false
    ) -> some View {
        modifier(SidebarRowSurface(isHovering: isHovering, buttonPressed: isPressed, isActive: isActive, isDropTarget: isDropTarget))
    }
}

/// Section headers and folder rows share one disclosure mark.
struct SidebarDisclosureChevron: View {
    var isOpen: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(LightboxColorTokens.mutedText)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .animation(MotionTokens.ifAllowed(MotionTokens.quick, reduceMotion: reduceMotion), value: isOpen)
    }
}

/// Which hairlines a nested folder row draws, and which of them lie on the way
/// from the section's root to the current folder.
struct SidebarTreeGuide: Equatable {
    /// An ancestor's rail beside this row: ended, continuing, or continuing
    /// towards the current folder further down.
    enum Rail: Equatable { case none, faint, active }
    /// This row against the branch: off it, above the sibling that leads to the
    /// current folder, or that sibling itself.
    enum Branch: Equatable { case off, passing, target }

    /// One entry per level above this row's own rail, outermost first.
    var ancestors: [Rail] = []
    var isLast = true
    var branch = Branch.off

    /// Limit just the drawing depth. Navigation still uses the full path.
    static func visibleDepth(_ depth: Int, sidebarWidth: CGFloat) -> Int {
        let space = sidebarWidth - 2 * SidebarMetrics.horizontalInset - SidebarMetrics.minimumFolderWidth
        return min(depth, Int(max(0, space) / SidebarMetrics.treeIndent))
    }

    /// The rail under the parent icon.
    static func railX(level: Int) -> CGFloat {
        CGFloat(level) * SidebarMetrics.treeIndent + 8 + SidebarMetrics.guideInset
    }

    /// The fill fades in place. Keep the entire elbow clear even mid-transition.
    static func elbowEnd(depth: Int) -> CGFloat {
        CGFloat(depth) * SidebarMetrics.treeIndent - 1
    }

    /// When several levels share the final column, keep its rail continuous
    /// until the last visible descendant or sibling.
    func continuation(at depth: Int, childRail: Rail) -> Rail {
        let shared = ancestors.dropFirst(depth - 1)
        if childRail == .active || shared.contains(.active) || (!isLast && branch == .passing) { return .active }
        return childRail == .faint || !isLast || shared.contains(.faint) ? .faint : .none
    }

    static func leads(_ path: String, to current: String?) -> Bool {
        guard let current else { return false }
        return current == path || current.hasPrefix(path + "/")
    }

    /// The guide of child `index`, whose `activeIndex` sibling leads to the current folder.
    func child(parentDepth: Int, index: Int, count: Int, activeIndex: Int?) -> Self {
        var rails = ancestors
        // A depth-0 row has no rail of its own to carry past its children.
        if parentDepth > 0 {
            rails.append(isLast ? .none : branch == .passing ? .active : .faint)
        }
        let branch: Branch = activeIndex.map { index < $0 ? .passing : index == $0 ? .target : .off } ?? .off
        return Self(ancestors: rails, isLast: index == count - 1, branch: branch)
    }
}

/// A rail under the parent's icon with a rounded elbow to each child's. The last
/// child's rail ends in its elbow.
private struct SidebarTreeGuideLines: View {
    var guide: SidebarTreeGuide
    var depth: Int
    var childRail: SidebarTreeGuide.Rail

    var body: some View {
        let x = SidebarTreeGuide.railX(level: depth - 1)
        let continuation = guide.continuation(at: depth, childRail: childRail)
        ZStack {
            ForEach(Array(guide.ancestors.prefix(depth - 1).enumerated()), id: \.offset) { level, rail in
                if rail != .none {
                    SidebarGuideStroke(segment: .rail, x: SidebarTreeGuide.railX(level: level), isActive: rail == .active)
                }
            }
            if continuation != .none {
                SidebarGuideStroke(segment: .tail, x: x, isActive: continuation == .active)
            }
            SidebarGuideStroke(segment: .stem, x: x, isActive: guide.branch != .off || continuation == .active)
            SidebarGuideStroke(segment: .elbow(end: SidebarTreeGuide.elbowEnd(depth: depth)),
                               x: x, isActive: guide.branch == .target)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct SidebarGuideStroke: View {
    var segment: SidebarGuideShape.Segment
    var x: CGFloat
    var isActive: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = SidebarGuideShape(segment: segment, x: x)
        ZStack {
            shape.stroke(LightboxColorTokens.glyph.opacity(colorScheme == .dark ? 0.4 : 0.32), lineWidth: 0.75)
                .opacity(isActive ? 0 : 1)
            shape.stroke(LightboxColorTokens.secondaryText.opacity(0.55), lineWidth: 1)
                .opacity(isActive ? 1 : 0)
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isActive)
    }
}

/// One piece of a row's guide. The rect is the row plus the gap above it.
private struct SidebarGuideShape: Shape {
    enum Segment {
        /// Past the whole row.
        case rail
        /// From the top to where the elbow turns, and on from there.
        case stem, tail
        case elbow(end: CGFloat)
    }

    var segment: Segment
    var x: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius: CGFloat = 5
        let mid = rect.maxY - SidebarMetrics.rowHeight / 2
        var path = Path()
        switch segment {
        case .rail:
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        case .stem:
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: mid - radius))
        case .tail:
            path.move(to: CGPoint(x: x, y: mid - radius))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        case .elbow(let end):
            path.move(to: CGPoint(x: x, y: mid - radius))
            path.addQuadCurve(to: CGPoint(x: x + radius, y: mid), control: CGPoint(x: x, y: mid))
            path.addLine(to: CGPoint(x: max(end, x + radius), y: mid))
        }
        return path
    }
}
