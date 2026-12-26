import Foundation

enum PayDraftIssue: Error, Equatable, Sendable {
    case system, combined, currency, rounding, overlap, night, effective, zoneChange
    case label, number, unit, basis, condition, source
    case period, interval, rest, eligibility, count, share
}

enum PayDraftKind: Hashable, Sendable {
    case hourly, fixed, salary, piece, percent, premiumRate, premiumPercent

    static let bases: [Self] = [.hourly, .fixed, .salary, .piece]
    static let additions: [Self] = [.fixed, .percent, .premiumRate, .premiumPercent]
    static let deductions: [Self] = [.fixed, .percent]

    var premium: Bool { self == .premiumRate || self == .premiumPercent }
    var isPercent: Bool { self == .percent || self == .premiumPercent }
}

enum PayDraftBasis: Hashable, Sendable {
    case perUnit, full, plannedTime, actualTime, plannedUnits, actualUnits, custom
    case base, grossSoFar, gross, remaining

    static let period: [Self] = [.full, .plannedTime, .actualTime, .plannedUnits, .actualUnits, .custom]

    init(_ basis: PayPeriodBasis) {
        switch basis {
        case .full: self = .full
        case .proportion(.plannedMilliseconds): self = .plannedTime
        case .proportion(.actualMilliseconds): self = .actualTime
        case .proportion(.plannedUnits): self = .plannedUnits
        case .proportion(.actualUnits): self = .actualUnits
        case .proportion(.custom): self = .custom
        }
    }

    func asPeriod(_ unit: String) throws -> PayPeriodBasis {
        switch self {
        case .full: .full
        case .plannedTime: .proportion(.plannedMilliseconds)
        case .actualTime: .proportion(.actualMilliseconds)
        case .plannedUnits: .proportion(.plannedUnits)
        case .actualUnits: .proportion(.actualUnits)
        case .custom: .proportion(.custom(unit))
        default: throw PayDraftIssue.basis
        }
    }
}

struct PayDraftCode: Identifiable, Equatable, Sendable {
    let id = UUID()
    var text = ""
}

struct PayComponentDraft: Identifiable, Equatable, Sendable {
    let id: UUID
    let kind: PayDraftKind
    var enabled = true
    var name = ""
    var amount = ""
    var basis: PayDraftBasis?
    var unit = ""
    var source: UUID?
    var everySegment = false
    var night = false
    var overtime = false
    var special = false
    var codes: [PayDraftCode] = []

    init(_ kind: PayDraftKind, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
    }

    var needsUnit: Bool { kind == .piece || basis == .perUnit || basis == .custom }

