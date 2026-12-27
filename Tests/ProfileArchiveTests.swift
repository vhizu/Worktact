import Foundation
import Testing
@testable import Worktact

struct ProfileArchiveTests {
    private let id = UUID()
    private let first = LocalDay(year: 2001, month: 1, day: 1)!
    private func at(_ hour: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(hour * 3600)) }
    private func span(_ a: Int, _ b: Int) -> WorkInterval { WorkInterval(start: at(a), end: at(b))! }
    private func gap(_ a: Int?, _ b: Int?) -> ProfileArchiveGap {
        .init(start: a.map(at), end: b.map(at))
    }
    private func money(_ value: String) throws -> PayMoney {
        try PayMoney(amount: PayNumber(value), currency: PayCurrency("RUB"))
    }

    private func page(_ credit: PayCredit, day: Int, now: Int, archived: Bool,
                      gaps: [ProfileArchiveGap], actual: WorkInterval? = nil,
                      plan: WorkInterval? = nil, linked: Bool = false, posted: Bool = false) throws -> PayPage {
        var profile = WorkProfile(id: id, name: "Synthetic", zone: "UTC")
        profile.archived = archived
        profile.revision = 1
        var book = PayBook(profile: id)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                             scheme: .repeatingDays(anchor: first, length: 1), payments: [])
        try book.append(.init(id: calendar.id, profile: id, recorded: at(0), entry: .calendar(calendar, credit: credit)))
        let base = UUID(), salary = UUID()
        let rules = try PayRules(currency: PayCurrency("RUB"), rounding: .init(scale: 2, mode: .nearestEven),
            overlap: .reject, bases: [.init(id: base, formula: .hourly(money("350"))),
                                     .init(id: salary, formula: .salary(money("10"), basis: .full))],
            additions: [], deductions: [])
        let rate = PayTimeline.Version(id: UUID(), effective: at(0), rules: rules, zone: "UTC", night: nil,
            specialDays: [], labels: [.init(component: base, text: "Hourly"), .init(component: salary, text: "Salary")])
        let change = PayTimeline.Change(id: UUID(), recorded: at(0), retiring: nil,
                                        replacement: rate, historicalReason: nil)
        try book.append(.init(id: change.id, profile: id, recorded: at(0), entry: .change(change)))
        let date = try #require(first.adding(days: day))
        if posted {
            let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: date, currency: rules.currency)
            let payment = try PaySettlement.Payment(id: UUID(), amount: money("30"),
                                                     allocations: [bucket.id: PayNumber("30")])
            let receipt = PayEvent.Receipt(payment: payment, received: at(1), purpose: "Advance", destinations: [bucket])
            try book.append(.init(id: payment.id, profile: id, recorded: at(1), entry: .receipt(receipt)))
            let delta = try PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: money("5"),
                                                     direction: .increaseGross, reason: "Extra")
            try book.append(.init(id: delta.id, profile: id, recorded: at(2),
                                  entry: .adjustment(delta, date: at(2), destination: bucket)))
        }
        return try PayPage(profile: profile, book: book, workRevision: 1, request: .init(day: date),
                           now: at(now), archiveGaps: gaps) { _ in
            let plans = plan.map { [PayWorkSource.Plan(link: "A", interval: $0)] } ?? []
            let facts = actual.map { [PayWorkSource.Fact(id: UUID(), link: linked ? "A" : nil,
                                                          stage: .closed(.init(interval: $0, breaks: [])))] } ?? []
            return (PayWorkSource(profile: id, plans: plans, facts: facts), [.plan("A"): "Plan"])
        }
    }

    @Test(arguments: [PayCredit.beginning, .end])
    func amountsAndStatementsStayFrozenAfterArchiving(_ credit: PayCredit) throws {
        let expected = try money(credit == .beginning ? "710" : "700")
        for now in [5, 12, 49, 100] {
            let read = try page(credit, day: 0, now: now, archived: true, gaps: [gap(5, nil)],
                                actual: span(1, 3), plan: span(8, 16))
            let result = try read.projection()
            #expect(result.actual.settlement.gross == expected)
            #expect(result.combined == nil && result.remainingGross == nil && result.forecastIssue == .archived)
            #expect(!read.archiveHistoryIncomplete && !result.archiveHistoryIncomplete)
            #expect(try read.report().rows.allSatisfy { $0.stage == .actual })
        }
        for plan in [span(32, 40), nil] {
            let dayTwo = try page(credit, day: 1, now: 49, archived: true, gaps: [gap(5, nil)], plan: plan)
            #expect(try dayTwo.projection().actual.settlement.gross == money("0"))
            #expect(dayTwo.work.plans.isEmpty)
            var csv = Data()
            try dayTwo.report().csv { csv.append($0) }
            #expect(!String(decoding: csv, as: UTF8.self).contains("Plan"))
        }
    }

    @Test(arguments: [PayCredit.beginning, .end])
    func creditAtTheEndUsesTheLeftLimitAndNeverAnArbitraryTick(_ credit: PayCredit) throws {
        let gaps = [gap(24, 48)]
        for day in 0...2 {
            let saved = try page(credit, day: day, now: 73, archived: false, gaps: gaps)
            #expect(try saved.projection().actual.settlement.gross == money(day == 1 ? "0" : "10"))
        }
        let end = at(24).timeIntervalSinceReferenceDate
        let before = Date(timeIntervalSinceReferenceDate: end.nextDown)
        let last = try ProfileAvailability(archived: true, gaps: [.init(start: before, end: nil)])
        #expect(last.active(at: at(24), fromLeft: true) == false)
        let instant = try ProfileAvailability(archived: false, gaps: [gap(24, 24)])
        #expect(instant.active(at: at(24), fromLeft: true) == true)
        #expect(instant.active(at: at(24), fromLeft: false) == true)
    }

    @Test func plansSplitButAnOccurrenceStillHasExactlyOneIdentity() throws {
        let gaps = [gap(4, 6), gap(7, 10)]
        let read = try page(.beginning, day: 0, now: 11, archived: false, gaps: gaps, plan: span(2, 12))
        #expect(read.work.plans.map(\.link) == ["A"])
        #expect(read.work.plans.first?.intervals == [span(2, 4), span(6, 7), span(10, 12)])
        let rows = try read.report().rows.filter { $0.stage == .plan }
        #expect(rows.map(\.start) == [at(2), at(6), at(10)])
        #expect(rows.map(\.end) == [at(4), at(7), at(12)])
        #expect(rows.allSatisfy { $0.label == "Plan" })
        #expect(try read.projection().remainingGross == money("350"))
        let linked = try page(.beginning, day: 0, now: 11, archived: false, gaps: gaps,
                              actual: span(1, 3), plan: span(2, 12), linked: true)
        #expect(try linked.projection().remainingGross == money("0"))
        #expect(try linked.projection().actual.settlement.gross == money("710"))
    }

    @Test func factsAdjustmentsAndReceiptsSurviveEvenWhenThePeriodWasInactive() throws {
        let read = try page(.end, day: 1, now: 61, archived: false, gaps: [gap(5, 49)],
                            actual: span(31, 33), plan: span(32, 40), posted: true)
        let data = try read.projection().actual
        #expect(data.milliseconds == 7_200_000)
        #expect(try data.settlement.gross == money("705"))
        #expect(try data.settlement.paid == money("30"))
        #expect(try data.settlement.balance == money("675"))
        let rows = try read.report().rows
        #expect(rows.contains(where: { $0.kind == .receipt }))
        #expect(rows.contains(where: { $0.kind == .increaseGross }))
        #expect(!rows.contains(where: { $0.stage == .plan }))
    }

    @Test func unknownLegacyStartDoesNotImplyAnEarnedOrZeroSalary() throws {
        for gaps in [[], [gap(nil, 24)]] {
            let read = try page(.end, day: 0, now: 49, archived: gaps.isEmpty, gaps: gaps,
                                actual: span(1, 3), plan: span(8, 16), posted: true)
            let value = try read.projection()
            #expect(value.archiveHistoryIncomplete && read.archiveHistoryIncomplete)
            #expect(value.actual.settlement.gross == nil && value.actual.settlement.balance == nil)
            #expect(try value.actual.settlement.paid == money("30"))
            let lines = try #require(value.actual.components.first?.estimate.lines)
            #expect(lines.last?.result == .incomplete(.archiveHistory))
            let rows = try read.report().rows
            #expect(rows.contains(where: { $0.kind == .unknownArchiveStart && $0.incomplete }))
            #expect(rows.contains(where: { $0.label == "Hourly" && $0.amount?.decimal == 700 }))
            #expect(!rows.contains(where: { $0.stage == .plan }))
        }
        let resumed = try page(.beginning, day: 1, now: 49, archived: false, gaps: [gap(nil, 24)])
        #expect(!resumed.archiveHistoryIncomplete)
        #expect(try resumed.projection().actual.settlement.gross == money("10"))
    }

    @Test func timelineRoundTripRejectsBrokenHistoriesAndBackwardsClocks() throws {
        var state = FoundationState()
        try state.apply(.save(WorkProfile(id: id, name: "Example", zone: "UTC")))
        let current = state
        #expect(throws: StoreFailure.invalid) { try state.apply(.archive(id, true)) }
        #expect(state == current)
        try state.apply(.archive(id, true), at: at(5))
        let first = state
        #expect(throws: StoreFailure.invalid) { try state.apply(.archive(id, false), at: at(4)) }
        #expect(state == first)
        try state.apply(.archive(id, false), at: at(10))
        try state.apply(.archive(id, true), at: at(13))
        #expect(state.archiveGaps?[id] == [gap(5, 10), gap(13, nil)])
        let data = try JSONEncoder().encode(state)
        #expect(try ArchiveJSON.decode(FoundationState.self, from: data) == state)
        for broken in [[], [gap(5, 10)], [gap(5, nil), gap(10, nil)], [gap(10, 11), gap(9, nil)],
                       [gap(5, 3), gap(10, nil)], [gap(nil, nil)]] {
            var draft = state
            draft.archiveGaps = [id: broken]
            #expect(throws: StoreFailure.invalid) { try draft.validate() }
        }
        var foreign = state
        foreign.archiveGaps = [UUID(): [gap(5, nil)]]
        #expect(throws: StoreFailure.invalid) { try foreign.validate() }
    }
}
