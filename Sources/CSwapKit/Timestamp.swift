import Foundation

enum Timestamp {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let plain = Date.ISO8601FormatStyle()

    static func parse(_ text: String) -> Date? {
        (try? fractional.parse(text)) ?? (try? plain.parse(text))
    }
}
