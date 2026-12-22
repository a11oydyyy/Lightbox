import AppKit
import QuartzCore
import SwiftUI

/// All primary header hit targets live in the same AppKit titlebar accessory view.
@MainActor
final class NativeNavigationBar: NSView, NSSearchFieldDelegate, NSMenuItemValidation, NSPopoverDelegate {
    private let appState: AppState
    private let back = HeaderIconButton()
    private let forward = HeaderIconButton()
    private let up = HeaderIconButton()
    private let search = HeaderIconButton()
    private let filterButton = HeaderIconButton()
    /// One per opening: a closing popover fades on its own, so pressing the
    /// button again during the fade opens the next one at once.
    private(set) var filterPopover = NSPopover()
    private var closingFilterPopovers: [NSPopover] = []
    nonisolated(unsafe) private var filterPopoverMonitor: Any?
    private var shownFilterSymbol = "line.3.horizontal.decrease"
    private let titleButton = HeaderIconButton()
    private let activity = NSView()
    private let activityLabel = NativeProgressLabel()
    private let noticeButton = HeaderIconButton()
    private var presentedNoticeID: InlineNotice.ID?
    private var lastActivityVisible: Bool?
    private var isFadingActivity = false
    private var activityTransitionGeneration = 0
    private let ancestors = BreadcrumbPathControl()
    private let pathField = HeaderPathFieldView()
    private var editor: NSTextField { pathField.textField }
    private let searchField = NSSearchField()
    private let selectionHost: NSHostingView<NativeHeaderPanel>
    private let transferHost: NSHostingView<NativeHeaderPanel>
    // Mutated only on the main actor; deinit only releases the opaque event token.
    nonisolated(unsafe) private var outsideClickMonitor: Any?
    private var pathSubmissionTask: Task<Void, Never>?
    private var pathEditingSession = UUID()
    private var editingPath = false {
        didSet {
            appState.editingHeaderPath = editingPath
            if oldValue && !editingPath {
                pathSubmissionTask?.cancel()
                appState.cancelPendingFolderPath()
            }
        }
    }
    private var searching = false
    private var shownSearchSymbol = "magnifyingglass"
    private var lastSearchGeneration: Int
    private var lastPathGeneration: Int
    private var lastPath: String = ""
    private var lastViewingTrash = false
    private var lastChromeVisible: Bool?
    private var lastSidebarCollapsed: Bool?
    private var lastLayoutSearching: Bool?
    private var lastActiveTabID: UUID?
    private var layoutTargets: [ObjectIdentifier: NSRect] = [:]
    /// Title, scan progress and breadcrumbs fade as one group.
    private let locationSlot = HeaderSlotView()
    private var presentedTargets: [ObjectIdentifier: Bool] = [:]
    private var hasLaidOutControls = false
    private var allCrumbs: [PathBreadcrumb] = []
    /// First crumb shown; earlier ones collapse into a leading ellipsis.
    private var shownCrumbStart = 0

