import AppKit
import Foundation
import Testing
@testable import LightboxNative

private let now = Date(timeIntervalSince1970: 1_760_000_000)   // 2025-10-09, a Thursday
private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.firstWeekday = 2
    return calendar
}()

private func file(
    _ name: String, width: CGFloat = 4000, height: CGFloat = 3000, loaded: Bool = true,
    addedDaysAgo: Double? = 0, bytes: Int64? = 5_000_000, tags: [String] = []
) -> LightboxAsset {
    LightboxAsset(originalName: name, width: width, height: height, tags: tags,
        sourceURL: URL(fileURLWithPath: "/shoot/\(name)"),
        addedAt: addedDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) } ?? .distantPast,
        fileSize: bytes, palette: MockPalette.imported[0], metadataLoaded: loaded)
}

private func matching(_ filter: GalleryAttributeFilter, _ assets: [LightboxAsset]) -> [String] {
    assets.filter(filter.matcher(now: now, calendar: calendar)).map(\.originalName)
}

@Test func attributeFilterKindSplitsPhotosRawVideosAndDocuments() {
    let assets = [file("a.JPG"), file("b.cr3"), file("c.dng"), file("d.mov"), file("e.pdf"), file("f.heic")]
    var filter = GalleryAttributeFilter()
    #expect(matching(filter, assets).count == 6 && !filter.isActive && filter.activeCount == 0)
    filter.kind = .photos
    #expect(matching(filter, assets) == ["a.JPG", "f.heic"])
    filter.kind = .raw
    #expect(matching(filter, assets) == ["b.cr3", "c.dng"])
    filter.kind = .videos
    #expect(matching(filter, assets) == ["d.mov"])
    filter.kind = .documents
    #expect(matching(filter, assets) == ["e.pdf"])
    #expect(filter.isActive && filter.activeCount == 1 && !filter.needsDimensions)
}

@Test func attributeFilterOrientationAndLongEdgeNeedKnownSizes() {
    let assets = [
        file("wide.jpg", width: 6000, height: 4000), file("tall.jpg", width: 2000, height: 3000),
        file("square.jpg", width: 1000, height: 1005), file("waiting.jpg", loaded: false),
        file("notes.pdf")
    ]
    var filter = GalleryAttributeFilter(orientation: .landscape)
    #expect(filter.needsDimensions)
    #expect(matching(filter, assets) == ["wide.jpg"])
    filter.orientation = .portrait
    #expect(matching(filter, assets) == ["tall.jpg"])
    filter.orientation = .square
    #expect(matching(filter, assets) == ["square.jpg"])
    filter = GalleryAttributeFilter(pixelSize: .atLeast4000)
    #expect(matching(filter, assets) == ["wide.jpg"])
    filter.pixelSize = .atLeast2000
    #expect(matching(filter, assets) == ["wide.jpg", "tall.jpg"])
    filter.pixelSize = .under2000
    #expect(matching(filter, assets) == ["square.jpg"])
    filter.pixelSize = .atLeast6000
    #expect(matching(filter, assets) == ["wide.jpg"])
}

@Test func attributeFilterDateAddedAndFileSizeUseCalendarRangesAndDecimalUnits() {
    let assets = [
        file("today.jpg", addedDaysAgo: 0, bytes: 800_000),
        file("monday.jpg", addedDaysAgo: 3, bytes: 1_000_000),   // Monday of this week
        file("lastweek.jpg", addedDaysAgo: 5, bytes: 12_000_000),
        file("lastyear.jpg", addedDaysAgo: 400, bytes: 60_000_000),
        file("unknown.jpg", addedDaysAgo: nil, bytes: nil)
    ]
    var filter = GalleryAttributeFilter(addedDate: .today)
    #expect(matching(filter, assets) == ["today.jpg"])
    filter.addedDate = .thisWeek
    #expect(matching(filter, assets) == ["today.jpg", "monday.jpg"])
    filter.addedDate = .thisMonth
    #expect(matching(filter, assets) == ["today.jpg", "monday.jpg", "lastweek.jpg"])
    filter.addedDate = .thisYear
    #expect(matching(filter, assets) == ["today.jpg", "monday.jpg", "lastweek.jpg"])
    filter = GalleryAttributeFilter(fileSize: .under1MB)
    #expect(matching(filter, assets) == ["today.jpg"])
    filter.fileSize = .from1To10MB
    #expect(matching(filter, assets) == ["monday.jpg"])
    filter.fileSize = .from10To50MB
    #expect(matching(filter, assets) == ["lastweek.jpg"])
    filter.fileSize = .over50MB
    #expect(matching(filter, assets) == ["lastyear.jpg"])
}

