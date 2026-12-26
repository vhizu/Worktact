import Foundation

/// Exact entry spelling, including a leading plus and fractional trailing zeros.
/// Equality preserves spelling. Order for range checks compares numeric values.
struct FormNumber: Codable, Equatable, Sendable {
    enum Problem: Error, Equatable { case syntax, invalidRule, sign, precision, range }

    let spelling: String
    fileprivate static let padding = CharacterSet(charactersIn: " \t\r\n\u{a0}\u{202f}")

    init(_ input: String) throws {
        var raw = input.trimmingCharacters(in: Self.padding)
            .replacingOccurrences(of: ",", with: ".")
            .replacingOccurrences(of: "−", with: "-")
        let sign = raw.first == "+" || raw.first == "-" ? String(raw.removeFirst()) : ""
        let parts = raw.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2, parts.last?.isEmpty == false,
              parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } })
        else { throw Problem.syntax }
        spelling = sign + (parts[0].isEmpty ? "0" : "") + raw
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        try self.init(raw)
        guard raw == spelling else { throw Problem.syntax }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(spelling)
    }

    func display(in locale: Locale) -> String {
        locale.decimalSeparator == "," ? spelling.replacingOccurrences(of: ".", with: ",") : spelling
    }

    fileprivate var hasSign: Bool { spelling.first == "+" || spelling.first == "-" }

    fileprivate var scale: Int {
        guard let dot = spelling.firstIndex(of: ".") else { return 0 }
        return spelling[dot...].utf8.count - 1
    }

    private var magnitude: (negative: Bool, whole: Substring, fraction: Substring) {
        let parts = spelling.dropFirst(hasSign ? 1 : 0).split(separator: ".")
        let whole = parts[0].drop(while: { $0 == "0" })
        let fraction: Substring = parts.count == 2 ? parts[1] : ""
        let nonzero = !whole.isEmpty || fraction.contains(where: { $0 != "0" })
        return (spelling.first == "-" && nonzero, whole, fraction)
    }

    fileprivate func precedes(_ other: Self) -> Bool {
        let lhs = magnitude
        let rhs = other.magnitude
        if lhs.negative != rhs.negative { return lhs.negative }
        let a = lhs.negative ? rhs : lhs
        let b = lhs.negative ? lhs : rhs
        if a.whole.utf8.count != b.whole.utf8.count { return a.whole.utf8.count < b.whole.utf8.count }
        if a.whole != b.whole { return a.whole < b.whole }
        var left = a.fraction.utf8.makeIterator()
        var right = b.fraction.utf8.makeIterator()
        while true {
            let x = left.next()
            let y = right.next()
            if x == nil && y == nil { return false }
            if (x ?? 48) != (y ?? 48) { return (x ?? 48) < (y ?? 48) }
        }
    }
}

struct FormNumberRule: Codable, Equatable, Sendable {
    /// Zero is an integer field. Excess precision is an error, including trailing zeros.
    var precision: Int
    var signed = false
    var unit = ""
    var minimum: FormNumber?
    var maximum: FormNumber?

    func validate() throws {
        guard precision >= 0, unit.isEmpty || unit.isFormLabel
        else { throw FormNumber.Problem.invalidRule }
        if let minimum { try checkFormat(minimum) }
        if let maximum { try checkFormat(maximum) }
        if let minimum, let maximum, maximum.precedes(minimum) { throw FormNumber.Problem.invalidRule }
    }

    private func checkFormat(_ value: FormNumber) throws {
        if value.hasSign && !signed { throw FormNumber.Problem.sign }
        if value.scale > precision { throw FormNumber.Problem.precision }
    }

    func check(_ value: FormNumber) throws {
        try validate()
        try checkFormat(value)
        if let minimum, value.precedes(minimum) { throw FormNumber.Problem.range }
        if let maximum, maximum.precedes(value) { throw FormNumber.Problem.range }
    }

    /// An empty control has no value. A zero is a real value.
    func parse(_ text: String) throws -> FormNumber? {
        if text.trimmingCharacters(in: FormNumber.padding).isEmpty {
            try validate()
            return nil
        }
        let number = try FormNumber(text)
        try check(number)
        return number
    }
}