    init(appState: AppState) {
        self.appState = appState
        lastSearchGeneration = appState.searchFocusGeneration
        searching = !appState.searchText.isEmpty
        lastPathGeneration = appState.goToFolderFocusGeneration
        selectionHost = NSHostingView(rootView: NativeHeaderPanel(appState: appState, kind: .selection))
        transferHost = NSHostingView(rootView: NativeHeaderPanel(appState: appState, kind: .transfer))
        super.init(frame: .zero)
        activityLabel.presentationSizeChanged = { [weak self] in self?.needsLayout = true }
        for (button, symbol, action) in [
            (back, "chevron.left", #selector(goBack)),
            (forward, "chevron.right", #selector(goForward)),
            (up, "chevron.up", #selector(goUp)),
            (search, "magnifyingglass", #selector(showSearch)),
            (filterButton, "line.3.horizontal.decrease", #selector(toggleFilterPanel))
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: LightboxControlMetrics.iconSize, weight: .regular))
            button.focusRingType = .none
            button.isBordered = false
            button.bezelStyle = .texturedRounded
            button.imagePosition = .imageOnly
            button.target = self
            button.action = action
            addSubview(button)
        }
        titleButton.focusRingType = .none
        titleButton.isBordered = false
        titleButton.font = .systemFont(ofSize: 14, weight: .semibold)
        titleButton.lineBreakMode = .byTruncatingMiddle
        titleButton.target = self
        titleButton.action = #selector(beginPathEditing)
        addSubview(locationSlot)
        locationSlot.addSubview(titleButton)
        activity.wantsLayer = true
        activityLabel.font = titleButton.font
        activityLabel.textColor = .labelColor
        activityLabel.alignment = .center
        activityLabel.lineBreakMode = .byClipping
        activityLabel.maximumNumberOfLines = 1
        activityLabel.addGestureRecognizer(NSClickGestureRecognizer(target: self, action: #selector(editNoticePath)))
        activity.addSubview(activityLabel)
        noticeButton.isBordered = false
        noticeButton.focusRingType = .none
        noticeButton.font = titleButton.font
        noticeButton.contentTintColor = NSColor(LightboxColorTokens.accent)
        noticeButton.target = self
        noticeButton.action = #selector(performNoticeAction)
        noticeButton.isHidden = true
        activity.addSubview(noticeButton)
        locationSlot.addSubview(activity)
        ancestors.focusRingType = .none
        ancestors.pathStyle = .standard
        ancestors.backgroundColor = .clear
        ancestors.font = .systemFont(ofSize: 11)
        ancestors.target = self
        ancestors.action = #selector(openAncestor)
        locationSlot.addSubview(ancestors)
        editor.delegate = self
        pathField.isHidden = true
        addSubview(pathField)
        prepareFilterPopover()
        searchField.focusRingType = .none
        searchField.delegate = self
        searchField.font = .systemFont(ofSize: 12)
        searchField.sendsSearchStringImmediately = true
        searchField.isHidden = true
        addSubview(searchField)
        selectionHost.sizingOptions = [.intrinsicContentSize]
        transferHost.sizingOptions = []
        addSubview(selectionHost)
        addSubview(transferHost)
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        outsideClickMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        guard let window else {
            if editingPath { editingPath = false }
            closeFilterPopover()
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(closeHeaderEditors), name: NSWindow.didResignKeyNotification, object: window)
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            guard let self else { return event }
            if self.editingPath && !self.isEventInPathField(event) {
                self.cancelPathEditing()
            }
            // Filtering keeps the search open: closing it would move the
            // filter button out from under the pointer and its popover.
            if self.searching && !self.isEvent(event, in: self.searchField) && !self.isEvent(event, in: self.filterButton)
                && !(self.filterPopover.isShown && event.window !== self.window) {
                self.closeSearch()
            }
            if self.showHeaderContextMenu(for: event) { return nil }
            return event
        }
    }

    private func isEvent(_ event: NSEvent, in view: NSView) -> Bool {
        event.window === window && view.bounds.contains(view.convert(event.locationInWindow, from: nil))
    }

    private func isEventInPathField(_ event: NSEvent) -> Bool {
        event.window === window && pathField.pill.contains(convert(event.locationInWindow, from: nil))
    }

    // 原生標題列與下方拖曳區共用相同的右鍵選單。
    private func showHeaderContextMenu(for event: NSEvent) -> Bool {
        guard !isHidden, !appState.hasActiveOverlay, let window, event.window === window,
              event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        else { return false }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        let topInset = window.frame.maxY - screenPoint.y
        // Leave the native window controls and sidebar toggle to AppKit.
        guard topInset >= 0, topInset < LightboxControlMetrics.headerHeight,
              screenPoint.x - window.frame.minX >= 152 else { return false }
        if editingPath && isEventInPathField(event) { return false }
        if searching && searchField.bounds.contains(searchField.convert(event.locationInWindow, from: nil)) { return false }
        guard let menu = titleButton.menu else { return false }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
        return true
    }

    deinit {
        pathSubmissionTask?.cancel()
        if let monitor = outsideClickMonitor { NSEvent.removeMonitor(monitor) }
        if let monitor = filterPopoverMonitor { NSEvent.removeMonitor(monitor) }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func cancelPathEditing() {
        guard editingPath else { return }
        editingPath = false
        if editor.currentEditor() != nil { window?.makeFirstResponder(nil) }
        needsLayout = true
    }

    private func closeSearch() {
        guard searching else { return }
        searching = false
        if searchField.currentEditor() != nil { window?.makeFirstResponder(nil) }
        needsLayout = true
    }

    @objc private func closeHeaderEditors() {
        cancelPathEditing()
        // The filter popover takes key while it is used; the search stays.
        if !filterPopover.isShown { closeSearch() }
    }

    @objc private func toggleFilterPanel() {
        appState.showsAttributeFilterPanel.toggle()
        syncFilterPopover()
    }

    /// `showsAttributeFilterPanel` drives the popover, so the menu command
    /// (⌥⌘F) and the button open and close the same one.
    private func syncFilterPopover() {
        let wanted = appState.showsAttributeFilterPanel && window != nil && appState.canShowAttributeFilterPanel
        guard wanted else {
            closeFilterPopover()
            if appState.showsAttributeFilterPanel && window != nil { appState.showsAttributeFilterPanel = false }
            return
        }
        guard !filterPopover.isShown else { return }
        layoutSubtreeIfNeeded()
        let content = NSHostingController(rootView: NativeHeaderPanel(appState: appState, kind: .filter))
        content.sizingOptions = .preferredContentSize
        filterPopover.contentViewController = content
        filterPopover.show(relativeTo: filterButton.bounds, of: filterButton, preferredEdge: .maxY)
        filterButton.isShowingPanel = filterPopover.isShown
        watchForFilterPopoverDismissal()
    }

    /// A transient popover swallows the click on its own button, which left the
    /// button dead while the panel was open. Lightbox decides instead: a click
    /// elsewhere closes the panel and still lands, Escape closes it, and the
    /// button only ever runs its action.
    private func prepareFilterPopover() {
        filterPopover.behavior = .applicationDefined
        // The panel's tint reaches the arrow, so both are one surface.
        filterPopover.hasFullSizeContent = true
        filterPopover.delegate = self
    }

    private func watchForFilterPopoverDismissal() {
        guard filterPopover.isShown, filterPopoverMonitor == nil else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(dismissFilterPanel), name: NSApplication.didResignActiveNotification, object: nil)
        filterPopoverMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.filterPopover.isShown else { return event }
            let isInPanel = event.window === self.filterPopover.contentViewController?.view.window
            if event.type == .keyDown {
                guard event.keyCode == 53, isInPanel || event.window === self.window else { return event }
                self.dismissFilterPanel()
                return nil
            }
            if !isInPanel, !self.isEvent(event, in: self.filterButton) { self.dismissFilterPanel() }
            return event
        }
    }

    @objc private func dismissFilterPanel() {
        appState.showsAttributeFilterPanel = false
        closeFilterPopover()
    }

    private func closeFilterPopover() {
        guard filterPopover.isShown else { return }
        let closing = filterPopover
        retireFilterPopover()
        closing.close()
    }

    /// Hands the popover over to its closing fade and readies the next one.
    private func retireFilterPopover() {
        if let monitor = filterPopoverMonitor { NSEvent.removeMonitor(monitor) }
        filterPopoverMonitor = nil
        NotificationCenter.default.removeObserver(self, name: NSApplication.didResignActiveNotification, object: nil)
        filterButton.isShowingPanel = false
        closingFilterPopovers.append(filterPopover)
        let next = NSPopover()
        next.animates = filterPopover.animates
        filterPopover = next
        prepareFilterPopover()
    }

    /// Closed by the system, not by `closeFilterPopover`.
    func popoverWillClose(_ notification: Notification) {
        guard notification.object as? NSPopover === filterPopover else { return }
        retireFilterPopover()
        if appState.showsAttributeFilterPanel { appState.showsAttributeFilterPanel = false }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let popover = notification.object as? NSPopover else { return }
        popover.contentViewController = nil
        closingFilterPopovers.removeAll { $0 === popover }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(pinPath) { return appState.canPinCurrentPath }
        return true
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }

    private func label(_ button: NSButton, _ text: String) {
        button.toolTip = text
        button.setAccessibilityLabel(text)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard lastChromeVisible != false, !appState.hasActiveOverlay else { return nil }
        return super.hitTest(point)
    }

    override func mouseUp(with event: NSEvent) {
        // 標題列空白處的雙擊縮放交給 AppKit，只轉送單擊。
        guard event.clickCount < 2 else { return }
        super.mouseUp(with: event)
    }

    private func updateChromeVisibility(_ visible: Bool) {
        guard lastChromeVisible != visible else { return }
        NativeChromeTransition.apply(to: self, visible: visible, wasVisible: lastChromeVisible)
        lastChromeVisible = visible
    }

    func refresh() {
        updateChromeVisibility(appState.isOverlayChromeVisible)
        label(back, appState.localized(.goBack))
        label(forward, appState.localized(.goForward))
        label(up, appState.localized(.goToParentFolder))
        label(search, appState.localized(.search))
        back.isEnabled = appState.canGoBack
        forward.isEnabled = appState.canGoForward
        up.isEnabled = appState.canOpenParentFolder
        let startPage = appState.isShowingStartPage
        if lastActiveTabID != appState.activeTabID {
            lastActiveTabID = appState.activeTabID
            cancelPathEditing()
            if appState.searchText.isEmpty { closeSearch() }
        }
        let path = startPage ? "" : appState.currentFolderURL.path
        let pathChanged = path != lastPath
        if pathChanged {
            lastPath = path
            editingPath = false
        }
        let breadcrumbsChanged = pathChanged || lastViewingTrash != appState.isViewingTrash
        // Building breadcrumbs resolves the volume name. Reuse that navigation
        // snapshot during scan progress, selection and every thumbnail-size tick.
        let crumbs = breadcrumbsChanged && !startPage && !appState.isViewingTrash ? appState.breadcrumbs : []
        let folderTitle = path == "/"
            ? (crumbs.last?.title ?? ancestors.pathItems.last?.title ?? appState.currentPathTitle)
            : appState.currentFolderSegmentTitle
        titleButton.title = startPage ? appState.localized(.newTab) : appState.isViewingTrash ? appState.localized(.trash) : folderTitle
        titleButton.contentTintColor = .labelColor
        activityLabel.font = titleButton.font
        titleButton.toolTip = appState.isViewingTrash ? nil : path
        titleButton.setAccessibilityLabel(titleButton.title)
        updateActivity(appState.navigationActivityText, notice: appState.headerNotice)
        if breadcrumbsChanged {
            lastViewingTrash = appState.isViewingTrash
            // NSPathControl.url derives names/icons with synchronous volume
            // queries (statfs can stall removable/network storage). We already
            // have each segment's title and URL. Bridge explicit component cells
            // to path items, whose URL is read-only, without auto-resolving paths.
            allCrumbs = crumbs
            showCrumbs(from: 0)
            let menu = NSMenu()
            for crumb in crumbs {
                let item = NSMenuItem(title: crumb.title, action: #selector(openPathMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = crumb.url
                menu.addItem(item)
            }
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for (title, action) in [(appState.localized(.copyPath), #selector(copyPath)), (appState.localized(.showInFinder), #selector(revealCurrentFolder)), (appState.localized(.pinCurrentPath), #selector(pinPath))] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            titleButton.menu = menu
        }
        if startPage || appState.isViewingTrash { titleButton.menu = nil }
        if startPage { closeSearch() }
        titleButton.isEnabled = !startPage && appState.canEditFolderPath && appState.navigationActivityText == nil
        ancestors.toolTip = path
        ancestors.setAccessibilityLabel(appState.localized(.path))
        editor.placeholderString = appState.localized(.folderPathPlaceholder)
        editor.setAccessibilityLabel(appState.localized(.folderPathPlaceholder))
        searchField.placeholderString = appState.localized(.search)
        searchField.setAccessibilityLabel(appState.localized(.search))
        if searchField.stringValue != appState.searchText { searchField.stringValue = appState.searchText }
        // Graphite alone is close to the idle gray, so an active search also
        // switches to the filled symbol.
        let searchSymbol = appState.searchText.isEmpty ? "magnifyingglass" : "magnifyingglass.circle.fill"
        if searchSymbol != shownSearchSymbol {
            shownSearchSymbol = searchSymbol
            search.image = NSImage(systemSymbolName: searchSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: LightboxControlMetrics.iconSize, weight: .regular))
        }
        search.contentTintColor = appState.searchText.isEmpty ? .secondaryLabelColor : NSColor(LightboxColorTokens.accent)
        search.toolTip = appState.searchText.isEmpty ? appState.localized(.search) : "\(appState.localized(.search)): \(appState.searchText)"
        // As search: a filled, accented symbol while filters are on.
        let filtering = appState.isFilteringAssets
        let filterSymbol = filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
        if filterSymbol != shownFilterSymbol {
            shownFilterSymbol = filterSymbol
            filterButton.image = NSImage(systemSymbolName: filterSymbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: LightboxControlMetrics.iconSize, weight: .regular))
        }
        filterButton.contentTintColor = filtering ? NSColor(LightboxColorTokens.accent) : .secondaryLabelColor
        let filterText = FilterText(appState.appLanguage)
        var labels: [String] = []
        if case .tag(let tag) = appState.selectedFilter { labels.append(tag) }
        if filtering && appState.attributeFilter.isActive { labels.append(filterText.chip(appState.attributeFilter)) }
        let description = labels.joined(separator: " · ")
        label(filterButton, labels.isEmpty ? filterText.title : "\(filterText.title): \(description)")
        // Not from inside this pass: SwiftUI calls it during view updates.
        if filterPopover.isShown != appState.showsAttributeFilterPanel
            || (appState.showsAttributeFilterPanel && !appState.canShowAttributeFilterPanel) {
            DispatchQueue.main.async { [weak self] in self?.syncFilterPopover() }
        }
        if lastSearchGeneration != appState.searchFocusGeneration {
            lastSearchGeneration = appState.searchFocusGeneration
            showSearch()
        }
        if lastPathGeneration != appState.goToFolderFocusGeneration {
            lastPathGeneration = appState.goToFolderFocusGeneration
            beginPathEditing()
        }
        needsLayout = true
    }

    private func updateActivity(_ text: String?, notice: InlineNotice?) {
        let involvesNotice = presentedNoticeID != nil || notice != nil
        presentedNoticeID = notice?.id
        noticeButton.isEnabled = notice?.action != nil
        // While fading out, the old words keep their color and button.
        if text != nil {
            activityLabel.textColor = notice?.kind == .error ? .systemRed : titleButton.contentTintColor
            noticeButton.title = notice?.action?.title ?? ""
            noticeButton.isHidden = notice?.action == nil
        }
        let visible = text != nil
        if let text, lastActivityVisible == true, !isFadingActivity,
           text != activityLabel.stringValue,
           involvesNotice || (!NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
               && Self.caption(text) != Self.caption(activityLabel.stringValue)) {
            // A new phase (copying → copied) crossfades; counts roll.
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.22
            activityLabel.layer?.add(fade, forKey: "phase")
        }
        if let text {
            activityLabel.setText(text, animated: !involvesNotice && lastActivityVisible == true && !isFadingActivity)
            activityLabel.toolTip = notice?.detail ?? text
        } else {
            activityLabel.cancelPendingUpdates()
        }
        guard lastActivityVisible != visible else { return }
        let animated = lastActivityVisible != nil && window != nil
            && (involvesNotice || !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        lastActivityVisible = visible
        isFadingActivity = animated
        activityTransitionGeneration &+= 1
        let generation = activityTransitionGeneration
        titleButton.isHidden = false
        activity.isHidden = false
        titleButton.setAccessibilityHidden(visible)
        activity.setAccessibilityHidden(!visible)
        activityLabel.setAccessibilityHidden(!visible)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? 0.20 : 0
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            titleButton.animator().alphaValue = visible ? 0 : 1
            activity.animator().alphaValue = visible ? 1 : 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.activityTransitionGeneration == generation else { return }
                self.isFadingActivity = false
                self.needsLayout = true
            }
        }
    }

    private static func caption(_ text: String) -> String {
        text.replacingOccurrences(of: "[0-9][0-9,]*", with: "#", options: .regularExpression)
    }


    override func layout() {
        super.layout()
        let collapsed = appState.sidebarCollapsed
        // Opening or closing search re-centers the title; glide it like a sidebar toggle.
        let searchToggled = lastLayoutSearching != nil && lastLayoutSearching != searching
        let animated = ((lastSidebarCollapsed != nil && lastSidebarCollapsed != collapsed) || searchToggled)
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        lastSidebarCollapsed = collapsed
        lastLayoutSearching = searching
        NSAnimationContext.runAnimationGroup { context in
            context.duration = animated ? MotionTokens.sidebarChromeDurationSeconds : 0
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.33, 0, 0.2, 1)
            layoutControls(animated: animated)
        }
    }

    private func place(_ view: NSView, at frame: NSRect, animated: Bool) {
        let target = frame.offsetBy(dx: 0, dy: 4)
        let id = ObjectIdentifier(view)
        // Repeated SwiftUI refreshes must not snap an in-flight native animation.
        guard layoutTargets[id] != target else { return }
        layoutTargets[id] = target
        if animated { view.animator().frame = target }
        else { view.frame = target }
    }

    private var showsSelection: Bool {
        appState.showsHeaderSelection
    }

    private func layoutControls(animated: Bool) {
        let windowWidth = window?.frame.width ?? (bounds.width + 152)
        let origin = convert(.zero, to: nil).x
        let galleryInset: CGFloat = appState.sidebarCollapsed ? 0 : appState.sidebarWidth + 18
        let leading = max(0, galleryInset - origin)
        // A passing notice takes the selection's place until it leaves.
        let selecting = showsSelection && !(appState.headerNotice != nil && appState.transientNotice != nil)
        let hasTransfer = appState.showsTransferProgress
        // Selection only swaps the center slot; navigation and search stay put.
        for (index, button) in [back, forward, up].enumerated() {
            place(button, at: NSRect(x: leading + CGFloat(index) * 32, y: 6, width: LightboxControlMetrics.iconButtonSize, height: LightboxControlMetrics.iconButtonSize), animated: animated)
        }
        // Match the trailing icon center to the 26-point top inset.
        let right = bounds.width - 8 - (hasTransfer ? 44 : 0)
        place(search, at: NSRect(x: right - 34, y: 6, width: 32, height: 32), animated: animated)
        let center = (windowWidth + galleryInset) / 2 - origin
        let leftEdge = leading + 108
        // 預留緊湊選取列的空間，避免選取變動時搜尋框左右跳動。
        let filterWidth = LightboxControlMetrics.iconButtonSize
        let searchLimit = right - leftEdge - 288 - 12 - filterWidth - 4
        let searchWidth = min(200, max(120, min(right - center - 114, searchLimit)))
        place(searchField, at: NSRect(x: right - searchWidth - 4, y: 8, width: searchWidth, height: 28), animated: animated)
        // Filter stays directly left of the search button or the open field.
        let filterX = (searching ? right - searchWidth - 4 : right - 34) - filterWidth
        place(filterButton, at: NSRect(x: filterX, y: 6, width: LightboxControlMetrics.iconButtonSize, height: LightboxControlMetrics.iconButtonSize), animated: animated)
        let rightEdge = filterX - 12
        let available = max(0, rightEdge - leftEdge)
        // 先保持圖庫中線。搜尋展開且兩側空間不對稱時，長路徑才向空側延伸。
        let halfWidth = max(0, min(center - leftEdge, rightEdge - center))
        let location = NSRect(x: center - halfWidth, y: 0, width: halfWidth * 2, height: 44)
        func locationX(_ width: CGFloat) -> CGFloat {
            max(leftEdge, min(center - width / 2, rightEdge - width))
        }
        let editorMax = min(available, 560)
        let titleWidth = min(editorMax, ceil((titleButton.title as NSString).size(withAttributes: [
            .font: titleButton.font ?? NSFont.systemFont(ofSize: 14, weight: .semibold)
        ]).width) + 20)
        let titleFrame = NSRect(x: locationX(titleWidth), y: ancestors.pathItems.isEmpty ? 10 : 0, width: titleWidth, height: 23)
        place(titleButton, at: titleFrame, animated: animated)
        // Give progress its full text width instead of the symmetric title limit.
        let buttonWidth = noticeButton.isHidden ? 0 : min(available, ceil(noticeButton.intrinsicContentSize.width) + 12)
        let gap = buttonWidth > 0 ? min(4, available - buttonWidth) : 0
        activityLabel.availableWidth = floor(available - buttonWidth - gap)
        let labelWidth = min(activityLabel.availableWidth, ceil(activityLabel.intrinsicContentSize.width))
        let activityWidth = labelWidth + gap + buttonWidth
        let activityX = locationX(activityWidth)
        place(activity, at: NSRect(x: activityX, y: ancestors.pathItems.isEmpty ? 10 : 0, width: activityWidth, height: 23), animated: animated)
        let labelFrame = NSRect(x: 0, y: 2, width: labelWidth, height: 19)
        if activityLabel.frame != labelFrame { activityLabel.frame = labelFrame }
        let buttonFrame = NSRect(x: labelWidth + gap, y: 0, width: buttonWidth, height: 23)
        if noticeButton.frame != buttonFrame { noticeButton.frame = buttonFrame }
        let fittingStart = crumbStart(fitting: available)
        if fittingStart != shownCrumbStart { showCrumbs(from: fittingStart) }
        let ancestorWidth = min(available, ancestors.pathItems.reduce(CGFloat(0)) { $0 + Self.crumbWidth($1.title) })
        place(ancestors, at: NSRect(x: locationX(ancestorWidth), y: 23, width: ancestorWidth, height: 19), animated: animated)
        // The path editor hugs its text, centered on the title's axis. The
        // field itself keeps the widest width, so only the fill around it grows.
        let editorText = editor.currentEditor()?.string ?? editor.stringValue
        let textWidth = (editorText as NSString).size(withAttributes: [.font: HeaderPathFieldView.font]).width
        let editorWidth = min(editorMax, max(titleWidth, ceil(textWidth) + 32))
        pathField.textWidth = max(0, editorMax - 20)
        titleButton.isHidden = lastActivityVisible == true && !isFadingActivity
        activity.isHidden = lastActivityVisible != true && !isFadingActivity
        ancestors.isHidden = ancestors.pathItems.isEmpty
        // Center the selection where the title sits; widen toward the free
        // space between the controls only when the symmetric slot is too narrow.
        let selectionWidth = ceil(selectionHost.intrinsicContentSize.width)
        let selectionFrame = selectionWidth > 0 && selectionWidth <= location.width
            ? location
            : NSRect(x: leftEdge, y: 0, width: max(0, rightEdge - leftEdge), height: 44)
        place(selectionHost, at: selectionFrame, animated: animated)
        if locationSlot.frame != bounds { locationSlot.frame = bounds }

        let fades = hasLaidOutControls && window != nil
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        hasLaidOutControls = true
        setPresented(locationSlot, !selecting && !editingPath, animated: fades)
        layoutPathField(collapsed: titleFrame, expanded: NSRect(x: locationX(editorWidth), y: titleFrame.minY, width: editorWidth, height: titleFrame.height),
                        presented: !selecting && editingPath, animated: fades)
        setPresented(selectionHost, selecting, animated: fades)
        setPresented(search, !searching && !appState.isShowingStartPage, animated: fades)
        setPresented(searchField, searching, animated: fades)
        setPresented(filterButton, !appState.isShowingStartPage, animated: fades)
        transferHost.isHidden = !hasTransfer
        place(transferHost, at: NSRect(x: bounds.width - 42, y: 4, width: 40, height: 36), animated: animated)
    }

    /// Opens the path editor out of the title's own frame and folds it back
    /// into it, while it crossfades with the title.
    private func layoutPathField(collapsed: NSRect, expanded: NSRect, presented: Bool, animated: Bool) {
        let collapsed = collapsed.offsetBy(dx: 0, dy: 4)
        let expanded = expanded.offsetBy(dx: 0, dy: 4)
        if pathField.isPresented == presented {
            // Typing and window resizes while open.
            if presented && pathField.pill != expanded { pathField.setPill(expanded, animated: false) }
            return
        }
        pathField.isPresented = presented
        guard animated else {
            if presented { pathField.setPill(expanded, animated: false) }
            pathField.alphaValue = 1
            pathField.isHidden = !presented
            return
        }
        if presented && pathField.isHidden {
            pathField.setPill(collapsed, animated: false)
            pathField.alphaValue = 0
            pathField.isHidden = false
        }
        if presented { pathField.setPill(expanded, animated: true) }
        // The closing text stays put while the fill folds up around the title.
        else { pathField.setPill(collapsed, animated: true, movesText: false) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MotionTokens.headerSwapDurationSeconds
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pathField.animator().alphaValue = presented ? 1 : 0
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let field = self?.pathField, !field.isPresented else { return }
                field.isHidden = true
                field.alphaValue = 1
            }
        }
    }

    /// Crossfades a header element in or out. The view stays in the hierarchy
    /// while fading and is hidden only once the fade-out completes, unless a
    /// newer request presented it again.
    private func setPresented(_ view: NSView, _ presented: Bool, animated: Bool) {
        let id = ObjectIdentifier(view)
        guard presentedTargets[id] != presented else { return }
        presentedTargets[id] = presented
        guard animated else {
            view.alphaValue = 1
            view.isHidden = !presented
            return
        }
        if presented && view.isHidden {
            view.alphaValue = 0
            view.isHidden = false
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = MotionTokens.headerSwapDurationSeconds
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            view.animator().alphaValue = presented ? 1 : 0
        } completionHandler: { [weak self, weak view] in
            Task { @MainActor in
                guard let self, let view, self.presentedTargets[ObjectIdentifier(view)] == false else { return }
                view.isHidden = true
                view.alphaValue = 1
            }
        }
    }

    /// Shows crumbs from `start` on. Hidden leading crumbs collapse into one
    /// "…" item that opens the deepest hidden folder; the title's context menu
    /// still lists every ancestor.
    private func showCrumbs(from start: Int) {
        shownCrumbStart = start
        var shown = Array(allCrumbs.dropFirst(start))
        if start > 0 { shown.insert(PathBreadcrumb(title: "…", url: allCrumbs[start - 1].url), at: 0) }
        let pathControl = NSPathControl()
        if let pathCell = pathControl.cell as? NSPathCell {
            pathCell.pathComponentCells = shown.map { crumb in
                let component = NSPathComponentCell(textCell: crumb.title)
                component.url = crumb.url
                component.attributedStringValue = NSAttributedString(string: crumb.title, attributes: [.font: Self.crumbFont, .foregroundColor: BreadcrumbPathControl.restingColor])
                component.image = nil
                return component
            }
        }
        ancestors.setPathItems(pathControl.pathItems)
    }

    private static let crumbFont = NSFont.systemFont(ofSize: 11)

    private static func crumbWidth(_ title: String) -> CGFloat {
        (title as NSString).size(withAttributes: [.font: crumbFont]).width + 20
    }

    /// The fewest leading crumbs to hide so the rest fit `width` whole,
    /// instead of NSPathControl shrinking every segment to a few letters.
    private func crumbStart(fitting width: CGFloat) -> Int {
        guard allCrumbs.count > 1 else { return 0 }
        var used = allCrumbs.reduce(CGFloat(0)) { $0 + Self.crumbWidth($1.title) }
        var start = 0
        let ellipsis = Self.crumbWidth("…")
        while used + (start > 0 ? ellipsis : 0) > width, start < allCrumbs.count - 1 {
            used -= Self.crumbWidth(allCrumbs[start].title)
            start += 1
        }
        return start
    }

    @objc private func openPathMenuItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        appState.openSidebarFolder(url)
    }
    @objc private func revealCurrentFolder() { appState.revealCurrentFolderInFinder() }
    @objc private func copyPath() { appState.copyCurrentPathToClipboard() }
    @objc private func pinPath() { if appState.canPinCurrentPath { appState.pinCurrentPath() } }
    @objc private func performNoticeAction() {
        guard let notice = appState.headerNotice, notice.id == presentedNoticeID else { return }
        notice.action?.perform()
    }