@Test func attributeFiltersCombineWithTagsAndSearchButNotTheTrash() {
    var trashed = file("old.cr3")
    trashed.deletedAt = now
    let source = [file("a.cr3", tags: ["Red"]), file("b.cr3"), file("c.jpg", tags: ["Red"]), file("raw-note.pdf"), trashed]
    let rawOnly = GalleryAttributeFilter(kind: .raw)
    func names(_ filter: LibraryFilter, _ text: String = "") -> [String] {
        GalleryContentFilter.visibleAssets(from: source, filter: filter, attributes: rawOnly,
            query: LightboxSearchQuery.parse(text), field: .fileName, direction: .ascending, reusing: nil)
            .assets.map(\.originalName)
    }
    #expect(names(.all) == ["a.cr3", "b.cr3"])
    #expect(names(.tag("Red")) == ["a.cr3"])
    #expect(names(.all, "b") == ["b.cr3"])
    #expect(names(.trash) == ["old.cr3"])
    let result = GalleryContentFilter.visibleAssets(from: source, filter: .all, attributes: rawOnly,
        query: LightboxSearchQuery.parse(""), field: .fileName, direction: .ascending, reusing: nil)
    #expect(result.sorted == nil)   // a filtered result is not kept as the sorted source
}

@Test @MainActor func attributeFilterIsPerTabAndClearsOnOpeningAnotherFolder() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("LightboxAttributeFilter-\(UUID())")
    let child = root.appendingPathComponent("child")
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["a.jpg", "b.cr3"] { try Data([1]).write(to: root.appendingPathComponent(name)) }
    let suite = "LightboxAttributeFilter-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let state = AppState(indexDatabaseURL: root.appendingPathComponent("index.sqlite"), libraryDefaults: defaults,
                         previewDimensionProbe: { _ in CGSize(width: 40, height: 60) },
                         searchDimensionProbe: { _ in CGSize(width: 40, height: 60) })
    let source = LibrarySource.favorites(rootURL: root)
    state.sources = [source]
    state.chooseSource(source.id)
    await waitWhile { state.libraryLoadingStatus != nil || state.activeAssets.count != 2 }
    state.attributeFilter.kind = .raw
    #expect(state.activeAssets.map(\.originalName) == ["b.cr3"])
    #expect(state.tabs.first { $0.id == state.activeTabID }?.attributeFilter.kind == .raw)
    // Another tab starts unfiltered; coming back restores the filter.
    let firstTab = state.activeTabID
    state.newTab()
    #expect(state.attributeFilter == GalleryAttributeFilter())
    state.selectTab(firstTab)
    #expect(state.attributeFilter.kind == .raw)
    await waitWhile { state.libraryLoadingStatus != nil || state.activeAssets.count != 1 }
    #expect(state.activeAssets.map(\.originalName) == ["b.cr3"])
    // Opening a folder clears it, like the name search.
    let folder = try #require(state.folderEntries.first { $0.name == "child" })
    state.openFolder(folder)
    #expect(state.attributeFilter == GalleryAttributeFilter())
}

// Name search ignores case and accents, for plain ASCII names (the fast path)
// and for names that need folding.
@Test func nameSearchIgnoresCaseAndAccents() {
    func matches(_ query: String, _ name: String) -> Bool {
        LightboxSearchQuery.parse(query).mayMatchAssetName(name)
    }
    #expect(matches("img_00", "IMG_00042.JPG"))
    #expect(matches("IMG 42", "img_0042.jpg"))
    #expect(!matches("img_01", "IMG_00042.JPG"))
    #expect(matches("cafe", "Café Résumé.heic"))
    #expect(matches("CAFÉ", "cafe.jpg"))
    #expect(matches("香港", "2024 香港 夜景.jpg"))
    #expect(!matches("東京", "2024 香港 夜景.jpg"))
}

@Test func cameraRawFilterMatchesImagesBySettings() {
    var edited = LightboxAsset(originalName: "a.jpg", width: 10, height: 10, tags: [], addedAt: .distantPast, palette: MockPalette.imported[0])
    edited.hasCameraRawSettings = true
    var plain = LightboxAsset(originalName: "b.CR3", width: 10, height: 10, tags: [], addedAt: .distantPast, palette: MockPalette.imported[0])
    plain.hasCameraRawSettings = false
    // Not checked yet: matches neither part until the metadata pass has read it.
    let unchecked = LightboxAsset(originalName: "u.jpg", width: 10, height: 10, tags: [], addedAt: .distantPast, palette: MockPalette.imported[0])
    let document = LightboxAsset(originalName: "c.pdf", width: 1, height: 1, tags: [],
                                 sourceURL: URL(fileURLWithPath: "/tmp/c.pdf"), addedAt: .distantPast, palette: MockPalette.imported[0])
    var filter = GalleryAttributeFilter()
    filter.cameraRaw = .edited
    #expect(filter.activeCount == 1 && filter.needsMetadataPass)
    #expect([edited, plain, unchecked, document].filter(filter.matcher()).map(\.originalName) == ["a.jpg"])
    filter.cameraRaw = .unedited
    #expect([edited, plain, unchecked, document].filter(filter.matcher()).map(\.originalName) == ["b.CR3"])
}

