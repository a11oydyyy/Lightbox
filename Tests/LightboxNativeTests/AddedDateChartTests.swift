import Foundation
import Testing
@testable import LightboxNative

struct AddedDateChartTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Taipei")!
        return calendar
    }()
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 15))! }
    private func daysAgo(_ days: Int) -> Date { calendar.date(byAdding: .day, value: -days, to: now)! }

    @Test func picksTheFinestStepThatFitsAndEndsToday() throws {
        let young = try #require(AddedDateChart(dates: [daysAgo(1)], earliest: daysAgo(1), now: now, calendar: calendar))
        #expect(young.unit == .day)
        // A young folder still spans two weeks.
        #expect(young.buckets.count == AddedDateChart.minimumDays)
        #expect(young.buckets.last?.contains(now) == true)
        #expect(young.counts.last == 0 && young.counts[young.counts.count - 2] == 1)

        let months = try #require(AddedDateChart(dates: [daysAgo(200)], earliest: daysAgo(200), now: now, calendar: calendar))
        #expect(months.unit == .week)
        let years = try #require(AddedDateChart(dates: [daysAgo(1000)], earliest: daysAgo(1000), now: now, calendar: calendar))
        #expect(years.unit == .month)
        let decades = try #require(AddedDateChart(dates: [daysAgo(9000)], earliest: daysAgo(9000), now: now, calendar: calendar))
        #expect(decades.unit == .year)
        for chart in [young, months, years, decades] { #expect(chart.buckets.count <= AddedDateChart.maxBars) }
    }

    @Test func limitUsesCalendarBoundariesInsteadOfElapsedTime() throws {
        let first = daysAgo(96).addingTimeInterval(3600)
        let chart = try #require(AddedDateChart(dates: [first], earliest: first, now: now, calendar: calendar))
        #expect(chart.unit == .week)
        #expect(chart.buckets.count <= AddedDateChart.maxBars)
        let earliest = daysAgo(95)
        let daily = try #require(AddedDateChart(dates: [earliest], earliest: earliest, now: now, calendar: calendar))
        #expect(daily.unit == .day && daily.buckets.count == 96)
        // 重算後圖表從 96 天換成約 15 週，舊指標或拖曳不能讀到新圖的陣列外。
        #expect(chart.interval(95...95) == nil)
        #expect(chart.interval(3...95) == nil)
        #expect(chart.interval(-1...0) == nil)
    }

    @Test func futureFilesStayInTheLastBarAndUnknownDatesAreExcluded() throws {
        let dates = [daysAgo(-200), now, Date.distantPast]
        let assets = dates.map { date in
            LightboxAsset(originalName: "photo.jpg", width: 10, height: 10, tags: [],
                          addedAt: date, palette: MockPalette.imported[0])
        }
        let facets = GalleryFilterFacets(assets: assets, filter: .init(), now: now, calendar: calendar)
        let chart = try #require(facets.addedChart)
        let last = try #require(chart.buckets.last)
        #expect(last == calendar.dateInterval(of: .day, for: now))
        #expect(chart.counts.last == 2)
        let selected = GalleryAttributeFilter.added(in: last)
        #expect(assets.filter(selected.matcher(now: now, calendar: calendar)).count == 2)
        let onlyFuture = try #require(AddedDateChart(dates: [dates[0]], earliest: dates[0], now: now, calendar: calendar))
        #expect(onlyFuture.buckets.count == 14 && onlyFuture.buckets.last == last)
    }

    @Test func aStretchOfBarsCountsTheFilesInIt() throws {
        let dates = [daysAgo(0), daysAgo(2), daysAgo(2), daysAgo(9)]
        let chart = try #require(AddedDateChart(dates: dates, earliest: daysAgo(9), now: now, calendar: calendar))
        let last = chart.buckets.count - 1
        let stretch = try #require(chart.interval((last - 2)...last))
        #expect(chart.count(in: stretch) == 3)
        #expect(chart.bars(overlapping: stretch) == (last - 2)...last)
        // As a filter, the same stretch keeps the same files.
        let matcher = GalleryAttributeFilter.added(in: stretch).matcher(now: now, calendar: calendar)
        let files = dates.enumerated().map { index, date in
            LightboxAsset(id: "\(index)", originalName: "\(index).jpg", width: 10, height: 10, tags: [],
                          sourceURL: URL(fileURLWithPath: "/tmp/\(index).jpg"), addedAt: date,
                          palette: MockPalette.imported[0], metadataLoaded: true)
        }
        #expect(files.filter(matcher).count == 3)
        let facets = GalleryFilterFacets(assets: files, filter: .added(in: stretch), now: now, calendar: calendar)
        #expect(facets.addedDate?[.range] == 3)
        #expect(facets.countAfterPicking(stretch, current: .added(in: stretch)) == 4)
        #expect(facets.countAfterPicking(stretch, current: .init()) == 3)
        // The chart ignores the date part, so dragging again sees every bar.
        #expect(facets.addedChart?.counts.reduce(0, +) == 4)
    }

    @Test func rangeSurvivesSavingAndAWordReplacesIt() throws {
        let stretch = DateInterval(start: daysAgo(5), end: daysAgo(1))
        var filter = GalleryAttributeFilter.added(in: stretch)
        let decoded = try JSONDecoder().decode(GalleryAttributeFilter.self, from: JSONEncoder().encode(filter))
        #expect(decoded == filter && decoded.addedDate == .range)
        filter.addedDate = .thisWeek
        #expect(filter.addedRange == nil)
        filter.setAdded(nil)
        #expect(!filter.isActive)
        let broken = Data(#"{"addedDate":"range"}"#.utf8)
        #expect(try JSONDecoder().decode(GalleryAttributeFilter.self, from: broken) == GalleryAttributeFilter())
    }

    @Test func rangeLabelsAreAsShortAsTheirEdgesAllow() {
        let text = FilterText(.english)
        let month = calendar.dateInterval(of: .month, for: daysAgo(60))!
        #expect(text.label(range: month, now: now, calendar: calendar) == "Oct")
        let year = calendar.dateInterval(of: .year, for: daysAgo(800))!
        #expect(text.label(range: year, now: now, calendar: calendar) == "2024")
        let days = DateInterval(start: calendar.startOfDay(for: daysAgo(9)), end: calendar.startOfDay(for: daysAgo(2)))
        #expect(text.label(range: days, now: now, calendar: calendar).contains("13"))
    }
}
