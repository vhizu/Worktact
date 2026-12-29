import Foundation

/// One evaluation covers one explicit period in one currency under one set of rules.
struct PayCalculator: Sendable {
    private let rules: PayRules
    private let index: PayIndex
    private let version: PayTimeline.Version?

    init(_ rules: PayRules) throws {
        self.rules = rules
        index = try PayIndex(rules)
        version = nil
    }

    init(snapshot: PayTimeline.Version) throws {
        try snapshot.validate()
        rules = snapshot.rules
        index = try PayIndex(snapshot.rules)
        version = snapshot
    }

    func calculate(_ facts: PayFacts) throws -> PayEstimate {
        try calculate(facts, reportingNegativeBasis: false)
    }

    /// Existing periods can have a fixed deduction but no earned hours.
    /// Keep the known lines for review. Never charge a negative percentage.
    func calculate(_ facts: PayFacts, reportingNegativeBasis: Bool) throws -> PayEstimate {
        try facts.validate()
        let coverage = try facts.segments.map(index.coverage)
        var lines: [PayLine] = []
        var gross: PayNumber? = .zero
        var deducted: PayNumber? = .zero

        func record(_ id: UUID, _ group: PayLine.Group, _ result: PayLine.Result, into sum: inout PayNumber?) throws {
            lines.append(PayLine(id: id, group: group, result: result))
            switch result {
            case let .calculated(value, _): sum = try sum?.adding(value.amount)
            case .incomplete: sum = nil
            }
        }

        func remaining() throws -> PayNumber? {
            guard let gross, let deducted else { return nil }
            return try gross.subtracting(deducted)
        }

        for row in rules.bases {
            let result: PayLine.Result
            switch row.formula {
            case let .hourly(rate):
                result = try hourly(rate, milliseconds: coverage?.total)
            case let .salary(amount, basis):
                result = try fixed(amount, .period(basis), facts)
            case let .fixed(amount, basis):
                result = try fixed(amount, basis, facts)
            case let .piece(rate, unit):
                if let count = facts.quantities[unit] {
                    let value = try rules.rounding.line(rate.amount, times: count.decimal)
                    result = .calculated(money(value), using: .quantity(count))
                } else {
                    result = .incomplete(.quantity(unit))
                }
            }
            try record(row.id, .base, result, into: &gross)
        }
        let base = gross
        for row in rules.additions {
            let result: PayLine.Result
            switch row.formula {
            case let .premium(marks, rate):
                let uncertain: Bool
                switch rules.overlap {
                case .stack: uncertain = !marks.isDisjoint(with: facts.unknownMarks)
                case .reject, .highestFirst: uncertain = !facts.unknownMarks.isEmpty
                }
                let duration = uncertain ? nil : coverage.map { $0.eligible[row.id, default: 0] }
                switch rate {
                case let .hourly(amount):
                    result = try hourly(amount, milliseconds: duration)
                case let .percent(percent, baseID):
                    result = try hourly(index.hourlyRate(baseID), milliseconds: duration, percent: percent)
                }
            case let .fixed(amount, basis):
                result = try fixed(amount, basis, facts)
            case let .percent(percent, of):
                switch of {
                case .base: result = try percentage(row.id, percent, base, missing: .base)
                case .grossSoFar: result = try percentage(row.id, percent, gross, missing: .gross)
                }
            }
            try record(row.id, .addition, result, into: &gross)
        }
        for row in rules.deductions {
            let result: PayLine.Result
            switch row.formula {
            case let .fixed(amount, basis):
                result = try fixed(amount, basis, facts)
            case let .percent(percent, of):
                switch of {
                case .base: result = try percentage(row.id, percent, base, missing: .base)
                case .gross: result = try percentage(row.id, percent, gross, missing: .gross)
                case .remaining:
                    let balance = try remaining()
                    if reportingNegativeBasis, let balance, balance.decimal < 0 {
                        result = .incomplete(.negativeBasis)
                    } else {
                        result = try percentage(row.id, percent, balance, missing: .remaining)
                    }
                }
            }
            try record(row.id, .deduction, result, into: &deducted)
        }
        return try PayEstimate(
            appliedVersion: version,
            lines: lines, base: base.map(money), gross: gross.map(money),
            deducted: deducted.map(money), net: remaining().map(money)
        )
    }

    private func money(_ amount: PayNumber) -> PayMoney {
        PayMoney(amount: amount, currency: rules.currency)
    }

    private func hourly(_ rate: PayMoney, milliseconds: Int64?, percent: PayNumber? = nil) throws -> PayLine.Result {
        guard let milliseconds else { return .incomplete(.segments) }
        let value: PayNumber
        if let percent {
            value = try rules.rounding.line(rate.amount, times: Decimal(milliseconds), percent.decimal, over: 360_000_000)
        } else {
            value = try rules.rounding.line(rate.amount, times: Decimal(milliseconds), over: 3_600_000)
        }
        return .calculated(money(value), using: .milliseconds(milliseconds))
    }

    private func fixed(_ amount: PayMoney, _ basis: PayFixedBasis, _ facts: PayFacts) throws -> PayLine.Result {
        let value: PayNumber
        let factor: PayFactor
        switch basis {
        case let .perUnit(code):
            guard let ids = facts.units[code] else { return .incomplete(.units(code)) }
            let count = Set(ids).count
            factor = .units(count)
            value = try rules.rounding.line(amount.amount, times: Decimal(count))
        case .period(.full):
            guard let earned = facts.creditFullPeriod else { return .incomplete(.archiveHistory) }
            guard earned else { return .calculated(money(.zero), using: .outsideCredit) }
            factor = .fullPeriod
            value = try rules.rounding.line(amount.amount)
        case let .period(.proportion(measure)):
            guard let share = facts.shares[measure] else { return .incomplete(.share(measure)) }
            factor = .proportion(share)
            value = try rules.rounding.line(amount.amount, times: share.earned.decimal, over: share.target.decimal)
        }
        return .calculated(money(value), using: factor)
    }

    private func percentage(
        _ id: UUID, _ percent: PayNumber, _ subtotal: PayNumber?, missing: PayMissing
    ) throws -> PayLine.Result {
        guard let subtotal else { return .incomplete(missing) }
        guard subtotal.decimal >= 0 else { throw PayError.negativeBasis(id) }
        let value = try rules.rounding.line(subtotal, times: percent.decimal, over: 100)
        return .calculated(money(value), using: .subtotal(money(subtotal)))
    }
}
