import CSwapKit
import SwiftUI

/// Spacing, radii, colors and motion of every surface. The steps follow the
/// sibling menu bar apps so they feel like one family.
enum Theme {
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 20
        static let xxl: CGFloat = 28
    }

    static let menuWidth: CGFloat = 420
    /// Content between header and footer; more than this scrolls.
    static let menuListHeight: CGFloat = 620
    /// From this many accounts the menu offers a search field.
    static let searchThreshold = 8

    static let cardRadius: CGFloat = 14
    /// Rows sit inside a card with 4 pt less padding than the card's radius.
    static let rowRadius: CGFloat = 10

    static let cardFill = Color.primary.opacity(0.045)
    static let rowFill = Color.primary.opacity(0.04)
    static let hoverFill = Color.primary.opacity(0.06)
    static let trackFill = Color.primary.opacity(0.10)
    static let hairline = Color.primary.opacity(0.08)

    static let hover = Animation.snappy(duration: 0.16)
    static let expand = Animation.snappy(duration: 0.22)
    static let value = Animation.smooth(duration: 0.35)
}

/// State colors, always next to a symbol, a number or a word.
enum Tone {
    case neutral, good, warning, critical

    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .good: return .green
        case .warning: return .orange
        case .critical: return .red
        }
    }

    /// Fill of a limit meter. Weekly limits sit around 60 % for days, so the
    /// warning starts later than half.
    static func usage(_ utilization: Double) -> Tone {
        switch utilization {
        case ..<75: return .good
        case ..<90: return .warning
        default: return .critical
        }
    }
}

/// Colors of the statistics. Accounts are categories: hues in a fixed order
/// whose neighbours stay apart with color vision deficiencies, stepped
/// separately for light and dark surfaces. All accounts together have a hue
/// of their own, so their total never looks like one account.
enum StatsTint {
    static let total = adaptive(light: 0x6A4CE2, dark: 0x9887EF)
    static let otherAccounts = adaptive(light: 0xA8A8A8, dark: 0x8A8A8A)
    static let noAccount = adaptive(light: 0xCFCFCF, dark: 0x5E5E5E)

    static let accounts: [Color] = [
        adaptive(light: 0x257DE0, dark: 0x338CED),
        adaptive(light: 0xF47230, dark: 0xE76624),
        adaptive(light: 0x00B894, dark: 0x00A888),
        adaptive(light: 0xF2A600, dark: 0xD28E05),
        adaptive(light: 0xEE7FAC, dark: 0xE24D8B),
        adaptive(light: 0x008A17, dark: 0x0AAC23),
    ]

    private static func adaptive(light: Int, dark: Int) -> Color {
        func color(_ hex: Int) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }
}
