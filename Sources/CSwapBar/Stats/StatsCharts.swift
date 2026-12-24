import Charts
import CSwapKit
import SwiftUI

/// Year grid like GitHub and Claude Code's /stats: one column per week,
/// Monday on top, four shades of the selection's color.
struct ActivityHeatmap: View {
    let counts: [String: Int]
    let color: Color

    private static let labelWidth: CGFloat = 30
    private static let gap: CGFloat = 3
    private static let weeks = 53

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.firstWeekday = 2
        return calendar
    }

    private static let keyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private static let monthFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM")
        return formatter
    }()

    private static let tooltipFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        return formatter
    }()

    @State private var hovered: (date: Date, count: Int)?
    @State private var width: CGFloat = 600

    private var step: CGFloat { max(6, (width - Self.labelWidth) / CGFloat(Self.weeks)) }

    var body: some View {
        let scale = HeatmapScale(counts)
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { _ in
                let step = step
                let cell = step - Self.gap
                let weeks = columns()
                ZStack(alignment: .topLeading) {
                    ForEach(Array(monthLabels(weeks).enumerated()), id: \.offset) { _, label in
                        Text(label.text)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .offset(x: Self.labelWidth + CGFloat(label.column) * step, y: 0)
                    }
                    ForEach([0, 2, 4], id: \.self) { row in
                        Text(["Mon", "", "Wed", "", "Fri"][row])
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .offset(x: 0, y: 16 + CGFloat(row) * step + (cell - 10) / 2)
                    }
                    Canvas { context, _ in
                        let today = calendar.startOfDay(for: Date())
                        for (column, weekStart) in weeks.enumerated() {
                            for row in 0..<7 {
                                guard let date = calendar.date(byAdding: .day, value: row, to: weekStart), date <= today else { continue }
                                let level = scale.level(counts[Self.keyFormatter.string(from: date)] ?? 0)
                                let rect = CGRect(x: Self.labelWidth + CGFloat(column) * step, y: 16 + CGFloat(row) * step, width: cell, height: cell)
                                let fill = level == 0 ? Theme.trackFill : color.opacity([0, 0.3, 0.5, 0.75, 1][level])
                                context.fill(Path(roundedRect: rect, cornerRadius: min(3, cell / 4), style: .continuous), with: .color(fill))
                            }
                        }
                    }
                    .onContinuousHover { phase in
                        switch phase {
                        case let .active(point):
                            let column = Int((point.x - Self.labelWidth) / step)
                            let row = Int((point.y - 16) / step)
                            guard (0..<weeks.count).contains(column), (0..<7).contains(row),
                                  let date = calendar.date(byAdding: .day, value: row, to: weeks[column]),
                                  date <= Date()
                            else { hovered = nil; return }
                            hovered = (date, counts[Self.keyFormatter.string(from: date)] ?? 0)
                        case .ended:
                            hovered = nil
                        }
                    }
                }
            }
            .frame(height: 16 + 7 * step - Self.gap)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }

            HStack(spacing: 4) {
                if let hovered {
                    Text("\(Self.tooltipFormatter.string(from: hovered.date)): \(TokenFormat.compact(hovered.count)) tokens")
                        .monospacedDigit()
                } else {
                    Text("\(counts.values.filter { $0 > 0 }.count) active days")
                }
                Spacer()
                Text("Less")
                ForEach(0..<5) { level in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(level == 0 ? Theme.trackFill : color.opacity([0, 0.3, 0.5, 0.75, 1][level]))
                        .frame(width: 10, height: 10)
                }
                Text("More")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity over the last 12 months: \(counts.values.filter { $0 > 0 }.count) active days")
    }

    private func columns() -> [Date] {
        let today = calendar.startOfDay(for: Date())
        guard let thisWeek = calendar.dateInterval(of: .weekOfYear, for: today)?.start else { return [] }
        return (0..<Self.weeks).compactMap { calendar.date(byAdding: .weekOfYear, value: $0 - (Self.weeks - 1), to: thisWeek) }
    }

    private func monthLabels(_ weeks: [Date]) -> [(column: Int, text: String)] {
        var labels: [(Int, String)] = []
        var lastMonth = -1
        for (column, start) in weeks.enumerated() {
            let month = calendar.component(.month, from: start)
            if month != lastMonth {
                if column > 0 || calendar.component(.day, from: start) <= 7 {
                    if let previous = labels.last, column - previous.0 < 3 { labels.removeLast() }
                    labels.append((column, Self.monthFormatter.string(from: start)))
                }
                lastMonth = month
            }
        }
        return labels
    }
}

