import Foundation

/// Older databases allowed several individually valid payments whose
/// positive sum exceeds the single-entry limit. Keep their exact total
/// separate from user-entered money. 28 whole plus 8 fractional digits
/// fit Decimal exactly, even at the maximum number of archive events.
struct PayReceiptTotal: Sendable, Equatable {
    let decimal: Decimal
    static let zero = Self(exact: 0)
    private static let entryLimit = Decimal(Int64(1_000_000_000_000_000_000))
    private static let upperBound = entryLimit * Decimal(Int64(10_000_000_000))
    var exceedsEntryLimit: Bool { decimal >= Self.entryLimit }

    private init(exact: Decimal) { decimal = exact }

    init(stored text: String) throws {
        let fields = text.split(separator: ".", omittingEmptySubsequences: false)
        guard text.utf8.count <= 37, (1...2).contains(fields.count),
              (1...28).contains(fields[0].utf8.count), fields[0].count == 1 || fields[0].first != "0",
              fields.count == 1 || (1...8).contains(fields[1].utf8.count),
              fields.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN,
              value >= 0, value < Self.upperBound else { throw PayError.invalidNumber }
        decimal = value == 0 ? 0 : value
    }

    func adding(_ amount: PayNumber, historical: Bool) throws -> Self {
        guard amount.decimal >= 0 else { throw PayError.invalidNumber }
        let value = decimal + amount.decimal
        guard !value.isNaN, value < Self.upperBound,
              historical || amount == .zero || value < Self.entryLimit else { throw PayError.precisionLimit }
        return Self(exact: value)
    }

    func subtracting(_ amount: Self) throws -> Self {
        guard amount.decimal <= decimal else { throw PayError.invalidNumber }
        return Self(exact: decimal - amount.decimal)
    }
}

/// The ledger receives an already reconciled actual calculation. The caller
/// resolves versions, profile ownership and the requested reporting period.
struct PaySettlement: Equatable, Sendable {
    enum Failure: Error, Equatable {
        case duplicate, nonPositivePayment, allocationExceeded, invalidAdjustment
    }

    struct Payment: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let amount: PayMoney
        let allocations: [UUID: PayNumber]

        init(id: UUID, amount: PayMoney, allocations: [UUID: PayNumber]) {
            self.id = id
            self.amount = amount
            self.allocations = allocations
        }

        private enum CodingKeys: String, CodingKey { case id, amount, allocations }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(UUID.self, forKey: .id)
            amount = try values.decode(PayMoney.self, forKey: .amount)
            var pairs = try values.nestedUnkeyedContainer(forKey: .allocations)
            var map: [UUID: PayNumber] = [:]
            while !pairs.isAtEnd {
                let key = try pairs.decode(UUID.self)
                guard map[key] == nil else { throw Failure.duplicate }
                map[key] = try pairs.decode(PayNumber.self)
            }
            allocations = map
            _ = try unallocated()
        }

        func encode(to encoder: Encoder) throws {
            _ = try unallocated()
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encode(amount, forKey: .amount)
            var pairs = values.nestedUnkeyedContainer(forKey: .allocations)
            for key in allocations.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                try pairs.encode(key)
                try pairs.encode(allocations[key])
            }
        }

        func unallocated() throws -> PayNumber {
            guard amount.amount.decimal > 0 else { throw Failure.nonPositivePayment }
            var rest = amount.amount
            for allocation in allocations.values {
                guard allocation.decimal > 0 else { throw Failure.nonPositivePayment }
                guard allocation.decimal <= rest.decimal else { throw Failure.allocationExceeded }
                rest = try rest.subtracting(allocation)
            }
            return rest
        }
    }

    struct Adjustment: Identifiable, Codable, Equatable, Sendable {
        enum Direction: String, Codable, Sendable { case increaseGross, increaseDeduction, refundDeduction, reduceGross }
        let id: UUID
        let period: UUID
        let amount: PayMoney
        let direction: Direction
        let reason: String
    }

    let gross: PayMoney?
    let deductions: PayMoney?
    let net: PayMoney?
    let paid: PayMoney
    let balance: PayMoney?
    struct Remainder: Equatable, Sendable {
        let amount: PayReceiptTotal
        let currency: PayCurrency
    }
    let unallocated: Remainder
    // Validate the known subtotal even if missing work inputs prevent a
    // final estimate. The public figures below still remain unknown.
    private let postedGross: PayNumber
    private let postedDeductions: PayNumber

    func checkNewAdjustment(_ item: Adjustment) throws {
        let value = item.amount.amount.decimal
        let changes: (gross: Decimal, deductions: Decimal)
        switch item.direction {
        case .increaseGross: changes = (value, 0)
        case .reduceGross: changes = (-value, 0)
        case .increaseDeduction: changes = (0, value)
        case .refundDeduction: changes = (0, -value)
        }
        try postedGross.checkPostingChange(changes.gross)
        try postedDeductions.checkPostingChange(changes.deductions)
        if let net { try net.amount.checkPostingChange(changes.gross - changes.deductions) }
    }

    init(period: UUID, currency: PayCurrency, actual: PayEstimate, adjustments: [Adjustment], payments: [Payment],
         otherUnallocated: PayReceiptTotal = .zero) throws {
        var seen = Set<UUID>()
        func check(_ id: UUID, _ value: PayMoney) throws {
            guard seen.insert(id).inserted else { throw Failure.duplicate }
            guard value.currency == currency else { throw PayError.currencyMismatch(id) }
        }
        for value in [actual.base, actual.gross, actual.deducted, actual.net].compactMap({ $0 }) {
            guard value.currency == currency else { throw PayError.currencyMismatch(period) }
        }
        for line in actual.lines {
            if case .calculated(let value, _) = line.result { try check(line.id, value) }
        }
        var earned = actual.gross?.amount ?? .zero
        var held = actual.deducted?.amount ?? .zero
        var amountPaid = PayReceiptTotal.zero
        var unmatched = otherUnallocated
        for row in adjustments {
            try check(row.id, row.amount)
            guard row.amount.amount.decimal > 0, row.reason.hasPayReason
            else { throw Failure.invalidAdjustment }
            guard row.period == period else { continue }
            let value = row.amount.amount
            switch row.direction {
            case .increaseGross: earned = try earned.reportingSum(value)
            case .reduceGross: earned = try earned.reportingDifference(value)
            case .increaseDeduction: held = try held.reportingSum(value)
            case .refundDeduction: held = try held.reportingDifference(value)
            }
        }
        for payment in payments {
            try check(payment.id, payment.amount)
            unmatched = try unmatched.adding(payment.unallocated(), historical: true)
            amountPaid = try amountPaid.adding(payment.allocations[period] ?? .zero, historical: true)
        }
        func money(_ value: PayNumber) -> PayMoney { PayMoney(amount: value, currency: currency) }
        postedGross = earned
        postedDeductions = held
        gross = actual.gross == nil ? nil : money(earned)
        deductions = actual.deducted == nil ? nil : money(held)
        paid = try money(PayNumber(reporting: amountPaid))
        unallocated = Remainder(amount: unmatched, currency: currency)
        if gross != nil, deductions != nil {
            let takeHome = try earned.reportingDifference(held)
            net = money(takeHome)
            balance = try money(PayNumber(reporting: amountPaid, deductedFrom: takeHome))
        } else {
            net = nil
            balance = nil
        }
    }
}