    @objc private func editNoticePath() {
        guard presentedNoticeID != nil, !appState.isShowingStartPage, !appState.isViewingTrash else { return }
        beginPathEditing()
    }
    @objc private func goBack() { appState.goBack() }
    @objc private func goForward() { appState.goForward() }
    @objc private func goUp() { appState.openParentFolder() }
    @objc private func openAncestor() {
        guard let url = ancestors.clickedPathItem?.url else { return }
        appState.openSidebarFolder(url)
    }
    @objc private func beginPathEditing() {
        guard appState.canEditFolderPath else { return }
        pathSubmissionTask?.cancel()
        appState.cancelPendingFolderPath()
        pathEditingSession = UUID()
        appState.galleryKeyboardFocusID = nil
        if showsSelection { appState.clearSelection() }
        editingPath = true
        editor.stringValue = appState.currentFolderURL.path
        editor.textColor = .labelColor
        editor.toolTip = nil
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(editor)
        editor.selectText(nil)
    }
    @objc private func showSearch() {
        guard appState.canFocusSearch else { return }
        appState.galleryKeyboardFocusID = nil
        searching = true
        editingPath = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        window?.makeFirstResponder(searchField)
    }

    func controlTextDidChange(_ notification: Notification) {
        if notification.object as? NSTextField === searchField { appState.searchText = searchField.stringValue }
        if notification.object as? NSTextField === editor {
            needsLayout = true
            pathSubmissionTask?.cancel()
            appState.cancelPendingFolderPath()
            editor.textColor = .labelColor
            editor.toolTip = nil
        }
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            if control === editor { editingPath = false }
            else if control === searchField {
                searching = false
                searchField.stringValue = ""
                appState.searchText = ""
            }
            window?.makeFirstResponder(nil)
            needsLayout = true
            return true
        }
        if control === editor && commandSelector == #selector(NSResponder.insertNewline(_:)) {
            pathSubmissionTask?.cancel()
            let submittedPath = editor.stringValue
            let session = pathEditingSession
            let state = appState
            pathSubmissionTask = Task { @MainActor [weak self] in
                guard !Task.isCancelled else { return }
                let opened = await state.openFolderPath(submittedPath)
                guard let self, !Task.isCancelled, self.editingPath,
                      self.pathEditingSession == session, self.editor.stringValue == submittedPath else { return }
                if opened == .opened {
                    self.editingPath = false
                    self.window?.makeFirstResponder(nil)
                } else if opened == .unavailable {
                    self.editor.textColor = .systemRed
                    self.editor.toolTip = state.localized(.folderUnavailable)
                    self.pathField.lightboxNudge()
                    InlineNotice.announce(state.localized(.folderUnavailable))
                }
                self.needsLayout = true
            }
            return true
        }
        return false
    }
}

