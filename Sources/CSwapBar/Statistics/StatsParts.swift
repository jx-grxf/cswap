import CSwapKit
import SwiftUI

struct StatsCard<Accessory: View, Content: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory
    @ViewBuilder let content: Content

    init(_ title: String, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title
        self.accessory = accessory()
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.m) {
            HStack {
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                accessory
            }
            content
        }
        .padding(Theme.Space.l)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }
}

extension StatsCard where Accessory == EmptyView {
    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.init(title, accessory: { EmptyView() }, content: content)
    }
}

/// The three numbers that must not be mixed up.
struct StatsHeadline: View {
    let report: StatsReport
    let hasPrices: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            figure(TokenFormat.compact(report.tokens.fresh), "Fresh tokens", "New input and Claude's output.")
            divider
            figure(TokenFormat.compact(report.tokens.cached), "Cache tokens", "Context that is stored once and read again for every reply.")
            divider
            figure(cost.value, "At API prices", cost.detail)
        }
        .padding(.vertical, Theme.Space.l)
        .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
    }

    private var cost: (value: String, detail: String) {
        guard hasPrices else {
            return ("–", "The price list isn't loaded yet. It needs a connection once.")
        }
        let missing = report.unpricedModels.map(ModelName.display).joined(separator: ", ")
        guard let cost = report.cost else {
            return ("–", missing.isEmpty ? "No usage in this range." : "No price known for \(missing).")
        }
        let base = "What the tokens would cost on the API. Your plan doesn't bill them."
        return ("≈ " + TokenFormat.cost(cost), missing.isEmpty ? base : "Without \(missing), whose price isn't known.")
    }

    private var divider: some View {
        Rectangle().fill(Theme.hairline).frame(width: 1).frame(maxHeight: .infinity)
    }

    private func figure(_ value: String, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 32, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, Theme.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct StatsTiles: View {
    let report: StatsReport

    private struct Tile: Identifiable {
        var title: String
        var value: String
        var detail: String
        var id: String { title }
    }

    private var tiles: [Tile] {
        func days(_ count: Int) -> String { count == 1 ? "1 day" : "\(count) days" }
        return [
            Tile(title: "Sessions", value: report.sessions.formatted(), detail: "with at least one reply"),
            Tile(title: "Replies", value: TokenFormat.compact(report.messages), detail: "each counted once"),
            Tile(title: "Active days", value: "\(report.activeDays)", detail: "of \(days(report.rangeDays))"),
            Tile(title: "Most used model", value: report.favoriteModel.map(ModelName.display) ?? "–", detail: "by replies"),
            Tile(title: "Current streak", value: days(report.currentStreak), detail: "in a row until today"),
            Tile(title: "Longest streak", value: days(report.longestStreak), detail: "since the first session"),
            Tile(
                title: "Busiest day", value: report.mostActiveDay?.formatted(.dateTime.month(.abbreviated).day()) ?? "–",
                detail: "by all tokens"
            ),
            Tile(title: "Longest session", value: report.longestSession.map(TokenFormat.duration) ?? "–", detail: "first to last reply"),
        ]
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Theme.Space.m), count: 4), spacing: Theme.Space.m) {
            ForEach(tiles) { tile in
                VStack(alignment: .leading, spacing: 2) {
                    Text(tile.title).font(.callout).foregroundStyle(.secondary)
                    Text(tile.value)
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .minimumScaleFactor(0.7)
                    Text(tile.detail).font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                .padding(Theme.Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.cardFill, in: .rect(cornerRadius: Theme.cardRadius, style: .continuous))
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct ColumnTitle: View {
    let title: String
    init(_ title: String) { self.title = title }
    var body: some View {
        Text(title).font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }
}

private struct Number: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).monospacedDigit().lineLimit(1).fixedSize()
    }
}

struct AccountTable: View {
    let report: StatsReport
    let model: StatsModel
    @Environment(AppModel.self) private var app

