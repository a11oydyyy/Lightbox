import SwiftUI

/// The Date Added row's chart: a bar per day, week, month or year, today at
/// the right. A click picks a bar, a drag a stretch, and a click on the one
/// stretch picked lifts it. Bars outside what is picked step back, as the
/// photos they stand for are hidden. Under the chart, its start and today;
/// over a bar or while dragging, the dates under the pointer.
struct AddedDateChartView: View {
    var chart: AddedDateChart?
    /// What the date part keeps now: a picked stretch or a word's period.
    var picked: DateInterval?
    /// Whether `picked` came from this chart (a click on it lifts it).
    var isRange: Bool
    var width: CGFloat
    var text: FilterText
    /// The stretch under the pointer or being dragged; nil once it leaves.
    var onHover: (DateInterval?) -> Void
    var onPick: (DateInterval?) -> Void

    @LightboxViewState private var hovered: Int?
    @LightboxViewState private var dragStart: Int?
    @LightboxViewState private var dragged: ClosedRange<Int>?

    static let height: CGFloat = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            bars
                .frame(width: width, height: Self.height)
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: .local, perform: hover)
                .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged(dragChanged).onEnded { _ in dragEnded() })
            axis.frame(width: width, alignment: .leading)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text.dateAdded)
        .accessibilityValue(picked.map { text.label(range: $0) } ?? "")
    }

    private var bars: some View {
        let chart = chart
        let focus = dragged ?? hovered.map { $0...$0 }
        let isDragging = dragged != nil
        let pickedBars = picked.flatMap { chart?.bars(overlapping: $0) }
        let ink = LightboxColorTokens.primaryText
        return Canvas { context, size in
            context.fill(Path(CGRect(x: 0, y: size.height - 1, width: size.width, height: 1)),
                         with: .color(ink.opacity(0.07)))
            guard let chart, !chart.counts.isEmpty else { return }
            let count = chart.counts.count
            let gap: CGFloat = count > 48 ? 1 : 2
            let barWidth = max(1, (size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            let top = Double(max(1, chart.counts.max() ?? 1))
            for index in 0..<count {
                let x = CGFloat(index) * (barWidth + gap)
                let inFocus = focus?.contains(index) ?? false
                if inFocus {
                    // The whole column answers the pointer, so empty days can be picked too.
                    context.fill(Path(roundedRect: CGRect(x: x, y: 0, width: barWidth, height: size.height),
                                      cornerRadius: min(2, barWidth / 2)), with: .color(ink.opacity(0.05)))
                }
                let value = chart.counts[index]
                guard value > 0 else { continue }
                // Eased, so one busy day does not flatten the rest.
                let height = max(2, size.height * pow(Double(value) / top, 0.6))
                let opacity: Double = if isDragging {
                    inFocus ? 0.62 : 0.14
                } else if let pickedBars {
                    pickedBars.contains(index) ? 0.62 : (inFocus ? 0.34 : 0.14)
                } else {
                    inFocus ? 0.5 : 0.26
                }
                context.fill(Path(roundedRect: CGRect(x: x, y: size.height - height, width: barWidth, height: height),
                                  cornerRadius: min(1.5, barWidth / 2)), with: .color(ink.opacity(opacity)))
            }
        }
    }

    private var axis: some View {
        let focus = (dragged ?? hovered.map { $0...$0 }).flatMap(stretch)
        let shown = focus ?? (isRange ? picked : nil)
        return HStack(spacing: 8) {
            if let shown {
                Text(text.label(range: shown))
                    .foregroundStyle(LightboxColorTokens.primaryText)
                    .fontWeight(focus == nil ? .semibold : .regular)
            } else if let chart, let first = chart.buckets.first {
                Text(text.chartStart(first.start, unit: chart.unit))
            }
            Spacer(minLength: 0)
            Text(text.label(GalleryAttributeFilter.AddedDate.today))
        }
        .font(.system(size: 10.5).monospacedDigit())
        .foregroundStyle(LightboxColorTokens.mutedText)
        .lineLimit(1)
    }

    private func bar(at x: CGFloat) -> Int? {
        guard let count = chart?.counts.count, count > 0, width > 0 else { return nil }
        return min(count - 1, max(0, Int(x / width * CGFloat(count))))
    }

    private func hover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location):
            let index = bar(at: location.x)
            guard index != hovered else { return }
            hovered = index
            if dragged == nil { onHover(index.flatMap { stretch($0...$0) }) }
        case .ended:
            hovered = nil
            if dragged == nil { onHover(nil) }
        }
    }

    private func dragChanged(_ value: DragGesture.Value) {
        guard let start = dragStart ?? bar(at: value.startLocation.x), let now = bar(at: value.location.x) else { return }
        dragStart = start
        let bars = min(start, now)...max(start, now)
        guard bars != dragged else { return }
        dragged = bars
        onHover(stretch(bars))
    }

    private func dragEnded() {
        defer { dragStart = nil; dragged = nil }
        guard let bars = dragged, let picked = stretch(bars) else { return }
        onPick(isRange && self.picked == picked ? nil : picked)
        // What the pointer now rests on, judged against the new filter.
        onHover(hovered.flatMap { stretch($0...$0) })
    }

    private func stretch(_ bars: ClosedRange<Int>) -> DateInterval? {
        chart?.interval(bars)
    }
}
