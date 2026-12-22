import Foundation

/// How many files each filter choice would show, given the other parts, the
/// tag filter and the search. A part with files whose value is not known yet
/// has no counts: they would be too low.
struct GalleryFilterFacets: Equatable, Sendable {
    typealias Filter = GalleryAttributeFilter

    /// What the counts depend on.
    struct Key: Equatable {
        var filter: Filter
        var libraryFilter: LibraryFilter
        var searchText: String
        var assetCount: Int
        var revision: Int
        var isReading: Bool
    }

    /// Before any attribute filter.
    private(set) var total = 0
    private(set) var totalWithoutTag = 0
    private(set) var matchesWithoutTag = 0
    private(set) var kind: [Filter.Kind: Int]?
    private(set) var orientation: [Filter.Orientation: Int]?
    private(set) var pixelSize: [Filter.PixelSize: Int]?
    private(set) var addedDate: [Filter.AddedDate: Int]?
    private(set) var fileSize: [Filter.FileSize: Int]?
    private(set) var cameraRaw: [Filter.CameraRaw: Int]?
    /// Files added over time, under every part but the date.
    private(set) var addedChart: AddedDateChart?

    func countAfterPicking(_ stretch: DateInterval, current: Filter) -> Int? {
        if current.addedDate == .range, current.addedRange == stretch { return addedDate?[.any] }
        return addedChart?.count(in: stretch)
    }

    init(assets: [LightboxAsset], filter: Filter, libraryFilter: LibraryFilter = .all,
         query: LightboxSearchQuery = .parse(""), now: Date = Date(), calendar: Calendar = .current) {
        // 每張只判斷一次目前的各條件。只差一項時，只能計入該項的替代選擇。
        func column<Option: Hashable & CaseIterable>(_ path: WritableKeyPath<Filter, Option>) -> Column<Option> {
            Column(path, filter: filter, now: now, calendar: calendar)
        }
        var kinds = column(\.kind), dates = column(\.addedDate), sizes = column(\.fileSize)
        var directions = column(\.orientation), pixels = column(\.pixelSize), raw = column(\.cameraRaw)
        var knowsDimensions = true, knowsCameraRaw = true
        // The chart spans every file counted, so it stays put as parts change.
        var earliest: Date?, addedDates: [Date] = []
        for (index, asset) in assets.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled { return }
            guard !asset.isDeleted else { continue }
            guard query.isEmpty || query.matches(asset) else { continue }
            let k = kinds.miss(asset), d = dates.miss(asset), s = sizes.miss(asset)
            let o = directions.miss(asset), p = pixels.miss(asset), r = raw.miss(asset)
            let misses = k + d + s + o + p + r
            totalWithoutTag += 1
            if misses == 0 { matchesWithoutTag += 1 }
            if case .tag(let tag) = libraryFilter, !asset.tags.contains(tag) { continue }
            total += 1
            let added = asset.addedAt
            let knowsAdded = added >= AddedDateChart.earliestReadable
            if knowsAdded, earliest.map({ added < $0 }) ?? true { earliest = added }
            if asset.isImage {
                knowsDimensions = knowsDimensions && asset.metadataLoaded
                knowsCameraRaw = knowsCameraRaw && asset.hasCameraRawSettings != nil
            }
            if misses == k { kinds.include(asset) }
            if misses == d {
                dates.include(asset)
                if knowsAdded { addedDates.append(added) }
            }
            if misses == s { sizes.include(asset) }
            if knowsDimensions {
                if misses == o { directions.include(asset) }
                if misses == p { pixels.include(asset) }
            }
            if knowsCameraRaw, misses == r { raw.include(asset) }
        }
        kind = kinds.counts
        addedDate = dates.counts
        fileSize = sizes.counts
        if knowsDimensions {
            orientation = directions.counts
            pixelSize = pixels.counts
        }
        if knowsCameraRaw { cameraRaw = raw.counts }
        addedChart = AddedDateChart(dates: addedDates, earliest: earliest, now: now, calendar: calendar)
    }

    private struct Column<Option: Hashable & CaseIterable> {
        let matches: [(LightboxAsset) -> Bool]
        let selected: Int
        var values: [Int]
        var counts: [Option: Int] { Dictionary(uniqueKeysWithValues: zip(Option.allCases, values)) }

        init(_ path: WritableKeyPath<Filter, Option>, filter: Filter, now: Date, calendar: Calendar) {
            let options = Array(Option.allCases)
            self.selected = options.firstIndex(of: filter[keyPath: path]) ?? 0
            values = Array(repeating: 0, count: options.count)
            matches = options.map { option in
                var only = Filter()
                only[keyPath: path] = option
                // The date chart's stretch, for the date part; other parts ignore it.
                if only.addedDate == .range { only.addedRange = filter.addedRange }
                return only.matcher(now: now, calendar: calendar)
            }
        }

        func miss(_ asset: LightboxAsset) -> Int {
            selected == 0 || matches[selected](asset) ? 0 : 1
        }

        mutating func include(_ asset: LightboxAsset) {
            for index in matches.indices where matches[index](asset) { values[index] += 1 }
        }
    }
}
