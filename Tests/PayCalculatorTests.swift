import Foundation
import Testing
@testable import Worktact

private func key(_ n: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, n))
}

private func money(_ text: String, _ code: String = "RUB") throws -> PayMoney {
    try PayMoney(amount: PayNumber(text), currency: PayCurrency(code))
}

private func row<T>(_ n: UInt8, _ formula: T) -> PayComponent<T> {
    PayComponent(id: key(n), formula: formula)
}

private func calculator(
    _ bases: [PayComponent<PayBase>],
    additions: [PayComponent<PayAddition>] = [],
    deductions: [PayComponent<PayDeduction>] = [],
    overlap: PayOverlap = .stack,
    scale: Int = 2,
    mode: PayRounding.Mode = .nearestAway
) throws -> PayCalculator {
    try PayCalculator(PayRules(
        currency: PayCurrency("RUB"), rounding: PayRounding(scale: scale, mode: mode),
        overlap: overlap, bases: bases, additions: additions, deductions: deductions
    ))
}

private let hour: Int64 = 3_600_000

@Suite struct PayCalculatorTests {
    @Test func controlExampleAndUnpaidNightBreak() throws {
        let pay = try calculator(
            [row(1, .hourly(money("350")))],
            additions: [row(2, .premium(requiring: [.night], rate: .percent(PayNumber("20"), hourlyBase: key(1))))]
        )
        var facts = PayFacts(segments: [
            PaySegment(milliseconds: 4 * hour, marks: []),
            PaySegment(milliseconds: 8 * hour, marks: [.night])
        ])
        let full = try pay.calculate(facts)
        #expect(try full.base == money("4200"))
        #expect(try full.lines[1].result == .calculated(money("560"), using: .milliseconds(8 * hour)))
        #expect(try full.gross == money("4760"))
        #expect(full.net == full.gross)

        // The caller has already removed the 30-minute unpaid part of the night.
        facts.segments = [
            PaySegment(milliseconds: 4 * hour, marks: []),
            PaySegment(milliseconds: 3 * hour, marks: [.night]),
            PaySegment(milliseconds: 4 * hour + hour / 2, marks: [.night])
        ]
        let reduced = try pay.calculate(facts)
        #expect(try reduced.base == money("4025"))
        #expect(try reduced.lines[1].result == .calculated(money("525"), using: .milliseconds(15 * hour / 2)))
        #expect(try reduced.gross == money("4550"))
    }

    @Test func combinedAndOrdered() throws {
        let pay = try calculator([
            row(1, .hourly(money("120"))),
            row(2, .fixed(money("50"), basis: .perUnit("shift"))),
            row(3, .salary(money("3000"), basis: .proportion(.actualUnits))),
            row(4, .piece(money("12.5"), unit: "output"))
        ], additions: [
            row(5, .percent(PayNumber("10"), of: .base)),
            row(6, .fixed(money("5"), basis: .perUnit("shift"))),
            row(7, .percent(PayNumber("10"), of: .grossSoFar))
        ], deductions: [
            row(8, .percent(PayNumber("10"), of: .gross)),
            row(9, .fixed(money("30"), basis: .period(.full))),
            row(10, .percent(PayNumber("5"), of: .remaining))
        ])
        let facts = try PayFacts(
            segments: [PaySegment(milliseconds: 3 * hour / 2, marks: [])],
            units: ["shift": [key(20), key(20), key(21)]],
            shares: [.actualUnits: PayShare(earned: PayNumber("1"), target: PayNumber("3"))],
            quantities: ["output": PayNumber("2.6")]
        )
        let result = try pay.calculate(facts)
        #expect(try result.base == money("1312.50"))
        #expect(try result.gross == money("1599.13"))
        #expect(try result.deducted == money("260.37"))
        #expect(try result.net == money("1338.76"))
        #expect(try result.lines[1].result == .calculated(money("100"), using: .units(2)))
        #expect(try result.lines[6].result == .calculated(money("145.38"), using: .subtotal(money("1453.75"))))
        #expect(try result.lines[9].result == .calculated(money("70.46"), using: .subtotal(money("1409.22"))))
        #expect(result.lines.map(\.id) == (1...10).map(key))
        #expect(try pay.calculate(facts) == result)
    }