/// The inline path editor: centered text on a soft rounded fill, the header
/// buttons' hover color, with no bezel. A mask cuts the visible `pill` out of
/// the view and morphs with Core Animation, so the field being edited is never
/// resized or moved mid-animation.
final class HeaderPathFieldView: NSView {
    static let font = NSFont.systemFont(ofSize: 13)
    let textField = NSTextField()
    var isPresented = false
    /// The visible fill, in the superview's coordinates.
    private(set) var pill = NSRect.zero
    private var textCenter = NSPoint.zero
    private let pillMask = CALayer()
    /// The text field's own width, independent of the pill's.
    var textWidth: CGFloat = 0 {
        didSet { if textWidth != oldValue { placeText() } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
        pillMask.backgroundColor = NSColor.black.cgColor
        pillMask.cornerRadius = LightboxControlMetrics.cornerRadius
        pillMask.cornerCurve = .continuous
        layer?.mask = pillMask
        textField.isBordered = false
        textField.isBezeled = false
        textField.drawsBackground = false
        textField.focusRingType = .none
        textField.font = Self.font
        textField.textColor = .labelColor
        textField.alignment = .center
        textField.usesSingleLineMode = true
        textField.cell?.wraps = false
        textField.cell?.isScrollable = true
        addSubview(textField)
    }
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = NSColor(LightboxColorTokens.primaryText)
            .withAlphaComponent(LightboxControlMetrics.hoverOpacity).cgColor
    }

