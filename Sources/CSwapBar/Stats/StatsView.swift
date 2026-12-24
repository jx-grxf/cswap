import CSwapKit
import SwiftUI

struct StatsView: View {
    @State private var model = StatsModel.shared

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            StatsSidebar(model: model)
                .frame(width: 230)
                .navigationSplitViewColumnWidth(min: 230, ideal: 230, max: 230)
                .toolbar(removing: .sidebarToggle)
        } detail: {
            StatsDetail(model: model)
                .navigationTitle("Statistics")
                .navigationSubtitle("\(model.selection.title) · \(model.range.title)")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Picker("Range", selection: $model.range) {
                            ForEach(StatsRange.allCases, id: \.self) { range in
                                Text(range.shortTitle).tag(range)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .help("Time range")
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            model.refresh()
                        } label: {
                            if model.isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .help("Read new transcript lines")
                        .accessibilityLabel("Refresh")
                        .disabled(model.isRefreshing)
                    }
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(minWidth: 820, minHeight: 560)
    }
}

// MARK: - Sidebar

private struct StatsSidebar: View {
    @Bindable var model: StatsModel

    private var accounts: [StatsReport.AccountLine] { model.report?.accounts ?? [] }

    var body: some View {
        List(selection: Binding(get: { model.selection }, set: { if let value = $0 { model.selection = value } })) {
            row(.all, title: "All accounts", subtitle: nil, color: StatsTint.tokens, tokens: accounts.reduce(0) { $0 + $1.tokens.total })

            Section("Accounts") {
                ForEach(accounts.filter { $0.bucket.seatSlug != nil && ($0.tokens.total > 0 || !model.isRemoved($0.bucket)) }) { line in
                    let slug = line.bucket.seatSlug ?? ""
                    row(
                        .bucket(line.bucket),
                        title: line.bucket.title,
                        subtitle: model.isRemoved(line.bucket) ? "Removed" : model.emails[slug],
                        color: StatsTint.color(for: line.bucket, in: model.buckets),
                        tokens: line.tokens.total
                    )
                }
            }

            let others = accounts.filter { $0.bucket.seatSlug == nil && $0.tokens.total > 0 }
            if !others.isEmpty {
                Section("Not tied to an account") {
                    ForEach(others) { line in
                        row(.bucket(line.bucket), title: line.bucket.title, subtitle: nil, color: .gray, tokens: line.tokens.total)
                            .help(line.bucket.explanation ?? "")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ selection: StatsSelection, title: String, subtitle: String?, color: Color, tokens: Int) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .lineLimit(1)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 4)
            Text(TokenFormat.compact(tokens))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .tag(selection)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Detail

private struct StatsDetail: View {
    let model: StatsModel

    var body: some View {
        if let report = model.report, let snapshot = model.snapshot, !snapshot.isEmpty {
            ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Color.clear.frame(height: 0).id("top")
                    StatsHero(report: report, color: StatsTint.color(for: model.selection, in: model.buckets))
                    StatsTiles(report: report)
                    StatsCard("Activity", trailing: "Last 12 months") {
                        ActivityHeatmap(counts: report.heatmap, color: StatsTint.color(for: model.selection, in: model.buckets))
                    }
                    StatsCard("Tokens per day") {
                        DailyTokensChart(report: report, buckets: model.buckets, selectionColor: StatsTint.color(for: model.selection, in: model.buckets))
                    }
                    if model.selection == .all {
                        StatsCard("Accounts") {
                            AccountBreakdown(report: report, model: model)
                        }
                    }
                    HStack(alignment: .top, spacing: 16) {
                        StatsCard("Tokens by type") {
                            TokenTypeBreakdown(tokens: report.tokens, color: StatsTint.color(for: model.selection, in: model.buckets))
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                        StatsCard("Apps") {
                            SourceBreakdown(sources: report.sources, total: report.tokens.total, color: StatsTint.color(for: model.selection, in: model.buckets))
                        }
                        .frame(maxHeight: .infinity, alignment: .top)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    StatsCard("Models") {
                        ModelBreakdown(report: report, color: StatsTint.color(for: model.selection, in: model.buckets))
                    }
                    footnote(report)
                }
                .padding(24)
                .frame(maxWidth: 1100, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: model.selection) {
                proxy.scrollTo("top", anchor: .top)
            }
            }
        } else if model.isRefreshing || model.snapshot == nil {
            VStack(spacing: 10) {
                ProgressView()
                Text("Reading Claude Code transcripts…")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView(
                "No usage yet",
                systemImage: "chart.bar",
                description: Text("Statistics appear once Claude Code has run in one of your accounts.")
            )
        }
    }

    private func footnote(_ report: StatsReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Each reply is counted once. Claude Code's /stats counts one line per content block, and in every account it sees the shared transcripts of all accounts, so its numbers are higher.")
            if report.cost != nil {
                Text("Cost is what these tokens would cost at API list prices (LiteLLM price list), not what a subscription bills.")
            }
            if report.accounts.contains(where: { $0.bucket == .deletedTranscripts && $0.tokens.total > 0 }) {
                Text("Deleted transcripts: \(StatsBucket.deletedTranscripts.explanation ?? "")")
            }
            if !report.unpricedModels.isEmpty {
                Text("No price known for \(report.unpricedModels.map(ModelName.display).joined(separator: ", ")).")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Building blocks

struct StatsCard<Content: View>: View {
    let title: String
    let trailing: String?
    @ViewBuilder let content: Content

    init(_ title: String, trailing: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.headline)
                Spacer()
                if let trailing {
                    Text(trailing)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

private struct StatsHero: View {
    let report: StatsReport
    let color: Color

    var body: some View {
        HStack(alignment: .lastTextBaseline, spacing: 24) {
            VStack(alignment: .leading, spacing: 2) {
                Text(TokenFormat.compact(report.tokens.total))
                    .font(.system(size: 44, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(color)
                    .contentTransition(.numericText())
                Text("tokens")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let cost = report.cost {
                VStack(alignment: .leading, spacing: 2) {
                    Text("≈ " + TokenFormat.cost(cost))
                        .font(.system(size: 28, weight: .medium, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText())
                    Text("at API prices")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct StatsTiles: View {
    let report: StatsReport

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMM d")
        return formatter
    }()

    private var tiles: [(String, String, String?)] {
        [
            ("Sessions", TokenFormat.compact(report.sessions), nil),
            ("Replies", TokenFormat.compact(report.messages), nil),
            ("Active days", "\(report.activeDays)", "of \(report.rangeDays)"),
            ("Favorite model", report.favoriteModel.map(ModelName.display) ?? "–", nil),
            ("Longest streak", "\(report.longestStreak)", report.longestStreak == 1 ? "day" : "days"),
            ("Current streak", "\(report.currentStreak)", report.currentStreak == 1 ? "day" : "days"),
            ("Most active day", report.mostActiveDay.map { Self.dayFormatter.string(from: $0) } ?? "–", nil),
            ("Longest session", report.longestSession.map(TokenFormat.duration) ?? "–", nil),
        ]
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
            ForEach(tiles, id: \.0) { title, value, unit in
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(value)
                            .font(.title3.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                        if let unit {
                            Text(unit)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardFill, in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ShareBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.trackFill)
                Capsule()
                    .fill(color)
                    .frame(width: max(fraction > 0 ? 3 : 0, proxy.size.width * min(1, fraction)))
            }
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

private struct AccountBreakdown: View {
    let report: StatsReport
    let model: StatsModel

    var body: some View {
        let lines = report.accounts.filter { $0.tokens.total > 0 }
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
            GridRow {
                Text("Account")
                Text("")
                Text("Tokens").gridColumnAlignment(.trailing)
                Text("Sessions").gridColumnAlignment(.trailing)
                Text("Cost").gridColumnAlignment(.trailing)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            ForEach(lines) { line in
                GridRow {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(StatsTint.color(for: line.bucket, in: model.buckets))
                                .frame(width: 8, height: 8)
                            Text(line.bucket.title)
                            if model.isRemoved(line.bucket) {
                                Text("removed")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        if !line.sources.isEmpty {
                            Text(line.sources.map { "\($0.source) \(TokenFormat.compact($0.tokens))" }.joined(separator: " · "))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .help(line.bucket.explanation ?? "")
                    .layoutPriority(1)
                    ShareBar(fraction: line.share, color: StatsTint.color(for: line.bucket, in: model.buckets))
                        .frame(width: 120)
                    Text(TokenFormat.compact(line.tokens.total)).monospacedDigit()
                    Text(TokenFormat.compact(line.sessions)).monospacedDigit()
                    Text(line.cost.map(TokenFormat.cost) ?? "–").monospacedDigit()
                }
            }
        }
    }
}

private struct TokenTypeBreakdown: View {
    let tokens: TokenCounts
    let color: Color

    private var parts: [(String, Int)] {
        [
            ("Cache read", tokens.cacheRead),
            ("Cache write", tokens.cacheWrite),
            ("Output", tokens.output),
            ("Input", tokens.input),
        ]
    }

    /// Share of prompt tokens served from the cache.
    private var cacheHitRate: Double? {
        let prompt = tokens.cacheRead + tokens.cacheWrite + tokens.input
        return prompt > 0 ? Double(tokens.cacheRead) / Double(prompt) : nil
    }

    var body: some View {
        let largest = Double(max(parts.map(\.1).max() ?? 1, 1))
        VStack(alignment: .leading, spacing: 12) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(parts, id: \.0) { title, value in
                    GridRow {
                        Text(title)
                        ShareBar(fraction: Double(value) / largest, color: color)
                            .frame(minWidth: 60)
                        Text(TokenFormat.compact(value))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                        Text(TokenFormat.percent(Double(value) / Double(max(tokens.total, 1))))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            if let cacheHitRate {
                Text("\(TokenFormat.percent(cacheHitRate)) of prompt tokens came from the cache")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}

private struct SourceBreakdown: View {
    let sources: [(source: String, tokens: Int)]
    let total: Int
    let color: Color

    var body: some View {
        if sources.isEmpty {
            Text("No usage in this range.")
                .foregroundStyle(.secondary)
        } else {
            let largest = Double(max(sources.map(\.tokens).max() ?? 1, 1))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(sources, id: \.source) { item in
                    GridRow {
                        Text(item.source)
                            .lineLimit(1)
                        ShareBar(fraction: Double(item.tokens) / largest, color: color)
                            .frame(minWidth: 60)
                        Text(TokenFormat.compact(item.tokens))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                        Text(TokenFormat.percent(Double(item.tokens) / Double(max(total, 1))))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .font(.callout)
        }
    }
}

private struct ModelBreakdown: View {
    let report: StatsReport
    let color: Color

    var body: some View {
        if report.models.isEmpty {
            Text("No usage in this range.")
                .foregroundStyle(.secondary)
        } else {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Model")
                    Text("")
                    Text("Tokens").gridColumnAlignment(.trailing)
                    Text("Share").gridColumnAlignment(.trailing)
                    Text("Output").gridColumnAlignment(.trailing)
                    Text("Replies").gridColumnAlignment(.trailing)
                    Text("Cost").gridColumnAlignment(.trailing)
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                ForEach(report.models) { line in
                    GridRow {
                        Text(line.displayName)
                            .help(line.model)
                            .layoutPriority(1)
                        ShareBar(fraction: line.share, color: color)
                            .frame(width: 140)
                        Text(TokenFormat.compact(line.tokens.total)).monospacedDigit()
                        Text(TokenFormat.percent(line.share)).monospacedDigit()
                        Text(TokenFormat.compact(line.tokens.output)).monospacedDigit()
                        Text(line.messages > 0 ? TokenFormat.compact(line.messages) : "–").monospacedDigit()
                        Text(line.cost.map(TokenFormat.cost) ?? "–").monospacedDigit()
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}