    @Test func segmentedPremiumCompetition() throws {
        let bases: [PayComponent<PayBase>] = try [row(1, .hourly(money("100")))]
        let additions: [PayComponent<PayAddition>] = try [
            row(2, .premium(requiring: [.night], rate: .percent(PayNumber("10"), hourlyBase: key(1)))),
            row(3, .premium(requiring: [.overtime], rate: .hourly(money("20")))),
            row(4, .premium(requiring: [.specialDay, .custom("duty")], rate: .hourly(money("40"))))
        ]
        let facts = PayFacts(segments: [
            PaySegment(milliseconds: hour, marks: [.night]),
            PaySegment(milliseconds: hour, marks: [.night, .overtime]),
            PaySegment(milliseconds: hour, marks: [.night, .specialDay]),
            PaySegment(milliseconds: hour, marks: [.night, .overtime, .specialDay, .custom("duty")])
        ])
        let stacked = try calculator(bases, additions: additions, overlap: .stack)
        #expect(try stacked.calculate(facts).gross == money("520"))
        let priority = try calculator(bases, additions: additions, overlap: .highestFirst([key(4), key(3), key(2)]))
        #expect(try priority.calculate(facts).gross == money("480"))
        let reject = try calculator(bases, additions: additions, overlap: .reject)
        #expect(throws: PayError.overlappingPremiums([key(2), key(3), key(4)])) { try reject.calculate(facts) }
        #expect(try reject.calculate(PayFacts(segments: [.init(milliseconds: hour, marks: [.night])])).gross == money("110"))
    }

    @Test func partialFactsKeepIndependentAmounts() throws {
        let pay = try calculator([
            row(1, .hourly(money("20"))),
            row(2, .piece(money("10"), unit: "count")),
            row(3, .salary(money("50"), basis: .proportion(.plannedUnits))),
            row(4, .fixed(money("10"), basis: .perUnit("shift")))
        ], additions: [
            row(5, .percent(PayNumber("10"), of: .base)),
            row(6, .premium(requiring: [.night], rate: .hourly(money("5"))))
        ], deductions: [
            row(7, .fixed(money("1"), basis: .period(.full)))
        ])
        let partial = try pay.calculate(PayFacts(segments: [.init(milliseconds: hour, marks: [.night])]))
        #expect(partial.base == nil && partial.gross == nil && partial.net == nil)
        #expect(try partial.deducted == money("1"))
        #expect(partial.lines[1].result == .incomplete(.quantity("count")))
        #expect(partial.lines[2].result == .incomplete(.share(.plannedUnits)))
        #expect(partial.lines[3].result == .incomplete(.units("shift")))
        #expect(partial.lines[4].result == .incomplete(.base))
        #expect(try partial.lines[5].result == .calculated(money("5"), using: .milliseconds(hour)))
        let absent = try pay.calculate(PayFacts())
        #expect(absent.lines[0].result == .incomplete(.segments))
        #expect(absent.lines[5].result == .incomplete(.segments))
        let zero = try pay.calculate(PayFacts(
            segments: [], units: ["shift": []],
            shares: [.plannedUnits: PayShare(earned: .zero, target: PayNumber("2"))],
            quantities: ["count": .zero]
        ))
        #expect(try zero.gross == money("0"))
        #expect(try zero.net == money("-1"))
    }

    @Test func periodsAndFractionsAreExplicit() throws {
        let pay = try calculator([
            row(1, .salary(money("300"), basis: .full)),
            row(2, .fixed(money("50"), basis: .period(.proportion(.plannedMilliseconds)))),
            row(3, .salary(money("101"), basis: .proportion(.actualMilliseconds)))
        ], deductions: [row(4, .percent(PayNumber("10"), of: .base))])
        var facts = try PayFacts(units: ["shift": [key(20), key(21)]], shares: [
            .plannedMilliseconds: PayShare(earned: PayNumber("3000"), target: PayNumber("6000")),
            .actualMilliseconds: PayShare(earned: PayNumber("2000"), target: PayNumber("6000"))
        ])
        #expect(try pay.calculate(facts).gross == money("358.67"))
        #expect(try pay.calculate(facts).net == money("322.80"))
        facts.shares[.actualMilliseconds] = try PayShare(earned: PayNumber("2000"), target: PayNumber("8000"))
        #expect(try pay.calculate(facts).gross == money("350.25"))
        facts.shares[.actualMilliseconds] = try PayShare(earned: PayNumber("0.0"), target: PayNumber("8000.0"))
        #expect(try pay.calculate(facts).gross == money("325"))
    }

