import Foundation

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
    let unallocated: PayMoney

    init(period: UUID, currency: PayCurrency, actual: PayEstimate, adjustments: [Adjustment], payments: [Payment],
         otherUnallocated: PayNumber = .zero) throws {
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
        var earned = actual.gross?.amount
        var held = actual.deducted?.amount
        var amountPaid = PayNumber.zero
        var unmatched = otherUnallocated
        for row in adjustments {
            try check(row.id, row.amount)
            guard row.amount.amount.decimal > 0, row.reason.hasPayReason
            else { throw Failure.invalidAdjustment }
            guard row.period == period else { continue }
            let value = row.amount.amount
            switch row.direction {
            case .increaseGross: earned = try earned?.adding(value)
            case .reduceGross: earned = try earned?.subtracting(value)
            case .increaseDeduction: held = try held?.adding(value)
            case .refundDeduction: held = try held?.subtracting(value)
            }
        }
        for payment in payments {
            try check(payment.id, payment.amount)
            unmatched = try unmatched.adding(payment.unallocated())
            amountPaid = try amountPaid.adding(payment.allocations[period] ?? .zero)
        }
        func money(_ value: PayNumber) -> PayMoney { PayMoney(amount: value, currency: currency) }
        gross = earned.map(money)
        deductions = held.map(money)
        paid = money(amountPaid)
        unallocated = money(unmatched)
        if let earned, let held {
            let takeHome = try earned.subtracting(held)
            net = money(takeHome)
            balance = try money(takeHome.subtracting(amountPaid))
        } else {
            net = nil
            balance = nil
        }
    }
}