    /// Moves the fill to `rect`. The view covers both ends of a morph.
    func setPill(_ rect: NSRect, animated: Bool, movesText: Bool = true) {
        // Mid-morph, carry on from what is on screen. Otherwise the model:
        // the presentation layer still holds the last committed frame.
        let shown = (pillMask.animation(forKey: "morph") == nil ? pillMask : pillMask.presentation() ?? pillMask).frame
        let visible = shown.offsetBy(dx: frame.minX, dy: frame.minY)
        let cover = animated ? rect.union(visible) : rect
        pill = rect
        if movesText { textCenter = NSPoint(x: rect.midX, y: rect.midY) }
        frame = cover
        placeText()
        let target = rect.offsetBy(dx: -cover.minX, dy: -cover.minY)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        pillMask.removeAllAnimations()
        pillMask.frame = target
        CATransaction.commit()
        guard animated else { return }
        let start = visible.offsetBy(dx: -cover.minX, dy: -cover.minY)
        let position = CABasicAnimation(keyPath: "position")
        position.fromValue = NSValue(point: NSPoint(x: start.midX, y: start.midY))
        let size = CABasicAnimation(keyPath: "bounds.size")
        size.fromValue = NSValue(size: start.size)
        let morph = CAAnimationGroup()
        morph.duration = MotionTokens.headerSwapDurationSeconds
        position.duration = morph.duration
        size.duration = morph.duration
        morph.animations = [position, size]
        morph.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        pillMask.add(morph, forKey: "morph")
    }