    static func validCode(_ value: String) -> Bool {
        value.hasPayLabel && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func number(_ text: String) throws -> PayNumber {
        guard let result = try? PayNumber(text.replacingOccurrences(of: ",", with: ".")),
              result.decimal >= 0 else { throw PayDraftIssue.number }
        return result
    }

    var marks: Set<PayMark> {
        if everySegment { return [] }
        var result = Set(codes.map { PayMark.custom($0.text) })
        if night { result.insert(.night) }
        if overtime { result.insert(.overtime) }
        if special { result.insert(.specialDay) }
        return result
    }

    func validate(hourly: Set<UUID>) throws {
        guard name.hasPayLabel else { throw PayDraftIssue.label }
        _ = try Self.number(amount)
        if needsUnit && !Self.validCode(unit) { throw PayDraftIssue.unit }
        if kind == .salary || kind == .fixed || kind == .percent {
            guard basis != nil else { throw PayDraftIssue.basis }
        }
        if kind.premium && !everySegment {
            guard !marks.isEmpty, codes.allSatisfy({ Self.validCode($0.text) }),
                  codes.count == Set(codes.map(\.text)).count else { throw PayDraftIssue.condition }
        }
        if kind == .premiumPercent {
            guard let source, hourly.contains(source) else { throw PayDraftIssue.source }
        }
    }

    private func money(_ currency: PayCurrency) throws -> PayMoney {
        try PayMoney(amount: Self.number(amount), currency: currency)
    }

    private func fixed() throws -> PayFixedBasis {
        guard let basis else { throw PayDraftIssue.basis }
        return try basis == .perUnit ? .perUnit(unit) : .period(basis.asPeriod(unit))
    }

    func base(_ currency: PayCurrency) throws -> PayBase {
        let value = try money(currency)
        switch kind {
        case .hourly: return .hourly(value)
        case .fixed: return try .fixed(value, basis: fixed())
        case .salary:
            guard let basis else { throw PayDraftIssue.basis }
            return try .salary(value, basis: basis.asPeriod(unit))
        case .piece: return .piece(value, unit: unit)
        default: throw PayDraftIssue.system
        }
    }

    func addition(_ currency: PayCurrency) throws -> PayAddition {
        switch kind {
        case .fixed: return try .fixed(money(currency), basis: fixed())
        case .percent:
            guard basis == .base || basis == .grossSoFar else { throw PayDraftIssue.basis }
            return try .percent(Self.number(amount), of: basis == .base ? .base : .grossSoFar)
        case .premiumRate: return try .premium(requiring: marks, rate: .hourly(money(currency)))
        case .premiumPercent:
            guard let source else { throw PayDraftIssue.source }
            return try .premium(requiring: marks, rate: .percent(Self.number(amount), hourlyBase: source))
        default: throw PayDraftIssue.system
        }
    }

    func deduction(_ currency: PayCurrency) throws -> PayDeduction {
        if kind == .fixed { return try .fixed(money(currency), basis: fixed()) }
        guard kind == .percent else { throw PayDraftIssue.system }
        let number = try Self.number(amount)
        switch basis {
        case .base: return .percent(number, of: .base)
        case .gross: return .percent(number, of: .gross)
        case .remaining: return .percent(number, of: .remaining)
        default: throw PayDraftIssue.basis
        }
    }
}

extension PayComponentDraft {
    private mutating func load(_ value: PayMoney, _ fixed: PayFixedBasis? = nil) {
        amount = value.amount.decimal.description
        switch fixed {
        case nil: break
        case .perUnit(let code): basis = .perUnit; unit = code
        case .period(let period):
            basis = PayDraftBasis(period)
            if case .proportion(.custom(let code)) = period { unit = code }
        }
    }

    init(_ row: PayComponent<PayBase>) {
        switch row.formula {
        case .hourly(let value):
            self.init(.hourly, id: row.id)
            load(value)
        case .fixed(let value, let basis):
            self.init(.fixed, id: row.id)
            load(value, basis)
        case .salary(let value, let basis):
            self.init(.salary, id: row.id)
            load(value, .period(basis))
        case .piece(let value, let code):
            self.init(.piece, id: row.id)
            load(value)
            unit = code
        }
    }

    init(_ row: PayComponent<PayAddition>) {
        switch row.formula {
        case .fixed(let value, let basis):
            self.init(.fixed, id: row.id)
            load(value, basis)
        case .percent(let value, let target):
            self.init(.percent, id: row.id)
            amount = value.decimal.description
            basis = target == .base ? .base : .grossSoFar
        case .premium(let required, let rate):
            switch rate {
            case .hourly(let value):
                self.init(.premiumRate, id: row.id)
                load(value)
            case .percent(let value, let id):
                self.init(.premiumPercent, id: row.id)
                amount = value.decimal.description
                source = id
            }
            everySegment = required.isEmpty
            night = required.contains(.night)
            special = required.contains(.specialDay)
            overtime = required.contains(.overtime)
            let names: [String] = required.compactMap { mark in
                if case let .custom(name) = mark { return name }
                return nil
            }
            codes = names.sorted().map { PayDraftCode(text: $0) }
        }
    }

    init(_ row: PayComponent<PayDeduction>) {
        switch row.formula {
        case .fixed(let value, let basis):
            self.init(.fixed, id: row.id)
            load(value, basis)
        case .percent(let value, let target):
            self.init(.percent, id: row.id)
            amount = value.decimal.description
            switch target {
            case .gross: basis = .gross
            case .remaining: basis = .remaining
            case .base: basis = .base
            }
        }
    }
}
