import CSwapKit
import SwiftUI

struct StatsView: View {
    @State private var model: StatsModel

    init(model: StatsModel? = nil) {
        _model = State(initialValue: model ?? .shared)
    }

    var body: some View {
        NavigationSplitView(columnVisibility: .constant(.all)) {
            StatsSidebar(model: model)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(min: 230, ideal: 230, max: 230)
        } detail: {
            detail
                .navigationTitle("Statistics")
                .toolbar { toolbar }
        }
        .navigationSplitViewStyle(.balanced)
    }

    @ViewBuilder
    private var detail: some View {
        switch model.phase {
        case .opening:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .firstScan:
            VStack(spacing: Theme.Space.m) {
                ProgressView()
                Text("Reading your transcripts for the first time").font(.headline)
                Text("A long history takes a few minutes. You can close this window, the reading goes on.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(Theme.Space.xxl)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty:
            ContentUnavailableView(
                "No usage yet", systemImage: "chart.bar",
                description: Text("Numbers appear here after the first Claude Code session with one of your accounts.")
            )
        case .ready:
            if let page = model.page { StatsPageView(page: page, model: model) }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Picker("Range", selection: $model.range) {
                ForEach(StatsRange.allCases, id: \.self) { Text($0.shortTitle).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        ToolbarItem(placement: .primaryAction) {
            Button { model.refresh() } label: {
                if model.isRefreshing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .keyboardShortcut("r")
            .help("Read new transcripts")
            .accessibilityLabel("Refresh")
            .disabled(model.isRefreshing)
        }
    }
}

// MARK: - Sidebar

private struct StatsSidebar: View {
    @Bindable var model: StatsModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let lines = model.page?.report.accounts ?? []
        let accounts = lines.filter { $0.bucket.seatSlug != nil && ($0.tokens.total > 0 || !model.isRemoved($0.bucket)) }
        // A few accounts all fit; of many only those with numbers help.
        let shown = accounts.count < Theme.searchThreshold
            ? accounts : accounts.filter { $0.tokens.total > 0 || model.selection == .bucket($0.bucket) }
        List(selection: Binding(get: { model.selection }, set: { if let value = $0 { model.selection = value } })) {
            row(.all, title: "All accounts", color: StatsTint.total, tokens: lines.reduce(TokenCounts()) { $0 + $1.tokens })
            Section("Accounts") {
                ForEach(shown) { line in
                    row(
                        .bucket(line.bucket), title: app.names.bucket(line.bucket),
                        subtitle: subtitle(line.bucket), color: model.palette.color(line.bucket), tokens: line.tokens
                    )
                }
                if shown.count < accounts.count {
                    Text("\(accounts.count - shown.count) without usage in this range")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            let rest = lines.filter { $0.bucket.seatSlug == nil && $0.tokens.total > 0 }
            if !rest.isEmpty {
                Section("Not tied to an account") {
                    ForEach(rest) { line in
                        row(.bucket(line.bucket), title: line.bucket.title, color: StatsTint.noAccount, tokens: line.tokens)
                            .help(line.bucket.explanation ?? "")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func subtitle(_ bucket: StatsBucket) -> String? {
        if model.isRemoved(bucket) { return "Removed" }
        return bucket.seatSlug.flatMap(app.accounts.item).flatMap { app.names.email($0.account) }
    }

    private func row(
        _ selection: StatsSelection, title: String, subtitle: String? = nil, color: Color, tokens: TokenCounts
    ) -> some View {
        HStack(spacing: Theme.Space.s) {
            Circle().fill(color).frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .truncationMode(.middle)
            Spacer(minLength: 4)
            Text(TokenFormat.compact(tokens.fresh))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .tag(selection)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(TokenFormat.compact(tokens.fresh)) fresh tokens")
    }
}

// MARK: - Page

private struct StatsPageView: View {
    let page: StatsModel.Page
    @Bindable var model: StatsModel
    @Environment(AppModel.self) private var app

    private var report: StatsReport { page.report }
    private var color: Color { model.palette.color(report.selection) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                header
                StatsHeadline(report: report, hasPrices: model.hasPrices)
                StatsCard(page.figures.isWeekly ? "Per week" : "Per day") {
                    Picker("Show", selection: $model.metric) {
                        ForEach(StatsMetric.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                } content: {
                    UsageChart(figures: page.figures, selection: report.selection, metric: model.metric, palette: model.palette)
                }
                if report.selection == .all {
                    StatsCard("Accounts") { AccountTable(report: report, model: model) }
                }
                StatsCard("Models") { ModelTable(report: report, color: color) }
                StatsTiles(report: report)
                StatsCard("Last 12 months") {
                    Text("Fresh tokens per day").font(.caption).foregroundStyle(.secondary)
                } content: {
                    ActivityHeatmap(counts: page.figures.heatmap, color: color)
                }
                HStack(alignment: .top, spacing: Theme.Space.l) {
                    StatsCard("Kinds of tokens") { TokenKinds(tokens: report.tokens, color: color) }
                    StatsCard("Where it ran") { SourceTable(sources: page.figures.sources, color: color) }
                }
                .fixedSize(horizontal: false, vertical: true)
                notes
            }
            .padding(Theme.Space.xl)
            .frame(maxWidth: 1100)
            .frame(maxWidth: .infinity)
        }
        .id(report.selection)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).foregroundStyle(.secondary)
            if case let .bucket(bucket) = report.selection, let explanation = bucket.explanation {
                Text(explanation)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 4)
            }
        }
    }

    private var title: String {
        switch report.selection {
        case .all: return "All accounts"
        case let .bucket(bucket): return app.names.bucket(bucket)
        }
    }

    private var subtitle: String {
        _ = app.clock.now
        let read = model.updatedAt.map { ", read \(Remaining.age(of: $0))" } ?? ""
        return report.range.title + read
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("How this is counted").font(.callout.weight(.semibold)).foregroundStyle(.primary)
            Text("Every reply counts once. Claude Code's /stats adds up each line of a reply and shows the shared transcripts in every account, so its numbers are higher.")
            Text("A reply belongs to the account it ran with, also when the session moved in between.")
            if report.accounts.contains(where: { $0.bucket == .deletedTranscripts && $0.tokens.total > 0 }) {
                Text("Deleted transcripts are an estimate from Claude Code's own daily totals.")
            }
            if model.hasPrices {
                Text("Prices come from the LiteLLM price list and are updated once a day.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, Theme.Space.xs)
    }
}