    private func placeText() {
        let height = ceil(textField.intrinsicContentSize.height)
        let target = NSRect(x: ((textCenter.x - textWidth / 2 - frame.minX) * 2).rounded() / 2,
                            y: (textCenter.y - height / 2 - frame.minY).rounded(), width: textWidth, height: height)
        if textField.frame != target { textField.frame = target }
    }

    // A closing field no longer takes clicks from the title fading in under it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        isPresented && pill.contains(point) ? super.hitTest(point) : nil
    }

    // Clicks on the fill's margins stay in the field.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(textField) }
}

/// Keep AppKit's path navigation while adding feedback only to ancestor text.
@MainActor
final class BreadcrumbPathControl: NSPathControl {
    /// Ancestors rest a step below the title, so the header reads as one name
    /// with its path beneath; hover lifts a crumb to label color.
    static let restingColor = NSColor.tertiaryLabelColor
    private var hoverTracking: NSTrackingArea?
    private var hoveredIndex: Int?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { nil }

    func setPathItems(_ items: [NSPathControlItem]) {
        updateHover(at: nil, animated: false)
        pathItems = items
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTracking { removeTrackingArea(hoverTracking) }
        let tracking = NSTrackingArea(rect: bounds,
            options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(tracking)
        hoverTracking = tracking
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        updateHover(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        updateHover(at: convert(event.locationInWindow, from: nil))
    }
    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea === hoverTracking || !bounds.contains(convert(event.locationInWindow, from: nil)) {
            updateHover(at: nil)
        }
    }
    override func cursorUpdate(with event: NSEvent) {
        if ancestorIndex(at: convert(event.locationInWindow, from: nil)) != nil {
            NSCursor.pointingHand.set()
        } else {
            super.cursorUpdate(with: event)
        }
    }
    override var isHidden: Bool {
        didSet { if isHidden { updateHover(at: nil, animated: false) } }
    }

    private func ancestorIndex(at point: NSPoint) -> Int? {
        guard isEnabled, bounds.contains(point), let pathCell = cell as? NSPathCell,
              let component = pathCell.pathComponentCell(at: point, withFrame: bounds, in: self),
              let index = pathCell.pathComponentCells.firstIndex(where: { $0 === component }),
              index < pathItems.count - 1 else { return nil }
        let frame = pathCell.rect(of: component, withFrame: bounds, in: self)
        return component.titleRect(forBounds: frame).contains(point) ? index : nil
    }

    private func updateHover(at point: NSPoint?, animated: Bool = true) {
        let index = point.flatMap { ancestorIndex(at: $0) }
        guard index != hoveredIndex else { return }
        for itemIndex in [hoveredIndex, index].compactMap({ $0 }) where pathItems.indices.contains(itemIndex) {
            let item = pathItems[itemIndex]
            let attributes: [NSAttributedString.Key: Any] = [
                .font: font ?? NSFont.systemFont(ofSize: 11),
                .foregroundColor: itemIndex == index ? NSColor.labelColor : Self.restingColor
            ]
            item.attributedTitle = NSAttributedString(string: item.title, attributes: attributes)
        }
        hoveredIndex = index
        layer?.removeAnimation(forKey: "breadcrumbHover")
        if animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.12
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            layer?.add(fade, forKey: "breadcrumbHover")
        }
        needsDisplay = true
    }
}

