import AppKit
import SwiftUI

/// Sort & Filter: every choice in one aligned table of words. One click sets
/// a choice, another lifts it, and the panel stays, so several can be set in a
/// row. Nothing is boxed at rest; only what is on, or under the pointer, is
/// filled.
///
/// The table also draws the folder: under each filter choice a hairline shows
/// its share of what the other choices leave, so the rows read as a quiet
/// chart and move together as choices are set. A choice under the pointer is
/// tried on the gallery behind: what it would hide fades back.
struct AttributeFilterPanel: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @LightboxViewState private var facets: GalleryFilterFacets?
    /// What `facets` were counted for; older ones only keep the dimming steady.
    @LightboxViewState private var countedKey: GalleryFilterFacets.Key?
    @LightboxViewState private var preview: Preview?

    /// The choice under the pointer, how many files a click would leave, and
    /// the filter it would set when it only narrows what is shown (the gallery
    /// can fade what it hides, but cannot show what is already hidden).
    private struct Preview {
        var id: String
        var count: (GalleryFilterFacets) -> Int?
        var narrowed: (GalleryAttributeFilter) -> GalleryAttributeFilter?
    }

    var body: some View {
        let text = FilterText(appState.appLanguage)
        let width = Self.columnWidth(text, sortTitles: Self.sortFields.map { Self.sortTitle($0, text, appState) })
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                sortRows(text)
                // The trash only sorts.
                if !appState.isViewingTrash {
                    hairline.gridCellUnsizedAxes(.horizontal).padding(.vertical, 8)
                    // The most used first.
                    row(text.kind, \.kind, options: GalleryAttributeFilter.Kind.allCases.filter {
                        // Listed only with Show Other Files.
                        appState.showsOtherFiles || ($0 != .videos && $0 != .documents)
                    }, counts: \.kind, label: text.label)
                    row(text.orientation, \.orientation, options: GalleryAttributeFilter.Orientation.allCases,
                        counts: \.orientation, label: text.label)
                    row(text.cameraRaw, \.cameraRaw, options: GalleryAttributeFilter.CameraRaw.allCases,
                        counts: \.cameraRaw, label: text.label)
                    // The words for the usual periods; the chart under them for any other stretch.
                    row(text.dateAdded, \.addedDate, options: GalleryAttributeFilter.AddedDate.presets,
                        counts: \.addedDate, label: text.label, showsShare: false)
                    GridRow {
                        Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                        dateChart(text, width: width)
                            .gridCellColumns(4)
                    }
                    row(text.longEdge, unit: "px", \.pixelSize, options: GalleryAttributeFilter.PixelSize.allCases,
                        counts: \.pixelSize, label: text.shortLabel)
                    row(text.fileSize, \.fileSize, options: GalleryAttributeFilter.FileSize.allCases,
                        counts: \.fileSize, label: text.label)
                    // Chosen by its dot in the bottom bar; listed so it can be lifted here too.
                    if case .tag(let tag) = appState.selectedFilter {
                        let name = appState.localizedColorTagName(tag)
                        GridRow {
                            rowTitle(appState.sortFieldTitle(.tag), isOn: true)
                            FilterCell(label: name, isOn: true, lifts: true) {
                                preview = nil
                                appState.selectedFilter = .all
                            } onHover: { inside in
                                if inside {
                                    preview = Preview(id: "tag", count: { $0.matchesWithoutTag }, narrowed: { _ in nil })
                                } else if preview?.id == "tag" { preview = nil }
                            }
                                .help(name)
                                .accessibilityLabel("\(appState.sortFieldTitle(.tag)): \(name)")
                        }
                    }
                }
            }
            if !appState.isViewingTrash {
                hairline
                footer(text)
            }
        }
        .environment(\.filterCellWidth, width)
        .padding(12)
        .fixedSize()
        .lightboxPopoverSurface()
        .task(id: facetsKey) { await loadFacets() }
        // Read again after a click: the same cell now lifts instead.
        .onChange(of: preview?.narrowed(appState.attributeFilter), initial: true) { _, candidate in
            appState.filterPreview.show(candidate)
        }
        .onDisappear { appState.filterPreview.show(nil) }
    }

    /// One width for all four columns: the longest label in this language.
    static func columnWidth(_ text: FilterText, sortTitles: [String]) -> CGFloat {
        typealias Filter = GalleryAttributeFilter
        let choices = Filter.Kind.allCases.map(text.label) + Filter.Orientation.allCases.map(text.label)
            + Filter.CameraRaw.allCases.map(text.label) + Filter.AddedDate.allCases.map(text.label)
            + Filter.PixelSize.allCases.map(text.shortLabel) + Filter.FileSize.allCases.map(text.label)
        let directions = GallerySortField.allCases.flatMap { field in
            GallerySortDirection.allCases.map { text.direction($0, of: field) }
        }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        func longest(_ labels: [String]) -> CGFloat {
            labels.map { ceil(($0 as NSString).size(withAttributes: [.font: font]).width) }.max() ?? 0
        }
        let needed = max(longest(choices) + FilterCell.crossRoom, longest(directions + sortTitles))
        return max(88, needed + FilterCell.inset * 2)
    }

    /// The most used first.
    private static let sortFields: [GallerySortField] = [.time, .fileName, .size, .dimensions, .type, .tag]

    /// Six fields over two rows, then both directions in the field's own words.
    /// A cell always is what it says: nothing here is a button for "the other".
    @ViewBuilder
    private func sortRows(_ text: FilterText) -> some View {
        GridRow {
            rowTitle(appState.localized(.sortBy), isOn: false)
            ForEach(Self.sortFields.prefix(4), id: \.self) { sortCell($0, text) }
        }
        GridRow {
            Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
            ForEach(Self.sortFields.dropFirst(4), id: \.self) { sortCell($0, text) }
        }
        Color.clear.frame(height: 6).gridCellUnsizedAxes(.horizontal)
        GridRow {
            rowTitle(text.order, isOn: false)
            let usual = appState.sortField.usualDirection
            ForEach([usual, usual.toggled], id: \.self) { direction in
                let label = text.direction(direction, of: appState.sortField)
                FilterCell(label: label, isOn: appState.sortDirection == direction) { sort(direction) }
                    .accessibilityLabel("\(text.order): \(label)")
            }
        }
    }

    private func sortCell(_ field: GallerySortField, _ text: FilterText) -> some View {
        let title = Self.sortTitle(field, text, appState)
        return FilterCell(label: title, isOn: appState.sortField == field) {
            guard appState.sortField != field else { return }
            appState.setSortField(field)
            // Newest, largest or A to Z first, not what the last field was turned to.
            sort(field.usualDirection)
        }
        .accessibilityLabel("\(appState.localized(.sortBy)): \(title)")
    }

    private func sort(_ direction: GallerySortDirection) {
        if appState.sortDirection != direction { appState.toggleSortDirection() }
    }

    /// Size is called what the filter row below calls it.
    private static func sortTitle(_ field: GallerySortField, _ text: FilterText, _ appState: AppState) -> String {
        field == .size ? text.fileSize : appState.sortFieldTitle(field)
    }

    /// The first option is the one that filters nothing; it has no cell.
    private func row<Option: Hashable>(
        _ title: String, unit: String? = nil,
        _ part: WritableKeyPath<GalleryAttributeFilter, Option>,
        options: [Option], counts: KeyPath<GalleryFilterFacets, [Option: Int]?>, label: @escaping (Option) -> String,
        showsShare: Bool = true
    ) -> some View {
        let selection = appState.attributeFilter[keyPath: part]
        let any = options[0]
        let counted = facets?[keyPath: counts]
        // Of what the other choices leave: "any" counts all of it.
        let base = counted?[any] ?? 0
        return GridRow {
            rowTitle(title, unit: unit, isOn: selection != any)
            ForEach(options.dropFirst(), id: \.self) { option in
                let isOn = selection == option
                let result = isOn ? any : option
                let share = counted.map { base > 0 ? Double($0[option] ?? 0) / Double(base) : 0 }
                FilterCell(label: label(option), isOn: isOn, lifts: true, isEmpty: counted?[option] == 0,
                           share: showsShare ? .some(share) : nil) {
                    appState.attributeFilter[keyPath: part] = result
                } onHover: { inside in
                    let id = "\(title)/\(label(option))"
                    if inside {
                        preview = Preview(id: id) { facets in
                            // Read when shown: a click changes what the next one does.
                            facets[keyPath: counts]?[appState.attributeFilter[keyPath: part] == option ? any : option]
                        } narrowed: { current in
                            guard current[keyPath: part] == any else { return nil }
                            var next = current
                            next[keyPath: part] = option
                            return next
                        }
                    } else if preview?.id == id {
                        preview = nil
                    }
                }
                .accessibilityLabel("\(title): \(label(option))")
                .accessibilityValue(counted?[option].map { FilterText(appState.appLanguage).count($0) } ?? "")
            }
        }
    }

    /// Files added over time, under every other part. A click picks a bar,
    /// a drag a stretch; a click on the one bar picked lifts it. Like a word,
    /// a bar under the pointer shows what it would leave.
    private func dateChart(_ text: FilterText, width: CGFloat) -> some View {
        let filter = appState.attributeFilter
        let picked = filter.addedInterval()
        return AddedDateChartView(
            chart: facets?.addedChart, picked: picked, isRange: filter.addedDate == .range,
            width: width * 4 - FilterCell.inset * 2, text: text
        ) { stretch in
            let id = "date-chart"
            guard let stretch else {
                if preview?.id == id { preview = nil }
                return
            }
            preview = Preview(id: id) { facets in
                facets.countAfterPicking(stretch, current: appState.attributeFilter)
            } narrowed: { current in
                guard current.addedDate == .any else { return nil }
                var next = current
                next.setAdded(stretch)
                return next
            }
        } onPick: { stretch in
            withAnimation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion)) {
                appState.attributeFilter.setAdded(stretch)
            }
        }
        // 背景計數可把日圖換成週圖，舊的指標與拖曳座標不能挪到新刻度。
        .id(facets?.addedChart?.buckets)
        .onChange(of: facets?.addedChart?.buckets) {
            if preview?.id == "date-chart" { preview = nil }
        }
        .padding(.horizontal, FilterCell.inset)
        .padding(.top, 2)
        .padding(.bottom, 4)
    }

    private func rowTitle(_ title: String, unit: String? = nil, isOn: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(title)
                .foregroundStyle(isOn ? LightboxColorTokens.primaryText : LightboxColorTokens.mutedText)
            if let unit {
                Text(unit).font(.system(size: 10)).foregroundStyle(LightboxColorTokens.mutedText)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .fixedSize()
        .padding(.leading, FilterCell.inset)
        .padding(.trailing, 14)
        .accessibilityHidden(true)
    }

    private func footer(_ text: FilterText) -> some View {
        HStack(spacing: 12) {
            Toggle(appState.localized(.showOtherFiles), isOn: $appState.showsOtherFiles)
                .toggleStyle(.checkbox)
                .font(.system(size: 12))
                .foregroundStyle(LightboxColorTokens.secondaryText)
                .fixedSize()
            Spacer(minLength: 12)
            result(text)
            Button(text.clear) {
                withAnimation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion)) {
                    appState.clearAssetFilters()
                }
            }
            .controlSize(.small)
            .disabled(!appState.isFilteringAssets)
        }
        .padding(.horizontal, FilterCell.inset)
        .frame(height: 24)
    }

    /// How many are shown, of how many; under the pointer, how many a click
    /// would leave, so a dead end is seen before it is taken.
    private func result(_ text: FilterText) -> some View {
        let shown = appState.activeAssets.count
        let isFiltering = appState.isFilteringAssets
        let now = isFiltering ? facets.map { text.count(shown, of: $0.total) } ?? text.count(shown) : text.count(shown)
        let next = (countedKey == facetsKey ? facets : nil).flatMap { facets in
            let total = preview?.id == "tag" ? facets.totalWithoutTag : facets.total
            return preview?.count(facets).flatMap { $0 == shown ? nil : text.count($0, of: total) }
        }
        return HStack(spacing: 5) {
            if next != nil {
                Image(systemName: "arrow.right").font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(LightboxColorTokens.mutedText)
            }
            Text(next ?? now)
                .fontWeight(isFiltering ? .semibold : .regular)
                .foregroundStyle(isFiltering || next != nil ? LightboxColorTokens.primaryText : LightboxColorTokens.mutedText)
        }
        .font(.system(size: 12).monospacedDigit())
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(now)
    }

    private var hairline: some View {
        Rectangle()
            .fill(LightboxColorTokens.border)
            .frame(height: 0.5)
            .padding(.horizontal, FilterCell.inset)
    }

    private var facetsKey: GalleryFilterFacets.Key {
        GalleryFilterFacets.Key(filter: appState.attributeFilter, libraryFilter: appState.selectedFilter,
                                searchText: appState.searchText, assetCount: appState.filterableAssets.count,
                                revision: appState.filterSourceRevision, isReading: appState.isReadingImageSizes)
    }

    private func loadFacets() async {
        guard !appState.isViewingTrash else { return }
        // Several clicks in a row, or files still arriving, count once.
        try? await Task.sleep(for: .milliseconds(75))
        guard !Task.isCancelled else { return }
        let key = facetsKey
        let assets = appState.filterableAssets, filter = appState.attributeFilter
        let libraryFilter = appState.selectedFilter, searchText = appState.searchText
        let worker = Task.detached(priority: .utility) {
            GalleryFilterFacets(assets: assets, filter: filter, libraryFilter: libraryFilter,
                                query: LightboxSearchQuery.parse(searchText))
        }
        let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled else { return }
        facets = result
        countedKey = key
    }
}

