import Foundation
import Testing
@testable import Worktact

struct PayPostingDraftTests {
    private let current = PayPeriodOption(id: UUID(), title: "P")
    private let previous = PayPeriodOption(id: UUID(), title: "Q")
    private let now = Date(timeIntervalSinceReferenceDate: 1_000_000_000)

    private func scope(zone: String = "UTC", periods: [PayPeriodOption]? = nil) throws -> PayPostingScope {
        try PayPostingScope(profileName: "Sample", zone: zone, currency: PayCurrency("EUR"),
                            periods: periods ?? [current, previous])
    }

    private func draft(_ mode: PayPostingDraft.Mode) throws -> PayPostingDraft {
        var draft = PayPostingDraft(mode: mode)
        let day = try #require(LocalDay(year: 2024, month: 3, day: 1))
        let time = try #require(WallTime(hour: 12))
        draft.when.day = day
        draft.when.time = time
        draft.amount = "3000,10000001"
        draft.note = "Sample"
        return draft
    }

    @Test func blankFieldsRequireExplicitValues() throws {
        let blank = PayPostingDraft(mode: .receipt)
        #expect(blank.allocations.isEmpty && blank.note.isEmpty && blank.amount.isEmpty)
        #expect(blank.when.time == nil && blank.when.day == nil)
        #expect(throws: PayPostingIssue.date) { try blank.review(in: scope(), now: now) }
        for text in ["", "0", "0,000", "-100", "3,11.00", "0.000000001", "1e3", "2 000", "NaN"] {
            #expect(throws: PayPostingIssue.amount) { try PayPostingDraft.positive(text) }
        }
        #expect(try PayPostingDraft.positive("12.34") == PayPostingDraft.positive("12,34"))
        var item = try draft(.receipt)
        item.note = "\u{200B}"
        #expect(throws: PayPostingIssue.purpose) { try item.review(in: scope(), now: now) }
    }

    @Test func exactPartialAllocationAndStableRetry() throws {
        var item = try draft(.receipt)
        item.allocations = [.init(period: current.id, amount: "2000.09"),
                            .init(period: previous.id, amount: "1000,01")]
        let ready = try item.review(in: scope(), now: now)
        #expect(try item.review(in: scope(), now: now) == ready)
        guard case let .receipt(payment, when, purpose, rest) = ready else {
            Issue.record("Missing payment")
            return
        }
        #expect(payment.id == item.id && purpose == item.note && payment.amount.currency.code == "EUR")
        #expect(WorkCalendar(timeZone: .gmt).wallTime(at: when) == item.when.time)
        #expect(try rest == PayNumber("0.00000001"))
        #expect(try payment.allocations[current.id] == PayNumber("2000.09"))
        #expect(try payment.allocations[previous.id] == PayNumber("1000.01"))
        #expect(try payment.unallocated() == rest)
        item.allocations.removeAll()
        let empty = try item.review(in: scope(periods: []), now: now)
        guard case .receipt(let full, _, _, let remaining) = empty else {
            Issue.record("Missing unallocated payment")
            return
        }
        #expect(full.allocations.isEmpty && remaining == full.amount.amount)
    }