/// Shared opacity transition for the titlebar accessory and native sidebar button.
@MainActor
enum NativeChromeTransition {
    static func apply(to view: NSView, visible: Bool, wasVisible: Bool?) {
        guard wasVisible != visible else { return }
        let animated = wasVisible != nil && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        view.wantsLayer = true
        let previousOpacity = view.layer?.presentation()?.opacity ?? view.layer?.opacity ?? (visible ? 0 : 1)
        view.layer?.removeAnimation(forKey: "previewChromeReveal")
        view.isHidden = !animated && !visible
        view.setAccessibilityHidden(!visible)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        view.layer?.opacity = visible ? 1 : 0
        CATransaction.commit()
        guard animated else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = previousOpacity
        fade.toValue = Float(visible ? 1 : 0)
        fade.beginTime = CACurrentMediaTime() + (visible ? MotionTokens.chromeRevealDelaySeconds : 0)
        fade.duration = visible ? MotionTokens.chromeRevealDurationSeconds : MotionTokens.chromeHideDurationSeconds
        fade.fillMode = .backwards
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        view.layer?.add(fade, forKey: "previewChromeReveal")
    }
}

/// A pass-through group: hit testing reaches its children but never the group
/// itself, so clicks between them fall through to the header.
private final class HeaderSlotView: NSView {
    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}
