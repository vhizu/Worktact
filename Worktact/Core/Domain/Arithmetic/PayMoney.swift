import Foundation

enum PayError: Error, Equatable, Sendable {
    case invalidNumber, invalidCurrency, invalidScale, precisionLimit
    case missingBase, duplicateComponent(UUID), currencyMismatch(UUID), negativeRate(UUID)
    case invalidCode, invalidDuration, negativeQuantity(String), invalidShare(PayMeasure)
    case invalidHourlySource(UUID), invalidPriority, overlappingPremiums([UUID]), negativeBasis(UUID)
}

/// Decimal text only. The storage boundary accepts up to 18 whole and 8 fractional digits.
struct PayNumber: Sendable, Equatable, Codable {
    let decimal: Decimal

    private static let locale = Locale(identifier: "en_US_POSIX")
    private static let limit = Decimal(Int64(1_000_000_000_000_000_000))
    static let zero = PayNumber(exact: 0)

    private init(exact: Decimal) { decimal = exact }

    init(_ text: String) throws {
        guard text.utf8.count <= 28 else { throw PayError.invalidNumber }
        let unsigned = text.hasPrefix("-") ? text.dropFirst() : text[...]
        let fields = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(fields.count),
              (1...18).contains(fields[0].utf8.count),
              fields[0].count == 1 || fields[0].first != "0",
              fields.count == 1 || (1...8).contains(fields[1].utf8.count),
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Decimal(string: text, locale: Self.locale), !value.isNaN else {
            throw PayError.invalidNumber
        }
        // Foundation can preserve the exponent of a textual zero such as "0.0".
        decimal = value == 0 ? 0 : value
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        // A derived receipt total may be wider than a stored entry.
        _ = try Self.checked(decimal)
        var value = decimal
        var container = encoder.singleValueContainer()
        try container.encode(NSDecimalString(&value, Self.locale))
    }

    /// Historical postings remain individually encodable even when their
    /// derived totals exceed 18 whole digits. Never widen the storage type.
    init(reporting total: PayReceiptTotal, deductedFrom net: PayNumber? = nil) throws {
        let value = net.map { $0.decimal - total.decimal } ?? total.decimal
        self = try Self.report(value)
    }

    // Up to 29 whole and 8 fractional digits. Adding or subtracting two
    // such values needs at most 38 aligned digits, including a carry.
    private static func report(_ value: Decimal) throws -> Self {
        let bound = limit * Decimal(Int64(100_000_000_000))
        guard !value.isNaN, value.exponent >= -8, value > -bound, value < bound
        else { throw PayError.precisionLimit }
        return Self(exact: value == 0 ? 0 : value)
    }

    func reportingSum(_ value: Self) throws -> Self { try Self.report(decimal + value.decimal) }
    func reportingDifference(_ value: Self) throws -> Self { try Self.report(decimal - value.decimal) }

    /// A repair may reduce a historical excess in several entries. New
    /// postings must not cross the entry bound or increase that excess.
    func checkPostingChange(_ delta: Decimal) throws {
        guard delta == 0 || abs(decimal) < Self.limit || abs(decimal) < abs(decimal - delta)
        else { throw PayError.precisionLimit }
    }

    // Two bounded values need at most 27 aligned digits, including carry.
    func adding(_ other: Self) throws -> Self { try Self.checked(decimal + other.decimal) }
    func subtracting(_ other: Self) throws -> Self { try Self.checked(decimal - other.decimal) }

    fileprivate static func checked(_ value: Decimal) throws -> Self {
        guard !value.isNaN, value > -limit, value < limit, value.exponent >= -8 else {
            throw PayError.precisionLimit
        }
        return Self(exact: value)
    }
}

struct PayCurrency: Sendable, Equatable, Codable {
    let code: String

    init(_ code: String) throws {
        guard code.utf8.count == 3, code.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw PayError.invalidCurrency
        }
        self.code = code
    }

    init(from decoder: Decoder) throws {
        try self.init(decoder.singleValueContainer().decode(String.self))
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(code)
    }
}

struct PayMoney: Sendable, Equatable, Codable {
    let amount: PayNumber
    let currency: PayCurrency
}

struct PayRounding: Sendable, Equatable, Codable {
    enum Mode: String, Sendable, Codable {
        case nearestAway, nearestEven, down, up
    }

    let scale: Int
    let mode: Mode

    init(scale: Int, mode: Mode) throws {
        guard (0...8).contains(scale) else { throw PayError.invalidScale }
        self.scale = scale
        self.mode = mode
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(scale: container.decode(Int.self, forKey: .scale),
                      mode: container.decode(Mode.self, forKey: .mode))
    }

    /// One rounding boundary per nonnegative line, after all factors have been applied.
    func line(_ amount: PayNumber, times factors: Decimal..., over divisor: Decimal = 1) throws -> PayNumber {
        var product = amount.decimal
        guard product >= 0, !divisor.isNaN, divisor > 0,
              factors.allSatisfy({ !$0.isNaN && $0 >= 0 }) else {
            throw PayError.invalidNumber
        }
        if product == 0 || factors.contains(0) { return .zero }
        for var factor in factors where factor != 1 {
            var previous = product
            // Some Foundation implementations silently truncate overlong products.
            guard previous.significand.description.count + factor.significand.description.count <= 38,
                  NSDecimalMultiply(&product, &previous, &factor, .plain) == .noError else {
                throw PayError.precisionLimit
            }
        }

        // An exact remainder distinguishes a true tie from a repeating decimal near a tie.
        let shift = product.exponent - divisor.exponent + scale
        let numerator = try Self.coefficient(product, shift: max(0, shift))
        let denominator = try Self.coefficient(divisor, shift: max(0, -shift))
        let (whole, remainder) = numerator.quotientAndRemainder(dividingBy: denominator)
        let increment: Bool
        switch mode {
        case .nearestAway: increment = remainder >= denominator - remainder
        case .nearestEven:
            increment = remainder > denominator - remainder
                || (remainder == denominator - remainder && whole % 2 == 1)
        case .down: increment = false
        case .up: increment = remainder != 0
        }
        let units = increment ? whole + 1 : whole
        guard String(units).count <= 18 + scale,
              let integer = Decimal(string: String(units), locale: Locale(identifier: "en_US_POSIX")) else {
            throw PayError.precisionLimit
        }
        return try PayNumber.checked(Decimal(sign: .plus, exponent: -scale, significand: integer))
    }

    private static func coefficient(_ value: Decimal, shift: Int) throws -> UInt128 {
        guard let integer = UInt128(value.significand.description) else { throw PayError.precisionLimit }
        var result = integer
        for _ in 0..<shift {
            let next = result.multipliedReportingOverflow(by: 10)
            guard !next.overflow else { throw PayError.precisionLimit }
            result = next.partialValue
        }
        return result
    }
}