    var body: some View {
        let lines = report.accounts.filter { $0.tokens.total > 0 }.sorted { $0.tokens.fresh > $1.tokens.fresh }
        let largest = Double(max(lines.first?.tokens.fresh ?? 0, 1))
        if lines.isEmpty {
            NoUsage()
        } else {
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: 10) {
                GridRow {
                    ColumnTitle("Account")
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ColumnTitle("Fresh tokens").gridColumnAlignment(.trailing)
                    ColumnTitle("Cache tokens").gridColumnAlignment(.trailing)
                    ColumnTitle("Sessions").gridColumnAlignment(.trailing)
                    ColumnTitle("At API prices").gridColumnAlignment(.trailing)
                }
                ForEach(lines) { line in
                    GridRow {
                        HStack(spacing: 6) {
                            Circle().fill(model.palette.color(line.bucket)).frame(width: 9, height: 9)
                            Text(app.names.bucket(line.bucket)).lineLimit(1).truncationMode(.middle)
                            if model.isRemoved(line.bucket), !app.names.hidesPrivateData {
                                Text("removed").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .help(line.bucket.explanation ?? "")
                        Meter(fraction: Double(line.tokens.fresh) / largest, color: model.palette.color(line.bucket))
                            .frame(height: 6)
                            .frame(minWidth: 60)
                        Number(TokenFormat.compact(line.tokens.fresh))
                        Number(TokenFormat.compact(line.tokens.cached))
                        Number(line.sessions.formatted())
                        Number(line.cost.map(TokenFormat.cost) ?? "–")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct ModelTable: View {
    let report: StatsReport
    let color: Color

    var body: some View {
        let lines = report.models.sorted { $0.tokens.fresh > $1.tokens.fresh }
        let largest = Double(max(lines.first?.tokens.fresh ?? 0, 1))
        if lines.isEmpty {
            NoUsage()
        } else {
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.l, verticalSpacing: 10) {
                GridRow {
                    ColumnTitle("Model")
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ColumnTitle("Fresh tokens").gridColumnAlignment(.trailing)
                    ColumnTitle("Cache tokens").gridColumnAlignment(.trailing)
                    ColumnTitle("Replies").gridColumnAlignment(.trailing)
                    ColumnTitle("At API prices").gridColumnAlignment(.trailing)
                }
                ForEach(lines) { line in
                    GridRow {
                        Text(line.displayName).lineLimit(1).help(line.model)
                        Meter(fraction: Double(line.tokens.fresh) / largest, color: color)
                            .frame(height: 6)
                            .frame(minWidth: 60)
                        Number(TokenFormat.compact(line.tokens.fresh))
                        Number(TokenFormat.compact(line.tokens.cached))
                        Number(line.messages > 0 ? TokenFormat.compact(line.messages) : "–")
                        Number(line.cost.map(TokenFormat.cost) ?? "No price")
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

struct TokenKinds: View {
    let tokens: TokenCounts
    let color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            group("Fresh", total: tokens.fresh, [
                ("Output", tokens.output, "written by Claude"),
                ("Input", tokens.input, "sent for the first time"),
            ])
            group("Cache", total: tokens.cached, [
                ("Read", tokens.cacheRead, "context used again"),
                ("Write", tokens.cacheWrite, "context stored"),
            ])
        }
    }

    /// Bars compare within their group: next to cache reads, everything else
    /// would be an empty line.
    private func group(_ title: String, total: Int, _ parts: [(title: String, value: Int, detail: String)]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.callout.weight(.medium))
                Spacer()
                Text(TokenFormat.compact(total)).font(.callout.weight(.medium).monospacedDigit())
            }
            ForEach(parts, id: \.title) { part in
                HStack(spacing: Theme.Space.s) {
                    Text(part.title).frame(width: 48, alignment: .leading)
                    Text(part.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Spacer(minLength: 4)
                    Meter(fraction: Double(part.value) / Double(max(total, 1)), color: color)
                        .frame(width: 70, height: 6)
                    Text(TokenFormat.compact(part.value))
                        .monospacedDigit()
                        .frame(minWidth: 54, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct SourceTable: View {
    let sources: [(name: String, tokens: TokenCounts)]
    let color: Color

    var body: some View {
        if sources.isEmpty {
            NoUsage()
        } else {
            let largest = Double(max(sources.first?.tokens.fresh ?? 0, 1))
            Grid(alignment: .leading, horizontalSpacing: Theme.Space.m, verticalSpacing: 10) {
                GridRow {
                    ColumnTitle("App")
                    Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                    ColumnTitle("Fresh tokens").gridColumnAlignment(.trailing)
                }
                ForEach(sources, id: \.name) { source in
                    GridRow {
                        Text(source.name).lineLimit(1)
                        Meter(fraction: Double(source.tokens.fresh) / largest, color: color)
                            .frame(height: 6)
                            .frame(minWidth: 50)
                        Number(TokenFormat.compact(source.tokens.fresh))
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }
}

private struct NoUsage: View {
    var body: some View {
        Text("No usage in this range.").foregroundStyle(.secondary)
    }
}
