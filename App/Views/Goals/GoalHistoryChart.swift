import Charts
import Core
import SwiftUI

/// A goal's figure over its history. Hovering the chart shows any past day's
/// value in the figure's place. Holds the hover position, so moving the pointer
/// re-renders only this, never the rest of the goal's details.
struct GoalHistory: View {
    /// Every day in the range, contiguous, so a day finds its value by offset.
    /// nil while it loads.
    let visible: [DailyTotal]?
    let drawn: [DailyTotal]
    let goal: Goal
    let progress: GoalProgress
    let today: Day
    let ranges: [TimeRange]
    @Binding var range: TimeRange
    @Environment(\.rowDensity) private var density
    /// The hovered day rather than its value, so a reload under the pointer
    /// shows the new value.
    @State private var scrubbedDay: Day?

    var body: some View {
        let scrubbed = scrubbedDay.flatMap(exact(on:))
        VStack(alignment: .leading, spacing: Spacing.m) {
            if density == .regular {
                HStack(alignment: .top, spacing: Spacing.m) {
                    figure(scrubbed)
                    Spacer(minLength: Spacing.s)
                    rangeButtons
                }
            } else {
                figure(scrubbed)
                rangeButtons
            }
            Group {
                if visible == nil {
                    message("Loading…")
                } else if drawn.count > 1 {
                    GoalHistoryChart(
                        series: drawn, goal: goal, progress: progress, today: today,
                        scrubbed: scrubbed, scrubbedDay: $scrubbedDay)
                } else {
                    message("There's no balance history for this goal yet.")
                }
            }
            .frame(height: 200 * TextSize.current.scale)
        }
        .onChange(of: range) { _, _ in scrubbedDay = nil }
    }

    private func exact(on day: Day) -> DailyTotal? {
        guard let visible, let first = visible.first else { return nil }
        let index = day.ordinal - first.day.ordinal
        return visible.indices.contains(index) ? visible[index] : nil
    }

    /// Two lines either way, one each, so hovering never moves the chart.
    private func figure(_ scrubbed: DailyTotal?) -> some View {
        let reading = GoalReading(goal: goal, progress: progress, today: today)
        return VStack(alignment: .leading, spacing: Spacing.xs) {
            Text((scrubbed?.total ?? reading.figure).wholeDollars)
                .font(Typeface.heading).foregroundStyle(Palette.ink).privateAmount()
            Group {
                if let scrubbed {
                    HStack(spacing: 0) {
                        Text("On \(scrubbed.day.startDate(in: .current).formatted(date: .abbreviated, time: .omitted))")
                        Text(" · \(reading.percent(at: scrubbed.total))% of \(progress.target.wholeDollars)").privateAmount()
                    }
                } else {
                    Text(reading.toGoLine).privateAmount()
                }
            }
            .font(Typeface.detail).foregroundStyle(Palette.inkSecondary)
        }
        .monospacedDigit()
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }

    private var rangeButtons: some View {
        HStack(spacing: Spacing.xs) {
            ForEach(ranges, id: \.self) { option in
                Button(option.rawValue) { withAnimation(Motion.change) { range = option } }
                    .buttonStyle(RangeButtonStyle(selected: option == range))
            }
        }
    }

