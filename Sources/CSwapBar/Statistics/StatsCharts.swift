import Charts
import CSwapKit
import SwiftUI

/// One bar per day or week, stacked by account while all are shown.
struct UsageChart: View {
    let figures: StatsFigures
    let selection: StatsSelection
    let metric: StatsMetric
    let palette: StatsPalette

    @Environment(AppModel.self) private var app
    @State private var pointed: Date?

    private struct Segment: Identifiable {
        var start: Date
        var series: StatsBucket
        var value: Int
        var id: String { "\(start.timeIntervalSince1970) \(series.rawValue)" }
    }

    private var unit: Calendar.Component { figures.isWeekly ? .weekOfYear : .day }

    private var series: [StatsBucket] {
        let order: [StatsBucket]
        switch selection {
        case .all: order = palette.allSeries
        case let .bucket(bucket): order = [bucket]
        }
        return order.filter { bucket in figures.bins.contains { ($0.parts[bucket]?.value(metric) ?? 0) > 0 } }
    }

    private var pointedBin: StatsFigures.Bin? {
        guard let pointed else { return nil }
        return figures.bins.first { Calendar.current.isDate($0.start, equalTo: pointed, toGranularity: unit) }
    }

    var body: some View {
        let series = series
        let peak = figures.bins.map { $0.total(metric) }.max() ?? 0
        if peak == 0 {
            Text("Nothing in this range.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: 200)
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                chart(series, peak: peak)
                HStack(alignment: .top) {
                    if selection == .all { legend(series) }
                    Spacer(minLength: 0)
                    Text(summary)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
        }
    }

    private func chart(_ series: [StatsBucket], peak: Int) -> some View {
        let segments = figures.bins.flatMap { bin in
            series.compactMap { bucket in
                bin.parts[bucket].map { Segment(start: bin.start, series: bucket, value: $0.value(metric)) }
            }
        }
        return Chart {
            if let bin = pointedBin {
                RuleMark(x: .value("Day", bin.start, unit: unit))
                    .foregroundStyle(Color.secondary.opacity(0.35))
                    .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        tooltip(bin, series: series)
                    }
            }
            ForEach(segments) { segment in
                BarMark(
                    x: .value("Day", segment.start, unit: unit),
                    y: .value(metric.title, segment.value),
                    width: .ratio(0.72)
                )
                .cornerRadius(2)
                .foregroundStyle(by: .value("Account", segment.series.rawValue))
            }
        }
        .chartForegroundStyleScale(domain: series.map(\.rawValue), range: colors(series))
        .chartLegend(.hidden)
        .chartYScale(domain: 0...Double(peak) * 1.08)
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Theme.hairline)
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(TokenFormat.axis(Int(number))) }
                }
            }
        }
        .chartXAxis {
            if figures.bins.count <= 8 {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                    AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                }
            }
        }
        .chartXSelection(value: $pointed)
        // Room for the tooltip above the tallest bar.
        .padding(.top, Theme.Space.xl)
        .frame(height: 240)
        .accessibilityLabel("\(metric.title) \(figures.isWeekly ? "per week" : "per day")")
    }

    private func colors(_ series: [StatsBucket]) -> [Color] {
        selection == .all ? series.map(palette.color) : [palette.color(selection)]
    }

    private func tooltip(_ bin: StatsFigures.Bin, series: [StatsBucket]) -> some View {
        let parts = series.compactMap { bucket -> (StatsBucket, Int)? in
            guard let value = bin.parts[bucket]?.value(metric), value > 0 else { return nil }
            return (bucket, value)
        }
        return VStack(alignment: .leading, spacing: 3) {
            Text(dateText(bin.start)).font(.caption).foregroundStyle(.secondary)
            Text("\(TokenFormat.compact(bin.total(metric))) \(metric.unit)").font(.callout.weight(.semibold).monospacedDigit())
            if parts.count > 1 {
                ForEach(parts, id: \.0) { bucket, value in
                    HStack(spacing: 5) {
                        Circle().fill(palette.color(bucket)).frame(width: 7, height: 7)
                        Text(palette.title(bucket, names: app.names))
                        Spacer(minLength: 10)
                        Text(TokenFormat.compact(value)).monospacedDigit()
                    }
                    .font(.caption)
                }
            }
        }
        .fixedSize()
        .padding(8)
        .background(Color(nsColor: .windowBackgroundColor), in: .rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.hairline))
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
    }

    private func legend(_ series: [StatsBucket]) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 110), spacing: Theme.Space.m, alignment: .leading)],
            alignment: .leading, spacing: 4
        ) {
            ForEach(series, id: \.self) { bucket in
                HStack(spacing: 5) {
                    Circle().fill(palette.color(bucket)).frame(width: 8, height: 8)
                    Text(palette.title(bucket, names: app.names)).lineLimit(1).truncationMode(.middle)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(maxWidth: 480)
    }

    private func dateText(_ date: Date) -> String {
        let day = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
        return figures.isWeekly ? "Week from \(date.formatted(.dateTime.month(.abbreviated).day()))" : day
    }

    private var summary: String {
        let active = figures.bins.map { $0.total(metric) }.filter { $0 > 0 }
        let average = active.reduce(0, +) / max(active.count, 1)
        return "Average \(TokenFormat.compact(average)) per active \(figures.isWeekly ? "week" : "day")"
    }
}

/// Year grid like GitHub's and Claude Code's /stats: one column per week,
/// Monday on top, four steps of the selection's color.
struct ActivityHeatmap: View {
    let counts: [String: Int]
    let color: Color

    private static let labelWidth: CGFloat = 32
    private static let headerHeight: CGFloat = 18
    private static let gap: CGFloat = 3
    private static let weeks = 53
    private static let steps = [0, 0.3, 0.5, 0.75, 1]
    private static let keys = StatsFigures.dayFormatter()

    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }()

    @State private var hovered: (date: Date, count: Int)?
    @State private var width: CGFloat = 600

    private var step: CGFloat { max(6, (width - Self.labelWidth) / CGFloat(Self.weeks)) }

    var body: some View {
        let scale = HeatmapScale(counts)
        let weeks = columns()
        let active = counts.values.filter { $0 > 0 }.count
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            grid(weeks, scale: scale)
                .frame(height: Self.headerHeight + 7 * step - Self.gap)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }

            HStack(spacing: 4) {
                if let hovered {
                    Text("\(hovered.date.formatted(date: .abbreviated, time: .omitted)): \(TokenFormat.compact(hovered.count)) fresh tokens")
                        .monospacedDigit()
                } else {
                    Text(active == 1 ? "1 active day" : "\(active) active days")
                }
                Spacer()
                Text("Less")
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(fill(level))
                        .frame(width: 10, height: 10)
                }
                Text("More")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity in the last 12 months")
        .accessibilityValue("\(active) active days")
    }

    private func fill(_ level: Int) -> Color {
        level == 0 ? Theme.trackFill : color.opacity(Self.steps[level])
    }

    private func grid(_ weeks: [Date], scale: HeatmapScale) -> some View {
        let step = step
        let cell = step - Self.gap
        return ZStack(alignment: .topLeading) {
            ForEach(monthLabels(weeks), id: \.column) { label in
                Text(label.text).offset(x: Self.labelWidth + CGFloat(label.column) * step)
            }
            ForEach([(0, "Mon"), (2, "Wed"), (4, "Fri")], id: \.0) { row, text in
                Text(text).offset(y: Self.headerHeight + CGFloat(row) * step + (cell - 13) / 2)
            }
            Canvas { context, _ in
                let today = calendar.startOfDay(for: Date())
                for (column, start) in weeks.enumerated() {
                    for row in 0..<7 {
                        guard let date = calendar.date(byAdding: .day, value: row, to: start), date <= today else { continue }
                        let level = scale.level(counts[Self.keys.string(from: date)] ?? 0)
                        let rect = CGRect(
                            x: Self.labelWidth + CGFloat(column) * step, y: Self.headerHeight + CGFloat(row) * step,
                            width: cell, height: cell
                        )
                        context.fill(Path(roundedRect: rect, cornerRadius: min(3, cell / 4), style: .continuous), with: .color(fill(level)))
                    }
                }
            }
            .onContinuousHover { phase in
                guard case let .active(point) = phase else { hovered = nil; return }
                let column = Int((point.x - Self.labelWidth) / step)
                let row = Int((point.y - Self.headerHeight) / step)
                guard weeks.indices.contains(column), (0..<7).contains(row),
                      let date = calendar.date(byAdding: .day, value: row, to: weeks[column]), date <= Date()
                else { hovered = nil; return }
                hovered = (date, counts[Self.keys.string(from: date)] ?? 0)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func columns() -> [Date] {
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: Date())?.start else { return [] }
        return (0..<Self.weeks).compactMap { calendar.date(byAdding: .weekOfYear, value: $0 - (Self.weeks - 1), to: thisWeek) }
    }

    private func monthLabels(_ weeks: [Date]) -> [(column: Int, text: String)] {
        var labels: [(column: Int, text: String)] = []
        var lastMonth = -1
        for (column, start) in weeks.enumerated() {
            let month = calendar.component(.month, from: start)
            guard month != lastMonth else { continue }
            lastMonth = month
            // A month of which only the last days are in view gets no label.
            if let previous = labels.last, column - previous.column < 3 { labels.removeLast() }
            if weeks.count - column >= 2 { labels.append((column, start.formatted(.dateTime.month(.abbreviated)))) }
        }
        return labels
    }
}