    @Test func allocationDisallowsNegativeDuplicateUnknownAndExcess() throws {
        var item = try draft(.receipt)
        item.allocations = [.init(period: current.id, amount: "-1")]
        #expect(throws: PayPostingIssue.allocation) { try item.review(in: scope(), now: now) }
        item.allocations = [.init(period: UUID(), amount: "1")]
        #expect(throws: PayPostingIssue.allocation) { try item.review(in: scope(), now: now) }
        item.allocations = [.init(period: current.id, amount: "3000.1"), .init(period: current.id, amount: "0.00000002")]
        #expect(throws: PayPostingIssue.duplicatedPeriod) { try item.review(in: scope(), now: now) }
        item.allocations[1].period = previous.id
        #expect(throws: PayPostingIssue.overallocated) { try item.review(in: scope(), now: now) }
        #expect(throws: PayPostingIssue.periods) {
            try item.review(in: scope(periods: [current, current]), now: now)
        }
        #expect(throws: PayPostingIssue.periods) {
            try item.review(in: scope(periods: [current, .init(id: UUID(), title: "P")]), now: now)
        }
    }

    @Test func allDirectionsRequireTargetAndNonemptyReason() throws {
        var item = try draft(.adjustment)
        #expect(throws: PayPostingIssue.target) { try item.review(in: scope(), now: now) }
        item.target = current.id
        #expect(throws: PayPostingIssue.direction) { try item.review(in: scope(), now: now) }
        for direction in [PaySettlement.Adjustment.Direction.increaseGross, .reduceGross,
                          .increaseDeduction, .refundDeduction] {
            item.direction = direction
            item.note = " "
            #expect(throws: PayPostingIssue.reason) { try item.review(in: scope(), now: now) }
            item.note = "A\nB"
            let review = try item.review(in: scope(), now: now)
            guard case let .adjustment(row, _) = review else {
                Issue.record("Missing adjustment")
                return
            }
            #expect(row.direction == direction && row.period == current.id && row.reason == "A\nB")
            #expect(try row.amount.amount == PayNumber("3000.10000001"))
            item.amount = "3000.10000002"
            #expect(try item.review(in: scope(), now: now) != review)
            item.amount = "3000.10000001"
        }
        item.target = UUID()
        #expect(throws: PayPostingIssue.target) { try item.review(in: scope(), now: now) }
    }

    @Test func reviewRetainsAllDigitsAndUsesTheSelectedZoneAcrossAMidnightBoundary() throws {
        let large = try PayMoney(amount: PayPostingDraft.positive("999999999999999999,12345678"),
                                 currency: PayCurrency("EUR"))
        let english = Locale(identifier: "en_US")
        let russian = Locale(identifier: "ru_RU")
        let text = PayEntryDisplay.amount(large, locale: english)
        #expect(text.hasSuffix(".12345678 EUR"))
        #expect(String(text.filter(\.isNumber)) == "99999999999999999912345678")
        #expect(PayEntryDisplay.amount(large, locale: russian).hasSuffix(",12345678 EUR"))
        let date = try #require(LocalDay(year: 2024, month: 1, day: 1))
        let midnight = try WorkCalendar(timeZone: .gmt).dayInterval(on: date).start
        let previous = try #require(TimeZone(identifier: "America/New_York"))
        #expect(try PayEntryDisplay.day(date, locale: english).contains("2024"))
        #expect(PayEntryDisplay.instant(midnight, zone: previous, locale: english).contains("2023"))
        #expect(PayEntryDisplay.instant(midnight, zone: .gmt, locale: english).contains("2024"))
    }

    @Test func repeatedClockRequiresOccurrenceAndGapIsRejected() throws {
        let zone = "America/New_York"
        var stamp = PayPostingTime()
        let repeated = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let repeatedTime = try #require(WallTime(hour: 1, minute: 30))
        stamp.day = repeated
        stamp.time = repeatedTime
        #expect(throws: PayPostingIssue.fold) { try stamp.instant(in: zone, now: now) }
        stamp.occurrence = .earlier
        let first = try stamp.instant(in: zone, now: now)
        stamp.occurrence = .later
        let last = try stamp.instant(in: zone, now: now)
        #expect(last.timeIntervalSince(first) == 3600)
        let tz = try #require(TimeZone(identifier: zone))
        let locale = Locale(identifier: "ru_RU")
        #expect(PayEntryDisplay.instant(first, zone: tz, locale: locale) !=
                PayEntryDisplay.instant(last, zone: tz, locale: locale))
        #expect(throws: PayPostingIssue.future) { try stamp.instant(in: zone, now: first) }
        let skipped = try #require(LocalDay(year: 2024, month: 3, day: 10))
        stamp.day = skipped
        #expect(stamp.occurrence == nil)
        let skippedTime = try #require(WallTime(hour: 2, minute: 30))
        stamp.time = skippedTime
        #expect(throws: WorkCalendar.ResolutionError.self) { try stamp.instant(in: zone, now: now) }
        #expect(throws: PayPostingIssue.zone) { try stamp.instant(in: "UTC+08:75", now: now) }
    }
}