    @Test func segmentBoundariesDoNotIntroduceRounding() throws {
        let pay = try calculator(
            [row(1, .hourly(money("3600")))],
            additions: [row(2, .premium(requiring: [.night], rate: .percent(PayNumber("200"), hourlyBase: key(1))))],
            mode: .nearestEven
        )
        let whole = try pay.calculate(PayFacts(segments: [.init(milliseconds: 5, marks: [.night])]))
        let split = try pay.calculate(PayFacts(segments: Array(repeating: .init(milliseconds: 1, marks: [.night]), count: 5)))
        #expect(whole == split)
        #expect(try whole.base == money("0"))
        #expect(try whole.gross == money("0.01"))
    }

    @Test func fractionalRatesAgainstIntegerReference() throws {
        let pay = try calculator(
            [row(1, .hourly(money("123.4567")))],
            additions: [row(2, .premium(requiring: [.night], rate: .percent(PayNumber("17.89"), hourlyBase: key(1))))],
            scale: 3
        )
        for ms: Int64 in stride(from: 1, through: 3_600_000, by: 19_999) {
            let result = try pay.calculate(PayFacts(segments: [.init(milliseconds: ms, marks: [.night])]))
            let denominator: Int64 = 10_000 * 3_600_000 * 10_000
            let numerator: Int64 = 1_234_567 * ms * 1_789 * 1_000
            let expected = (numerator + denominator / 2) / denominator
            let gross = try #require(result.gross)
            let base = try #require(result.base)
            #expect((gross.amount.decimal - base.amount.decimal) * 1_000 == Decimal(expected))
        }
    }

    @Test func unknownAdditionPreservesIndependentDeductions() throws {
        let pay = try calculator(
            [row(1, .salary(money("300"), basis: .proportion(.custom("allocation"))))],
            additions: [
                row(2, .fixed(money("10"), basis: .perUnit("extra"))),
                row(3, .percent(PayNumber("5"), of: .grossSoFar))
            ],
            deductions: [
                row(4, .percent(PayNumber("10"), of: .base)),
                row(5, .percent(PayNumber("2"), of: .gross)),
                row(6, .percent(PayNumber("1"), of: .remaining))
            ]
        )
        let share = try PayShare(earned: PayNumber("0.125"), target: PayNumber("0.375"))
        let result = try pay.calculate(PayFacts(shares: [.custom("allocation"): share]))
        #expect(try result.base == money("100"))
        #expect(result.lines[2].result == .incomplete(.gross))
        #expect(try result.lines[3].result == .calculated(money("10"), using: .subtotal(money("100"))))
        #expect(result.lines[4].result == .incomplete(.gross))
        #expect(result.lines[5].result == .incomplete(.remaining))
        #expect(result.gross == nil && result.deducted == nil && result.net == nil)
    }
}

