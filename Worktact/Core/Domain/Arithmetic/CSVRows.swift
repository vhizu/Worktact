import Foundation

/// An encoder writes one record at a time. Only typed numeric input can bypass
/// the formula guard. Arbitrary labels remain in one quoted UTF-8 field.
struct CSVRows {
    static func timestamp(_ instant: Date) throws -> String {
        let ticks = try PayClock.instant(instant)
        let remainder = (ticks % 1000 + 1000) % 1000
        let seconds = ticks / 1000 - (ticks % 1000 < 0 ? 1 : 0)
        let whole = Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
        guard WorkCalendar(timeZone: .gmt).localDay(containing: whole) != nil else { throw PayClock.Issue.unstableTime }
        let stamp = whole.formatted(Date.ISO8601FormatStyle())
        guard stamp.hasSuffix("Z") else { throw PayClock.Issue.unstableTime }
        return String(stamp.dropLast()) + String(format: ".%03lldZ", remainder)
    }

    enum Field {
        case text(String)
        case number(PayNumber)
        case integer(Int64)
        case empty

        fileprivate var escaped: String {
            switch self {
            case .number(let n):
                var amount = n.decimal
                return NSDecimalString(&amount, Locale(identifier: "en_US_POSIX"))
            case .integer(let number): return String(number)
            case .empty: return ""
            case .text(let string):
                func unsafe(_ text: String) -> Bool {
                    for scalar in text.unicodeScalars {
                        switch scalar.value {
                        case 9, 10, 13, 43, 45, 61, 64, 0xff0b, 0xff0d, 0xff1d, 0xff20: return true
                        default:
                            if scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint
                                || scalar.properties.generalCategory == .control { continue }
                            return false
                        }
                    }
                    return false
                }
                var label = "\""
                if unsafe(string) || unsafe(string.precomposedStringWithCompatibilityMapping) { label += "'" }
                for scalar in string.unicodeScalars {
                    if scalar.value == 34 { label += "\"" }
                    label.unicodeScalars.append(scalar.value == 0 ? "\u{fffd}" : scalar)
                }
                return label + "\""
            }
        }
    }

    enum Problem: Error { case missingColumns, wrongWidth }

    private let width: Int
    let header: Data

    init(columns: [String]) throws {
        guard !columns.isEmpty else { throw Problem.missingColumns }
        width = columns.count
        header = Self.encode(columns.map(Field.text))
    }

    func record(_ fields: [Field]) throws -> Data {
        guard fields.count == width else { throw Problem.wrongWidth }
        return Self.encode(fields)
    }

    private static func encode(_ fields: [Field]) -> Data {
        Data((fields.map(\.escaped).joined(separator: ",") + "\r\n").utf8)
    }
}
