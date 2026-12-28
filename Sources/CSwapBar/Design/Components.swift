import CSwapKit
import SwiftUI

/// Dial for the account in use: the ring from the app icon, filled as far as
/// the limit is used.
struct LimitDial: View {
    let title: String
    let window: UsageWindow
    /// Where new sessions leave the account, when that is before the end.
    var threshold: Double?

    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 78

    private static let sweep = 0.72
    private static let lineWidth: CGFloat = 8

    var body: some View {
        _ = app.clock.now
        let percent = Int(window.currentUtilization.rounded())
        let remaining = Remaining.text(until: window.resetsAt)
        return HStack(spacing: Theme.Space.m) {
            ZStack {
                ring(to: 1, color: Theme.trackFill)
                ring(to: max(window.fraction, 0.004), color: Tone.usage(window.currentUtilization).color)
                    .animation(reduceMotion ? nil : Theme.value, value: window.fraction)
                if let threshold {
                    Capsule()
                        .fill(.primary)
                        .frame(width: 2, height: Self.lineWidth + 4)
                        .offset(y: -size / 2)
                        .rotationEffect(.degrees(360 * Self.sweep * (threshold / 100 - 0.5)))
                        .help("New sessions switch at \(Int(threshold))%")
                }
                HStack(alignment: .firstTextBaseline, spacing: 1) {
                    Text("\(percent)")
                        .font(.system(size: size * 0.29, weight: .semibold, design: .rounded).monospacedDigit())
                        .contentTransition(.numericText(value: Double(percent)))
                    Text("%")
                        .font(.system(size: size * 0.15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: size, height: size)
            // The ring is open at the bottom; without this the card shows a gap.
            .padding(.bottom, -size * 0.14)
            .padding(Self.lineWidth / 2)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.semibold))
                if let remaining {
                    Text("resets in")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(remaining)
                        .font(.callout.monospacedDigit())
                } else {
                    Text(window.resetsAt == nil ? "Not in use" : "Just reset")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) limit")
        .accessibilityValue("\(percent) percent used" + (remaining.map { ", resets in \($0)" } ?? ""))
    }

    private func ring(to fraction: Double, color: Color) -> some View {
        Circle()
            .trim(from: 0, to: Self.sweep * fraction)
            .stroke(color, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
            .rotationEffect(.degrees(90 + 360 * (1 - Self.sweep) / 2))
    }
}

/// One limit on one line: name, bar, percent, time until the reset.
struct LimitBar: View {
    let title: String
    let window: UsageWindow
    var font = Font.caption
    @Environment(AppModel.self) private var app

    var body: some View {
        _ = app.clock.now
        let percent = Int(window.currentUtilization.rounded())
        let remaining = Remaining.text(until: window.resetsAt)
        return HStack(spacing: Theme.Space.s) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(minWidth: 52, alignment: .leading)
            Meter(fraction: window.fraction, color: Tone.usage(window.currentUtilization).color)
                .frame(height: 5)
            Text("\(percent)%")
                .monospacedDigit()
                .frame(minWidth: 36, alignment: .trailing)
            // Reserved without a reset too, so the bars of a list line up.
            Text(remaining.map { "resets in \($0)" } ?? "")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(minWidth: 106, alignment: .trailing)
        }
        .font(font)
        .lineLimit(1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title) limit")
        .accessibilityValue("\(percent) percent used" + (remaining.map { ", resets in \($0)" } ?? ""))
    }
}

/// The two numbers of a one-line row.
struct CompactLimit: View {
    let title: String
    let window: UsageWindow
    @Environment(AppModel.self) private var app

    var body: some View {
        _ = app.clock.now
        let percent = Int(window.currentUtilization.rounded())
        return VStack(spacing: 3) {
            HStack(spacing: 2) {
                Text(title).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("\(percent)%").monospacedDigit()
            }
            .font(.caption)
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            Meter(fraction: window.fraction, color: Tone.usage(window.currentUtilization).color)
                .frame(height: 3)
        }
        .frame(minWidth: 52)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title == "5h" ? "5-hour limit" : "Weekly limit")
        .accessibilityValue("\(percent) percent used")
    }
}

struct Meter: View {
    let fraction: Double
    let color: Color

    var body: some View {
        Capsule()
            .fill(Theme.trackFill)
            .overlay {
                GeometryReader { proxy in
                    Capsule()
                        .fill(color)
                        .frame(width: fraction > 0 ? max(proxy.size.height, proxy.size.width * min(fraction, 1)) : 0)
                }
            }
            .accessibilityHidden(true)
    }
}

/// Symbol and words in one tone.
struct StatusLabel: View {
    let text: String
    let symbol: String
    var tone = Tone.neutral

    var body: some View {
        Label {
            Text(text).foregroundStyle(tone == .neutral ? .secondary : .primary)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tone == .neutral ? AnyShapeStyle(.secondary) : AnyShapeStyle(tone.color))
        }
        .labelStyle(TightLabelStyle())
    }
}

struct TightLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

/// A name and a detail behind it. The name goes first; a detail that would
/// shrink to a letter or two is left out.
struct NameWithDetail<Name: View, Detail: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let detail: Detail

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                name.layoutPriority(1)
                detail.frame(minWidth: 64, idealWidth: 64, maxWidth: .infinity, alignment: .leading)
            }
            name
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct AccountAvatar: View {
    let name: String
    var isActive = false
    var size: CGFloat = 26

    /// "Account 12" tells nothing by its first letter.
    private var initial: String {
        name.hasPrefix("Account ") ? String(name.dropFirst(8)) : String(name.prefix(1)).uppercased()
    }

    var body: some View {
        Circle()
            .fill(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary.opacity(0.12)))
            .frame(width: size, height: size)
            .overlay {
                Text(initial)
                    .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                    .foregroundStyle(isActive ? Color.white : .primary)
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
            }
            .accessibilityHidden(true)
    }
}

struct PlanBadge: View {
    let plan: String

    var body: some View {
        Text(plan)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Theme.trackFill, in: .capsule)
            .accessibilityLabel("\(plan) plan")
    }
}

struct AppIcon: View {
    let size: CGFloat

    var body: some View {
        Image(nsImage: MenuBarIcon.appLogo)
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// A symbol button of the menu, big enough to hit.
struct SymbolButton: View {
    let title: String
    let symbol: String
    var isOn = false
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: 28, height: 26)
                .background(isHovering ? Theme.hoverFill : .clear, in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