@Suite struct PayValidationTests {
    @Test func malformedRulesFailBeforeAnyWorkIsReported() throws {
        let base: [PayComponent<PayBase>] = try [row(1, .salary(money("75"), basis: .full))]
        #expect(throws: PayError.missingBase) { try calculator([]) }
        #expect(throws: PayError.duplicateComponent(key(1))) {
            try calculator(base, deductions: [row(1, .percent(PayNumber("1"), of: .base))])
        }
        #expect(throws: PayError.negativeRate(key(1))) { try calculator([row(1, .hourly(money("-1")))]) }
        #expect(throws: PayError.negativeRate(key(2))) {
            try calculator(base, deductions: [row(2, .percent(PayNumber("-2.3"), of: .gross))])
        }
        #expect(throws: PayError.currencyMismatch(key(2))) {
            try calculator(base, additions: [row(2, .fixed(money("100", "USD"), basis: .perUnit("shift")))])
        }
        #expect(throws: PayError.invalidHourlySource(key(2))) {
            try calculator(base, additions: [
                row(2, .premium(requiring: [.night], rate: .percent(PayNumber("3"), hourlyBase: key(1))))
            ])
        }
        #expect(throws: PayError.invalidCode) { try calculator([row(1, .piece(money("3"), unit: " "))]) }
    }

    @Test func prioritiesMustCoverExactlyThePremiumIDs() throws {
        let base: [PayComponent<PayBase>] = try [row(1, .hourly(money("1")))]
        let additions: [PayComponent<PayAddition>] = try [
            row(2, .premium(requiring: [.night], rate: .hourly(money("1")))),
            row(3, .premium(requiring: [.specialDay], rate: .hourly(money("1")))),
            row(4, .fixed(money("1"), basis: .period(.full)))
        ]
        for invalid in [[key(2)], [key(2), key(2)], [key(2), key(4)], [key(2), key(3), key(4)]] {
            #expect(throws: PayError.invalidPriority) {
                try calculator(base, additions: additions, overlap: .highestFirst(invalid))
            }
        }
    }

    @Test func invalidFactsAreNeverReportedAsZero() throws {
        let pay = try calculator([row(1, .hourly(money("10")))])
        for values: [Int64] in [[-1], [0], [.max, 1]] {
            let facts = PayFacts(segments: values.map { .init(milliseconds: $0, marks: []) })
            #expect(throws: PayError.invalidDuration) { try pay.calculate(facts) }
        }
        #expect(throws: PayError.invalidCode) {
            try pay.calculate(PayFacts(segments: [.init(milliseconds: 5, marks: [.custom(" ")])]))
        }
        #expect(throws: PayError.negativeQuantity("piece")) {
            try pay.calculate(PayFacts(quantities: ["piece": PayNumber("-0.01")]))
        }
        for (part, whole) in [("0", "0"), ("0", "-1"), ("-1", "1"), ("2", "1"), ("0.1", "1"), ("1", "1.1")] {
            let fraction = try PayShare(earned: PayNumber(part), target: PayNumber(whole))
            #expect(throws: PayError.invalidShare(.actualMilliseconds)) {
                try pay.calculate(PayFacts(shares: [.actualMilliseconds: fraction]))
            }
        }
    }

    @Test func deductionsCannotGenerateAnImplicitCredit() throws {
        let pay = try calculator([row(1, .salary(money("100"), basis: .full))], deductions: [
            row(2, .fixed(money("101"), basis: .period(.full))),
            row(3, .percent(PayNumber("5"), of: .remaining))
        ])
        #expect(throws: PayError.negativeBasis(key(3))) { try pay.calculate(PayFacts()) }
        let report = try pay.calculate(PayFacts(), reportingNegativeBasis: true)
        #expect(try report.gross == money("100"))
        #expect(report.deducted == nil && report.net == nil)
        #expect(report.lines.last?.result == .incomplete(.negativeBasis))
        let multiple = try calculator([row(1, .salary(money("100"), basis: .full))], deductions: [
            row(2, .fixed(money("101"), basis: .period(.full))),
            row(3, .percent(PayNumber("5"), of: .remaining)),
            row(4, .percent(PayNumber("10"), of: .gross)),
            row(5, .percent(PayNumber("3"), of: .remaining))
        ])
        let details = try multiple.calculate(PayFacts(), reportingNegativeBasis: true)
        #expect(details.lines.count == 5)
        #expect(details.lines[2].result == .incomplete(.negativeBasis))
        #expect(try details.lines[3].result == .calculated(money("10"), using: .subtotal(money("100"))))
        #expect(details.lines[4].result == .incomplete(.remaining))
        #expect(details.deducted == nil && details.net == nil)
        #expect(throws: PayError.negativeBasis(key(3))) { try multiple.calculate(PayFacts()) }
    }

    @Test func aggregateOverflowIsReported() throws {
        let pay = try calculator([
            row(1, .fixed(money("999999999999999999.99"), basis: .period(.full))),
            row(2, .fixed(money("0.01"), basis: .period(.full)))
        ])
        #expect(throws: PayError.precisionLimit) { try pay.calculate(PayFacts()) }
    }
}
