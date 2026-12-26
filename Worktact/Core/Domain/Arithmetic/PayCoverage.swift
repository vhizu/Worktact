import Foundation

extension String {
    var hasPayLabel: Bool {
        rangeOfCharacter(from: .newlines) == nil && !utf8.contains(9) && hasPayReason
    }

    /// Explanations may contain a multiline audit trail. Labels and codes may not.
    var hasPayReason: Bool {
        guard !unicodeScalars.contains(where: {
            $0.properties.generalCategory == .control && $0.value != 9 && $0.value != 10 && $0.value != 13
        }) else { return false }
        return unicodeScalars.contains { scalar in
            if scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint || scalar.value == 0x2800 {
                return false
            }
            switch scalar.properties.generalCategory {
            case .control, .format, .nonspacingMark, .enclosingMark, .spacingMark, .unassigned: return false
            default: return true
            }
        }
    }
}

private func validateCode(_ code: String) throws {
    guard code.hasPayLabel, code == code.trimmingCharacters(in: .whitespacesAndNewlines) else {
        throw PayError.invalidCode
    }
}

private func validateMarks(_ marks: Set<PayMark>) throws {
    for case let .custom(code) in marks { try validateCode(code) }
}

private func validateMeasure(_ measure: PayMeasure) throws {
    if case let .custom(code) = measure { try validateCode(code) }
}

extension PayFacts {
    func validate() throws {
        for key in units.keys { try validateCode(key) }
        for (unit, quantity) in quantities {
            try validateCode(unit)
            guard quantity.decimal >= 0 else { throw PayError.negativeQuantity(unit) }
        }
        for (measure, share) in shares {
            try validateMeasure(measure)
            let earned = share.earned.decimal
            let target = share.target.decimal
            guard earned >= 0, target > 0, earned <= target else { throw PayError.invalidShare(measure) }
            if measure == .plannedMilliseconds || measure == .actualMilliseconds {
                guard earned.exponent >= 0, target.exponent >= 0 else { throw PayError.invalidShare(measure) }
            }
        }
    }
}

struct PayCoverage: Sendable {
    var total: Int64 = 0
    var eligible: [UUID: Int64] = [:]
}

/// Validate the complete recipe, even when time or production is still unavailable.
struct PayIndex: Sendable {
    private var premiums: [(id: UUID, marks: Set<PayMark>)] = []
    private var rates: [UUID: PayMoney] = [:]
    private let overlap: PayOverlap

    init(_ rules: PayRules) throws {
        guard !rules.bases.isEmpty else { throw PayError.missingBase }
        overlap = rules.overlap
        var ids: Set<UUID> = []
        for id in rules.bases.map(\.id) + rules.additions.map(\.id) + rules.deductions.map(\.id) {
            guard ids.insert(id).inserted else { throw PayError.duplicateComponent(id) }
        }

        func validateRate(_ number: PayNumber, _ id: UUID) throws {
            guard number.decimal >= 0 else { throw PayError.negativeRate(id) }
        }

        func validate(_ money: PayMoney, _ id: UUID, _ basis: PayFixedBasis? = nil) throws {
            guard money.currency == rules.currency else { throw PayError.currencyMismatch(id) }
            try validateRate(money.amount, id)
            switch basis {
            case let .perUnit(code): try validateCode(code)
            case let .period(.proportion(measure)): try validateMeasure(measure)
            case .period(.full), nil: break
            }
        }

        for row in rules.bases {
            switch row.formula {
            case let .hourly(rate):
                try validate(rate, row.id)
                rates[row.id] = rate
            case let .fixed(rate, basis): try validate(rate, row.id, basis)
            case let .salary(rate, basis): try validate(rate, row.id, .period(basis))
            case let .piece(rate, unit):
                try validate(rate, row.id)
                try validateCode(unit)
            }
        }
        var indexed: [UUID: Set<PayMark>] = [:]
        for row in rules.additions {
            switch row.formula {
            case let .fixed(rate, basis): try validate(rate, row.id, basis)
            case let .percent(percent, _): try validateRate(percent, row.id)
            case let .premium(marks, rate):
                try validateMarks(marks)
                switch rate {
                case let .hourly(rate): try validate(rate, row.id)
                case let .percent(percent, baseID):
                    try validateRate(percent, row.id)
                    guard rates[baseID] != nil else { throw PayError.invalidHourlySource(row.id) }
                }
                indexed[row.id] = marks
                premiums.append((row.id, marks))
            }
        }
        for row in rules.deductions {
            switch row.formula {
            case let .fixed(rate, basis): try validate(rate, row.id, basis)
            case let .percent(percent, _): try validateRate(percent, row.id)
            }
        }
        if case let .highestFirst(priority) = overlap {
            guard priority.count == indexed.count, Set(priority) == Set(indexed.keys) else {
                throw PayError.invalidPriority
            }
            premiums = priority.compactMap { id in indexed[id].map { (id, $0) } }
        }
    }

    func hourlyRate(_ id: UUID) throws -> PayMoney {
        guard let rate = rates[id] else { throw PayError.invalidHourlySource(id) }
        return rate
    }

    func coverage(_ segments: [PaySegment]) throws -> PayCoverage {
        var coverage = PayCoverage()
        var conflicts: Set<UUID> = []
        for segment in segments {
            try validateMarks(segment.marks)
            let duration = segment.milliseconds
            let sum = coverage.total.addingReportingOverflow(duration)
            guard duration > 0, !sum.overflow else { throw PayError.invalidDuration }
            coverage.total = sum.partialValue
            var firstMatch: UUID?
            for premium in premiums where premium.marks.isSubset(of: segment.marks) {
                // Each row is counted at most once per segment and is bounded by total.
                coverage.eligible[premium.id, default: 0] += duration
                if case .highestFirst = overlap { break }
                if case .reject = overlap, let firstMatch {
                    conflicts.insert(firstMatch)
                    conflicts.insert(premium.id)
                }
                firstMatch = premium.id
            }
        }
        guard conflicts.isEmpty else {
            throw PayError.overlappingPremiums(premiums.map(\.id).filter(conflicts.contains))
        }
        return coverage
    }
}