private extension GallerySortField {
    /// What people mean when they pick the field.
    var usualDirection: GallerySortDirection {
        switch self {
        case .time, .size, .dimensions: .descending
        case .fileName, .type, .tag: .ascending
        }
    }
}

/// One choice: words alone until it is on or under the pointer. Cells touch,
/// so there is no dead space between two choices; the fill is inset instead.
struct FilterCell: View {
    var label: String
    var isOn = false
    /// A second click lifts it: a cross says so under the pointer.
    var lifts = false
    /// Would show nothing. Dimmed, still clickable.
    var isEmpty = false
    /// For a filter choice: its share of what the other choices leave, drawn
    /// as a hairline under the word. `.some(nil)` while it is still counted
    /// keeps the room; nil (a sort choice) has none.
    var share: Double?? = nil
    /// One of a set that always has one on. Marked a step lighter than a
    /// filter, which hides photos, and still once on: a click changes nothing.
    var isStanding: Bool { !lifts }
    var action: () -> Void
    var onHover: (Bool) -> Void = { _ in }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.filterCellWidth) private var width
    @LightboxViewState private var isHovering = false

    static let inset: CGFloat = 8
    /// A filter cell: the word and its share line.
    static let chartHeight: CGFloat = 36
    /// For the cross, so it never meets a long label.
    static let crossRoom: CGFloat = 11

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 0) {
                    // Sized for the bolder weight either way, so nothing shifts.
                    ZStack(alignment: .leading) {
                        Text(label).fontWeight(.semibold).hidden()
                        Text(label).fontWeight(isOn ? .semibold : .regular)
                    }
                    Spacer(minLength: 0)
                }
                .font(.system(size: 12))
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(LightboxColorTokens.primaryText)
                .opacity(isEmpty && !isOn ? 0.32 : 1)
                .overlay(alignment: .trailing) {
                    if lifts, isOn, isHovering {
                        Image(systemName: "xmark").font(.system(size: 8, weight: .bold))
                            .foregroundStyle(LightboxColorTokens.secondaryText)
                    }
                }
                if let share {
                    ShareLine(share: share, isOn: isOn)
                }
            }
            .padding(.horizontal, Self.inset)
            .frame(width: width, height: share == nil ? 28 : Self.chartHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(FilterCellStyle(fill: isOn ? (isStanding ? 0.08 : 0.13) : 0, responds: !(isOn && isStanding), isHovering: isHovering))
        .onHover { inside in
            isHovering = inside
            onHover(inside)
        }
        .animation(MotionTokens.ifAllowed(MotionTokens.feedback, reduceMotion: reduceMotion), value: isOn)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A filter choice's share of the folder: a hairline track, filled as far as
/// the share goes. A share that is not counted yet leaves the track empty.
private struct ShareLine: View {
    var share: Double?
    var isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let fraction = min(1, max(0, share ?? 0))
            // Any file at all shows: a sliver, not nothing.
            let width = fraction > 0 ? max(2, proxy.size.width * fraction) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(LightboxColorTokens.primaryText.opacity(0.07))
                Capsule()
                    .fill(LightboxColorTokens.primaryText.opacity(isOn ? 0.62 : 0.26))
                    .frame(width: width)
            }
        }
        .frame(height: 2)
        .animation(MotionTokens.ifAllowed(.smooth(duration: 0.32), reduceMotion: reduceMotion), value: share)
        .accessibilityHidden(true)
    }
}

private struct FilterCellStyle: ButtonStyle {
    var fill: Double
    var responds: Bool
    var isHovering: Bool

    func makeBody(configuration: Configuration) -> some View {
        let feedback = !responds ? 0 : configuration.isPressed ? 0.09 : isHovering ? 0.04 : 0
        configuration.label.background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(LightboxColorTokens.primaryText.opacity(fill + feedback))
                .padding(1)
        }
    }
}

private extension EnvironmentValues {
    @Entry var filterCellWidth: CGFloat = 88
}
