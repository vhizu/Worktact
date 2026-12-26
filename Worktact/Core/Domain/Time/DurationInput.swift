import Foundation

/// Bare numbers denote minutes. An explicit clock spelling allows seconds
/// and any representable count of hours, independently of wall-clock dates.
enum DurationInput {
    static func parse(_ raw: String) throws -> Int? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { throw RestError.invalidRule }
        var value = 0
        for (index, part) in parts.enumerated() {
            guard part.utf8.allSatisfy({ (48...57).contains($0) }), let component = Int(part),
                  index == 0 || (part.count == 2 && component < 60),
                  value <= (Int.max - component) / 60 else { throw RestError.invalidRule }
            value = value * 60 + component
        }
        if parts.count == 3 { return value }
        guard value <= Int.max / 60 else { throw RestError.invalidRule }
        return value * 60
    }

    static func render(_ seconds: Int?) -> String {
        guard let seconds, seconds >= 0 else { return "" }
        if seconds % 60 == 0 { return String(seconds / 60) }
        func pair(_ number: Int) -> String { (number < 10 ? "0" : "") + String(number) }
        return "\(seconds / 3600):\(pair(seconds / 60 % 60)):\(pair(seconds % 60))"
    }
}
