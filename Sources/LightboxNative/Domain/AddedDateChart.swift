import Foundation

/// Sort & Filter's date chart: how many files were added each day, week,
/// month or year, from the earliest added file up to today, so recent work
/// is always at the right end. The step is the finest that keeps the chart
/// within `maxBars`; a young folder still spans two weeks.
struct AddedDateChart: Equatable, Sendable {
    enum Unit: Equatable, Sendable {
        case day, week, month, year

        var component: Calendar.Component {
            switch self {
            case .day: .day
            case .week: .weekOfYear
            case .month: .month
            case .year: .year
            }
        }
    }

    static let maxBars = 96
    static let minimumDays = 14

    let unit: Unit
    let buckets: [DateInterval]
    let counts: [Int]

    /// Nil without a single file with a known date.
    init?(dates: [Date], earliest: Date?, now: Date = Date(), calendar: Calendar = .current) {
        guard let earliest else { return nil }
        // 從今天所在的完整區間往回數。只算經過的天數會漏掉首尾的半天。
        let floor = calendar.date(byAdding: .day, value: 1 - Self.minimumDays, to: now) ?? now
        let start = min(earliest, floor)
        var unit = Unit.day
        var reversed: [DateInterval] = []
        for step in [Unit.day, .week, .month, .year] {
            unit = step
            reversed.removeAll(keepingCapacity: true)
            var cursor = now
            while reversed.count < Self.maxBars {
                guard let bucket = calendar.dateInterval(of: step.component, for: cursor) else { return nil }
                reversed.append(bucket)
                if bucket.start <= start { break }
                cursor = bucket.start.addingTimeInterval(-1)
            }
            if let first = reversed.last, first.start <= start { break }
        }
        // 跨越超過 96 個曆年時，最左一欄合併更早的年份。
        if let first = reversed.last, first.start > start,
           let oldest = calendar.dateInterval(of: .year, for: start) {
            reversed[reversed.count - 1] = DateInterval(start: oldest.start, end: first.end)
        }
        let buckets = Array(reversed.reversed())
        var counts = Array(repeating: 0, count: buckets.count)
        for date in dates where date >= Self.earliestReadable {
            guard let index = Self.index(of: date, in: buckets) else { continue }
            counts[index] += 1
        }
        self.unit = unit
        self.buckets = buckets
        self.counts = counts
    }

    /// From the start of bucket `lower` to the end of bucket `upper`.
    func interval(_ bars: ClosedRange<Int>) -> DateInterval? {
        guard buckets.indices.contains(bars.lowerBound), buckets.indices.contains(bars.upperBound) else { return nil }
        return DateInterval(start: buckets[bars.lowerBound].start, end: buckets[bars.upperBound].end)
    }

    /// The bars an interval touches, if any.
    func bars(overlapping interval: DateInterval) -> ClosedRange<Int>? {
        let touched = buckets.indices.filter {
            buckets[$0].start < interval.end && interval.start < buckets[$0].end
        }
        guard let first = touched.first, let last = touched.last else { return nil }
        return first...last
    }

    /// Files added within the bars an interval touches; exact for an
    /// interval made of whole bars, which is all the chart picks.
    func count(in interval: DateInterval) -> Int {
        bars(overlapping: interval).map { counts[$0].reduce(0, +) } ?? 0
    }

    /// Dates before the first bar (none, as it starts at the earliest) or
    /// after today fall into the nearest end.
    private static func index(of date: Date, in buckets: [DateInterval]) -> Int? {
        guard let first = buckets.first, let last = buckets.last else { return nil }
        if date < first.start { return 0 }
        if date >= last.start { return buckets.count - 1 }
        var low = 0, high = buckets.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if buckets[middle].start <= date { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// Before this, an added date means it was never read (`.distantPast`).
    static let earliestReadable = Date(timeIntervalSince1970: 0)
}