    private func message(_ text: String) -> some View {
        Text(text).font(Typeface.body).foregroundStyle(Palette.inkSecondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A goal's measured value over time, with its target, its minimum if it's a
/// range, its target date, and the current pace carried forward to the target.
struct GoalHistoryChart: View {
    /// What's drawn: already trimmed to the range and averaged.
    let series: [DailyTotal]
    let goal: Goal
    let progress: GoalProgress
    let today: Day
    /// The hovered day's exact value.
    let scrubbed: DailyTotal?
    @Binding var scrubbedDay: Day?
    @Environment(\.scrollActivity) private var scrollActivity
    private var isScrolling: Bool { scrollActivity?.isScrolling ?? false }
    @AppStorage(HideAmounts.key) private var amountsHidden = false

    private static let projectionSeries = "Projection"

    var body: some View {
        let reading = GoalReading(goal: goal, progress: progress, today: today)
        // A goal already reached has nothing left to project.
        let projection = reading.isReached ? nil : progress.projectionLine(today: today)
        let start = series.first?.day ?? today
        let end = domainEnd(projection: projection)
        let range = valueRange(projection: projection)
        Chart {
            ForEach(series, id: \.day) { point in
                // The soft fill runs from the bottom of the chart, not from zero.
                AreaMark(
                    x: .value("Day", point.day.startDate(in: .current)),
                    yStart: .value("Floor", range.floor), yEnd: .value("Value", point.total.chartValue),
                    series: .value("Series", "History")
                )
                .foregroundStyle(
                    LinearGradient(
                        colors: [Palette.ink.opacity(0.14), Palette.ink.opacity(0)],
                        startPoint: .top, endPoint: .bottom)
                )
                .interpolationMethod(.catmullRom)
                LineMark(
                    x: .value("Day", point.day.startDate(in: .current)), y: .value("Value", point.total.chartValue),
                    series: .value("Series", "History")
                )
                .foregroundStyle(Palette.ink)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.catmullRom)
            }
            if let minimum = goal.targetMin, progress.target > minimum {
                RuleMark(y: .value("Minimum", minimum.chartValue))
                    .foregroundStyle(Palette.inkSecondary.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text("Minimum").font(Typeface.caption).foregroundStyle(Palette.inkSecondary)
                    }
            }
            RuleMark(y: .value("Target", progress.target.chartValue))
                .foregroundStyle(Palette.inkSecondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                .annotation(position: .top, alignment: .trailing, spacing: 2) {
                    Text("Target \(GoalLifecycle.compactDollars(progress.target))")
                        .font(Typeface.detail).foregroundStyle(Palette.inkSecondary).privateAmount()
                }
            // No label of its own: it would land on the time axis's last tick at
            // narrow widths. The caption under the chart names it.
            if let date = goal.targetDate, Self.drawsTargetDate(goal: goal, progress: progress, today: today, start: start) {
                RuleMark(x: .value("Target date", date.startDate(in: .current)))
                    .foregroundStyle(Palette.inkSecondary.opacity(0.4))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
            if let projection {
                ForEach(projection, id: \.day) { point in
                    LineMark(
                        x: .value("Day", point.day.startDate(in: .current)), y: .value("Value", point.total.chartValue),
                        series: .value("Series", Self.projectionSeries)
                    )
                    .foregroundStyle(Palette.ink.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [6, 5]))
                }
            }
            if let reached = reading.achieved, reached.day >= start {
                let onLine = (NetWorthSeries.value(on: reached.day, in: series) ?? reached.value).chartValue
                PointMark(x: .value("Day", reached.day.startDate(in: .current)), y: .value("Value", onLine))
                    .symbol { Circle().strokeBorder(Palette.onPace, lineWidth: 2).background(Circle().fill(Palette.surface)).frame(width: 11, height: 11) }
                    // No label of its own. Charts drew one about 55 pt above and 40 pt left of
                    // the marker, even with an explicit anchor, size and overflow rule. The
                    // header status and the figure line under it already say when it was reached.
                    .accessibilityLabel("Reached on \(reached.day.startDate(in: .current).formatted(date: .abbreviated, time: .omitted))")
            }
            if let scrubbed {
                RuleMark(x: .value("Day", scrubbed.day.startDate(in: .current)))
                    .foregroundStyle(Palette.inkSecondary.opacity(0.4))
            }
            // On the drawn line; the figure above shows the exact day.
            if let dot = scrubbed ?? series.last {
                PointMark(
                    x: .value("Day", dot.day.startDate(in: .current)),
                    y: .value("Value", (NetWorthSeries.value(on: dot.day, in: series) ?? dot.total).chartValue)
                )
                .symbol { Circle().fill(Palette.ink).overlay(Circle().strokeBorder(Palette.surface, lineWidth: 2.5)).frame(width: 13, height: 13) }
            }
        }
        .chartXScale(domain: start.startDate(in: .current)...max(end, start).startDate(in: .current))
        .chartYScale(domain: range.floor...range.ceiling)
        .chartXAxis { timeAxis() }
        .chartYAxis { moneyAxis() }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    // While the page scrolls, the chart moving under the pointer isn't a scrub.
                    .allowsHitTesting(!isScrolling)
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let location):
                            guard !isScrolling, let plot = proxy.plotFrame else { return }
                            let day = day(atX: location.x - geometry[plot].origin.x, in: proxy)
                            // Each change redraws the chart, so only a new day counts.
                            if day != scrubbedDay { scrubbedDay = day }
                        case .ended:
                            if scrubbedDay != nil { scrubbedDay = nil }
                        }
                    }
            }
        }
        .accessibilityLabel(summary)
    }

    /// The day under the pointer. None past today, where the chart only has the
    /// projection: there's no progress to read there yet.
    private func day(atX x: CGFloat, in proxy: ChartProxy) -> Day? {
        guard let date: Date = proxy.value(atX: x), let first = series.first?.day else { return nil }
        let day = Day(date, in: .current)
        return day > today ? nil : max(day, first)
    }

    /// The chart runs to today, the projected day, and the target date when it's near.
    private func domainEnd(projection: [DailyTotal]?) -> Day {
        Self.domainEnd(goal: goal, today: today, projection: projection)
    }

    private static func domainEnd(goal: Goal, today: Day, projection: [DailyTotal]?) -> Day {
        var end = today
        if let last = projection?.last?.day { end = max(end, last) }
        if let date = goal.targetDate, date <= today.addingMonths(60) { end = max(end, date) }
        return end
    }

    /// Whether the target date's line is drawn: the goal isn't reached, and
    /// the date falls inside the days the chart shows (from `start`).
    static func drawsTargetDate(goal: Goal, progress: GoalProgress, today: Day, start: Day) -> Bool {
        guard let date = goal.targetDate,
            !GoalReading(goal: goal, progress: progress, today: today).isReached
        else { return false }
        return date >= start && date <= domainEnd(goal: goal, today: today, projection: progress.projectionLine(today: today))
    }

    /// The value axis holds the line, the target and the projection, with
    /// room above for the target's label.
    private func valueRange(projection: [DailyTotal]?) -> (floor: Double, ceiling: Double) {
        var values = series.map(\.total.chartValue) + [progress.target.chartValue]
        if let minimum = goal.targetMin { values.append(minimum.chartValue) }
        values += projection?.map(\.total.chartValue) ?? []
        let low = values.min() ?? 0, high = values.max() ?? 1
        let margin = max((high - low) * 0.12, 1)
        // A goal that has never been below $0 never draws below it either.
        let floor = low >= 0 ? max(low - margin, 0) : low - margin
        return (floor, high + margin * 1.4)
    }

    private var summary: String {
        guard !amountsHidden, let first = series.first, let last = series.last else { return "Goal history chart" }
        return "From \(first.total.wholeDollars) to \(last.total.wholeDollars) over the range; target \(progress.target.wholeDollars)"
    }
}
