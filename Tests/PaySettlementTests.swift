import Foundation
import Testing
@testable import Worktact

struct PaySettlementTests {
    @Test func duplicatePaymentKeysAndInvisibleReasonsFail() throws {
        let receipt = try PaySettlement.Payment(id: UUID(), amount: money("10"), allocations: [period: PayNumber("9")])
        let data = try JSONEncoder().encode(receipt)
        let restored = try JSONDecoder().decode(PaySettlement.Payment.self, from: data)
        #expect(restored == receipt)
        let bytes = String(decoding: data, as: UTF8.self)
        let corrupted = bytes.replacingOccurrences(of: "\"9\"]", with: "\"9\",\"\(period)\",\"8\"]")
        #expect(throws: PaySettlement.Failure.duplicate) {
            try JSONDecoder().decode(PaySettlement.Payment.self, from: Data(corrupted.utf8))
        }
        for reason in ["\u{0}", "\u{FEFF}", "\u{200D}", "\t \r\n", "\u{2800}", "A\0B"] {
            let row = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("3"),
                                                   direction: .increaseGross, reason: reason)
            #expect(throws: PaySettlement.Failure.invalidAdjustment) { try evaluate([], adjustments: [row]) }
        }
    }

    private let period = UUID()
    private let other = UUID()
    private func money(_ n: String, _ c: String = "RUB") throws -> PayMoney {
        try PayMoney(amount: PayNumber(n), currency: PayCurrency(c))
    }

    private func evaluate(_ payments: [PaySettlement.Payment], adjustments: [PaySettlement.Adjustment] = [],
                          earned: Bool = true) throws -> PaySettlement {
        let actual = try PayEstimate(appliedVersion: nil, lines: [], base: nil, gross: earned ? money("100") : nil,
                                     deducted: money("10"), net: earned ? money("90") : nil)
        return try PaySettlement(period: period, currency: PayCurrency("RUB"), actual: actual,
                                 adjustments: adjustments, payments: payments)
    }

    @Test func historicalCorrectionsStayExactAcrossSignsAndDoNotWidenStoredAmounts() throws {
        func posting(_ direction: PaySettlement.Adjustment.Direction, _ amount: String) throws -> PaySettlement.Adjustment {
            try .init(id: UUID(), period: period, amount: money(amount), direction: direction, reason: "Test")
        }
        let huge = "999999999999999999.99999999"
        let one = try posting(.increaseGross, huge)
        let two = try posting(.refundDeduction, huge)
        let paid = try PaySettlement.Payment(id: UUID(), amount: money(huge), allocations: [period: PayNumber(huge)])
        let wide = try evaluate([paid], adjustments: [one, two])
        let gross = try #require(wide.gross)
        #expect(gross.amount.decimal.description == "1000000000000000099.99999999")
        #expect(wide.deductions?.amount.decimal.description == "-999999999999999989.99999999")
        #expect(wide.net?.amount.decimal.description == "2000000000000000089.99999998")
        #expect(wide.balance?.amount.decimal.description == "1000000000000000089.99999999")
        #expect(throws: PayError.precisionLimit) { try JSONEncoder().encode(gross) }
        #expect(throws: PayError.precisionLimit) { try wide.checkNewAdjustment(two) }
        let repair = try posting(.reduceGross, "0.00000001")
        let smaller = try evaluate([paid], adjustments: [one, two, repair])
        try smaller.checkNewAdjustment(repair)
        #expect(smaller.net?.amount.decimal.description == "2000000000000000089.99999997")
        let reverse = try posting(.reduceGross, huge)
        let repay = try posting(.increaseDeduction, huge)
        let final = try evaluate([], adjustments: [one, two, reverse, repay])
        let empty = try evaluate([])
        let reordered = try evaluate([], adjustments: [repay, reverse, two, one])
        #expect(final == empty && final == reordered)
    }

    @Test func unpricedCorrectionsStayUnknownAndCannotGrowAnExcess() throws {
        let large = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("999999999999999999"),
                                                 direction: .reduceGross, reason: "Test")
        let small = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("1"),
                                                 direction: .reduceGross, reason: "Test")
        let value = try evaluate([], adjustments: [large, small], earned: false)
        #expect(value.gross == nil && value.net == nil && value.balance == nil)
        #expect(throws: PayError.precisionLimit) { try value.checkNewAdjustment(small) }
    }

    @Test func partialPaymentsAndOverpaymentKeepGrossUnchanged() throws {
        let first = try PaySettlement.Payment(id: UUID(), amount: money("98.50"),
                                              allocations: [period: PayNumber("70"), other: PayNumber("25")])
        let second = try PaySettlement.Payment(id: UUID(), amount: money("45"),
                                               allocations: [period: PayNumber("45")])
        let initial = try evaluate([first])
        #expect(initial.unallocated.amount.decimal == Decimal(35) / 10)
        #expect(initial.paid.amount.decimal == 70 && initial.balance?.amount.decimal == 20)
        let final = try evaluate([first, second])
        #expect(final.gross == initial.gross && final.deductions == initial.deductions)
        #expect(final.balance?.amount.decimal == -25 && final.paid.amount.decimal == 115)
        let unknown = try evaluate([first], earned: false)
        #expect(unknown.balance == nil && unknown.net == nil && unknown.paid == initial.paid)
    }

    @Test func explanationsKeepLineBreaksAndAdjustmentAmounts() throws {
        for reason in ["A\nB", "A\r\nB", "A\tB"] {
            let row = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("3"),
                                                   direction: .increaseGross, reason: reason)
            let total = try evaluate([], adjustments: [row])
            #expect(total.gross?.amount.decimal == 103)
        }
    }

    @Test func adjustmentsKeepDirectionAndPeriodDistinct() throws {
        let bonus = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("5"),
                                                 direction: .increaseGross, reason: "A")
        let refund = try PaySettlement.Adjustment(id: UUID(), period: period, amount: money("3"),
                                                  direction: .refundDeduction, reason: "B")
        let outside = try PaySettlement.Adjustment(id: UUID(), period: other, amount: money("6"),
                                                   direction: .increaseDeduction, reason: "C")
        let total = try evaluate([], adjustments: [bonus, refund, outside])
        #expect(total.gross?.amount.decimal == 105 && total.deductions?.amount.decimal == 7)
        #expect(total.net?.amount.decimal == 98 && total.paid.amount == .zero)
    }

    @Test func paymentsRejectRepeatedIdentityWrongCurrencyAndOverallocation() throws {
        let first = try PaySettlement.Payment(id: UUID(), amount: money("20"), allocations: [:])
        let bad = try PaySettlement.Payment(id: UUID(), amount: money("8"),
                                            allocations: [period: PayNumber("6"), other: PayNumber("3")])
        let mixed = try PaySettlement.Payment(id: UUID(), amount: money("1", "USD"), allocations: [:])
        #expect(throws: PaySettlement.Failure.duplicate) { try evaluate([first,first]) }
        #expect(throws: PaySettlement.Failure.allocationExceeded) { try evaluate([bad]) }
        #expect(throws: PayError.currencyMismatch(mixed.id)) { try evaluate([mixed]) }
    }
}