/// Bars per day; stacked by account when all accounts are shown.
struct DailyTokensChart: View {
    let report: StatsReport
    let buckets: [StatsBucket]
    let selectionColor: Color

    @State private var selectedDate: Date?

    private struct Bar: Identifiable {
        var date: Date
        var bucket: StatsBucket?
        var tokens: Int
        var id: String { "\(date.timeIntervalSince1970)-\(bucket?.rawValue ?? "")" }
    }

    private var stacked: Bool { report.selection == .all }
    private var peak: Int { report.daily.map(\.tokens).max() ?? 0 }

    private var bars: [Bar] {
        report.daily.flatMap { day -> [Bar] in
            if stacked {
                return buckets.compactMap { bucket in
                    day.tokensByBucket[bucket].map { Bar(date: day.date, bucket: bucket, tokens: $0) }
                }
            }
            return [Bar(date: day.date, bucket: nil, tokens: day.tokens)]
        }
    }

    private var selectedDay: StatsReport.DayPoint? {
        guard let selectedDate else { return nil }
        let calendar = Calendar.current
        return report.daily.first { calendar.isDate($0.date, inSameDayAs: selectedDate) }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("EEE MMM d")
        return formatter
    }()

    var body: some View {
        let present = buckets.filter { bucket in report.daily.contains { $0.tokensByBucket[bucket] != nil } }
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(bars) { bar in
                    BarMark(
                        x: .value("Day", bar.date, unit: .day),
                        y: .value("Tokens", bar.tokens)
                    )
                    .foregroundStyle(by: .value("Account", bar.bucket?.title ?? report.selection.title))
                }
                if let selectedDay {
                    RuleMark(x: .value("Day", selectedDay.date, unit: .day))
                        .foregroundStyle(Color.secondary.opacity(0.3))
                        .zIndex(-1)
                }
            }
            .chartForegroundStyleScale(
                domain: stacked ? present.map(\.title) : [report.selection.title],
                range: stacked ? present.map { StatsTint.color(for: $0, in: buckets) } : [selectionColor]
            )
            .chartLegend(stacked ? .visible : .hidden)
            .chartLegend(position: .bottom, alignment: .leading)
            .chartYScale(domain: 0...Double(max(peak, 1)) * 1.12)
            .chartYAxis {
                AxisMarks(position: .leading) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let tokens = value.as(Double.self) { Text(TokenFormat.axis(Int(tokens))) }
                    }
                }
            }
            .chartXAxis {
                if report.daily.count <= 14 {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.weekday(.abbreviated).day(), centered: true)
                    }
                } else {
                    AxisMarks { _ in
                        AxisGridLine()
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                }
            }
            .chartXSelection(value: $selectedDate)
            .frame(height: 200)

            Group {
                if let day = selectedDay {
                    let parts = present.compactMap { bucket in
                        day.tokensByBucket[bucket].map { "\(bucket.title) \(TokenFormat.compact($0))" }
                    }
                    Text("\(Self.dayFormatter.string(from: day.date)): \(TokenFormat.compact(day.tokens)) tokens"
                        + (stacked && parts.count > 1 ? " · " + parts.joined(separator: " · ") : ""))
                } else if let top = report.daily.max(by: { $0.tokens < $1.tokens }), top.tokens > 0 {
                    let active = report.daily.filter { $0.tokens > 0 }
                    Text("Average \(TokenFormat.compact(active.reduce(0) { $0 + $1.tokens } / max(active.count, 1))) per active day · peak \(TokenFormat.compact(top.tokens)) on \(Self.dayFormatter.string(from: top.date)) · hover a bar for details")
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
    }
}
