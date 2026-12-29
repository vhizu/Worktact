import Foundation

enum PayMark: Hashable, Sendable, Codable {
    case night, overtime, specialDay, custom(String)
}

/// Non-overlapping paid time. A zero total is represented by an empty segment list.
struct PaySegment: Equatable, Sendable {
    let milliseconds: Int64
    let marks: Set<PayMark>
}

enum PayMeasure: Hashable, Sendable, Codable {
    case plannedMilliseconds, actualMilliseconds, plannedUnits, actualUnits, custom(String)
}

struct PayShare: Equatable, Sendable {
    let earned: PayNumber
    let target: PayNumber
}

/// Missing keys and nil mean unavailable. Empty collections and explicit zero are known values.
struct PayFacts: Sendable {
    var segments: [PaySegment]?
    var units: [String: [UUID]] = [:]
    var shares: [PayMeasure: PayShare] = [:]
    var quantities: [String: PayNumber] = [:]
    /// The individual calculator normally receives a whole period. A sliced
    /// calculation designates exactly one version and one instant of credit.
    /// Nil means an older archive did not record whether the profile was active.
    var creditFullPeriod: Bool? = true
    /// Paid time may already be known while the eligibility of a premium
    /// is still pending. Preserve the known base and other independent lines.
    var unknownMarks = Set<PayMark>()
}

enum PayPeriodBasis: Sendable, Codable, Equatable {
    case full
    case proportion(PayMeasure)
}

enum PayFixedBasis: Sendable, Codable, Equatable {
    case perUnit(String)
    case period(PayPeriodBasis)
}

enum PayBase: Sendable, Codable, Equatable {
    case hourly(PayMoney)
    case fixed(PayMoney, basis: PayFixedBasis)
    case salary(PayMoney, basis: PayPeriodBasis)
    case piece(PayMoney, unit: String)
}

enum PayPremium: Sendable, Codable, Equatable {
    case hourly(PayMoney)
    case percent(PayNumber, hourlyBase: UUID)
}

enum PayAddition: Sendable, Codable, Equatable {
    enum Basis: Sendable, Codable, Equatable { case base, grossSoFar }

    case premium(requiring: Set<PayMark>, rate: PayPremium)
    case fixed(PayMoney, basis: PayFixedBasis)
    case percent(PayNumber, of: Basis)
}

enum PayDeduction: Sendable, Codable, Equatable {
    enum Basis: Sendable, Codable, Equatable { case base, gross, remaining }

    case fixed(PayMoney, basis: PayFixedBasis)
    case percent(PayNumber, of: Basis)
}

enum PayOverlap: Sendable, Codable, Equatable {
    case stack
    case reject
    /// The first matching premium replaces all lower ones on that segment only.
    case highestFirst([UUID])
}

struct PayComponent<Formula: Sendable & Codable & Equatable>: Sendable, Codable, Equatable {
    let id: UUID
    let formula: Formula
}

struct PayRules: Sendable, Codable, Equatable {
    let currency: PayCurrency
    let rounding: PayRounding
    let overlap: PayOverlap
    let bases: [PayComponent<PayBase>]
    let additions: [PayComponent<PayAddition>]
    let deductions: [PayComponent<PayDeduction>]
}

enum PayMissing: Equatable, Sendable {
    case archiveHistory
    case segments, units(String), share(PayMeasure), quantity(String)
    case base, gross, remaining, negativeBasis
}

enum PayFactor: Equatable, Sendable {
    case milliseconds(Int64), units(Int), fullPeriod, outsideCredit, proportion(PayShare)
    case quantity(PayNumber), subtotal(PayMoney)
}

struct PayLine: Equatable, Sendable {
    enum Group: Sendable { case base, addition, deduction }
    enum Result: Equatable, Sendable {
        case calculated(PayMoney, using: PayFactor)
        case incomplete(PayMissing)
    }

    let id: UUID
    let group: Group
    let result: Result
}

struct PayEstimate: Equatable, Sendable {
    let appliedVersion: PayTimeline.Version?
    let lines: [PayLine]
    let base: PayMoney?
    let gross: PayMoney?
    let deducted: PayMoney?
    let net: PayMoney?
}