@Test func savedFiltersFromBeforeCameraRawStillDecode() throws {
    let saved = Data(#"{"kind":"raw","orientation":"any","pixelSize":"any","addedDate":"any","fileSize":"any"}"#.utf8)
    let filter = try JSONDecoder().decode(GalleryAttributeFilter.self, from: saved)
    #expect(filter.kind == .raw && filter.cameraRaw == .any)
    let roundTrip = try JSONDecoder().decode(GalleryAttributeFilter.self, from: JSONEncoder().encode(filter))
    #expect(roundTrip == filter)
}

// The bottom bar's filter droplet names a single filter by its choice, and counts more.
@Test func attributeFilterChipNamesOneFilterAndCountsMore() {
    let text = FilterText(.traditionalChinese)
    #expect(text.chip(GalleryAttributeFilter(kind: .raw)) == "RAW")
    #expect(text.chip(GalleryAttributeFilter(pixelSize: .atLeast4000)) == "長邊 ≥ 4000")
    #expect(text.chip(GalleryAttributeFilter(addedDate: .today)) == "今天加入")
    #expect(text.chip(GalleryAttributeFilter(cameraRaw: .edited)) == "Camera Raw 已調整")
    #expect(text.chip(GalleryAttributeFilter(kind: .raw, cameraRaw: .edited)) == "已篩選 2 項")
    #expect(FilterText(.english).chip(GalleryAttributeFilter(addedDate: .thisWeek)) == "Added This Week")
}

@Test func attributeDateRangeExcludesNextPeriodStart() throws {
    let periods: [(GalleryAttributeFilter.AddedDate, Calendar.Component)] = [
        (.today, .day), (.thisWeek, .weekOfYear), (.thisMonth, .month), (.thisYear, .year)
    ]
    for (filter, component) in periods {
        let range = try #require(calendar.dateInterval(of: component, for: now))
        var first = file("first.jpg"), next = file("next.jpg")
        first.addedAt = range.start
        next.addedAt = range.end
        #expect(matching(.init(addedDate: filter), [first, next]) == ["first.jpg"])
    }
}

@Test @MainActor func attributeFilterOfTheActiveTabSurvivesRelaunch() throws {
    let suite = "LightboxFilterRelaunch-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let source = LibrarySource(id: "relaunch", name: "Photos", rootURL: FileManager.default.temporaryDirectory, kind: .external)
    var tab = LightboxTab(source: source, folderURL: source.rootURL)
    tab.searchText = "trip"
    tab.attributeFilter.kind = .raw
    LightboxTabStore.save(tabs: [tab], activeTabID: tab.id, defaults: defaults)
    let state = makeTestAppState(libraryDefaults: defaults)
    #expect(state.searchText == "trip")
    #expect(state.attributeFilter.kind == .raw)
    #expect(state.tabs.first?.attributeFilter.kind == .raw)
}

@Test @MainActor func emptyFilterResultIsExplainedBesideSubfolders() {
    let state = makeTestAppState()
    state.libraryLoadTask?.cancel()
    state.libraryLoadingStatus = nil
    let root = URL(fileURLWithPath: "/Photos", isDirectory: true)
    let folders = [LibraryFolderEntry(sourceID: "s", url: root.appendingPathComponent("Trip"), rootURL: root)]
    state.assets = []
    // Subfolders alone are content.
    #expect(!state.showsGalleryEmptyState(below: folders))
    #expect(state.showsGalleryEmptyState(below: []))

    state.assets = [previewRouteAsset(id: "plain", name: "a.jpg", addedAt: 0)]
    #expect(!state.showsGalleryEmptyState(below: folders))
    state.attributeFilter.kind = .raw
    #expect(state.activeAssets.isEmpty)
    #expect(state.showsGalleryEmptyState(below: folders))
    state.clearAssetFilters()
    #expect(!state.isFilteringAssets && state.activeAssets.count == 1)
    state.selectedFilter = .tag("Red")
    #expect(state.showsGalleryEmptyState(below: folders))
    state.clearAssetFilters()
    #expect(state.selectedFilter == .all)
}

@Test func filterFacetsCountEachChoiceUnderTheOtherParts() {
    var assets = [
        file("wide.jpg", width: 6000, height: 4000), file("tall.jpg", width: 2000, height: 3000, tags: ["Red"]),
        file("wide.cr3", width: 6000, height: 4000, bytes: 60_000_000), file("notes.pdf")
    ]
    for index in assets.indices { assets[index].hasCameraRawSettings = index == 0 }
    func facets(_ filter: GalleryAttributeFilter, _ library: LibraryFilter = .all, _ query: String = "") -> GalleryFilterFacets {
        GalleryFilterFacets(assets: assets, filter: filter, libraryFilter: library, query: .parse(query), now: now, calendar: calendar)
    }
    let rest = facets(GalleryAttributeFilter())
    #expect(rest.total == 4)
    #expect(rest.kind == [.any: 4, .photos: 2, .raw: 1, .videos: 0, .documents: 1])
    #expect(rest.orientation?[.landscape] == 2 && rest.orientation?[.square] == 0)
    #expect(rest.fileSize?[.over50MB] == 1 && rest.cameraRaw?[.edited] == 1)

    // A part never narrows its own choices, only the others'.
    let landscape = facets(GalleryAttributeFilter(orientation: .landscape))
    #expect(landscape.total == 4 && landscape.orientation?[.portrait] == 1)
    #expect(landscape.kind?[.photos] == 1 && landscape.kind?[.raw] == 1 && landscape.kind?[.documents] == 0)

    #expect(facets(GalleryAttributeFilter(), .tag("Red")).total == 1)
    let tagged = facets(GalleryAttributeFilter(kind: .photos), .tag("Red"), "wide")
    #expect(tagged.total == 0 && tagged.totalWithoutTag == 2 && tagged.matchesWithoutTag == 1)
    #expect(facets(GalleryAttributeFilter(), .all, "wide").total == 2)

    // 尚未讀取尺寸的相片不符合直向條件，其他欄的數量也必須遵守該條件。
    assets.append(file("waiting.jpg", loaded: false))
    let waiting = facets(GalleryAttributeFilter(orientation: .portrait))
    #expect(waiting.orientation == nil && waiting.pixelSize == nil && waiting.cameraRaw == nil)
    #expect(waiting.kind?[.photos] == 1)
    for kind in GalleryAttributeFilter.Kind.allCases {
        let filter = GalleryAttributeFilter(kind: kind, orientation: .landscape, fileSize: .over50MB)
        let counts = facets(filter)
        for option in GalleryAttributeFilter.FileSize.allCases {
            var expected = filter
            expected.fileSize = option
            #expect(counts.fileSize?[option] == assets.filter(expected.matcher(now: now, calendar: calendar)).count)
        }
    }
}

@Test func sortDirectionReadsInTheFieldsOwnWords() {
    let text = FilterText(.traditionalChinese)
    #expect(text.direction(.descending, of: .time) == "新到舊")
    #expect(text.direction(.ascending, of: .dimensions) == "小到大")
    #expect(FilterText(.english).direction(.ascending, of: .fileName) == "A–Z")
    #expect(text.direction(.ascending, of: .tag) == "有標籤在前")
    #expect(FilterText(.english).count(45, of: 342) == "45 of 342 items")
    #expect(FilterText(.english).count(1) == "1 item")
}

@Test @MainActor func hidingOtherFilesClearsIncompatibleFiltersInEveryTab() throws {
    let state = makeTestAppState()
    state.showsOtherFiles = true
    state.attributeFilter = GalleryAttributeFilter(kind: .videos, fileSize: .over50MB)
    let first = state.activeTabID
    state.newTab()
    state.attributeFilter.kind = .documents
    state.showsOtherFiles = false
    #expect(state.attributeFilter.kind == .any)
    #expect(state.tabs.allSatisfy { $0.attributeFilter.kind == .any })
    state.selectTab(first)
    #expect(state.attributeFilter == GalleryAttributeFilter(fileSize: .over50MB))
    state.selectedFilter = .tag("Red")
    state.clearAssetFilters()
    #expect(!state.isFilteringAssets && state.selectedFilter == .all)
}

@Test @MainActor func filterColumnsFitEveryLabelInEveryLanguage() {
    let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
    for language in LightboxLanguage.allCases {
        let text = FilterText(language)
        let width = AttributeFilterPanel.columnWidth(text, sortTitles: [])
        let labels = GalleryAttributeFilter.AddedDate.allCases.map(text.label)
            + GalleryAttributeFilter.FileSize.allCases.map(text.label)
            + GalleryAttributeFilter.CameraRaw.allCases.map(text.label)
        for label in labels {
            let needed = (label as NSString).size(withAttributes: [.font: font]).width
            #expect(needed + FilterCell.crossRoom + FilterCell.inset * 2 <= width, "\(label)")
        }
        for field in GallerySortField.allCases {
            for direction in GallerySortDirection.allCases {
                let needed = (text.direction(direction, of: field) as NSString).size(withAttributes: [.font: font]).width
                #expect(needed + FilterCell.inset * 2 <= width, "\(field) \(direction)")
            }
        }
        #expect(width <= 110)
    }
}
