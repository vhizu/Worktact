import Foundation
import Testing
@testable import Worktact

struct PayCalendarDraftTests {
    private func day(_ year: Int, _ month: Int, _ date: Int) throws -> LocalDay {
        try #require(LocalDay(year: year, month: month, day: date))
    }

    @Test func versionPreservesEveryInputAndUsesExistingCalendarForPreview() async throws {
        let first = PayDueRule(id: UUID(), label: "A", date: .relative(to: .first, days: 14), reminder: nil)
        let second = PayDueRule(id: UUID(), label: "B", date: .month(of: .last, offset: 1, day: 5),
                                 reminder: WallTime(hour: 9, minute: 15, second: 3))
        let old = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 31),
                                       payments: [first, second])
        var draft = PayCalendarDraft(zone: old.zone, source: old, credit: .beginning)
        let model = try draft.calendar()
        #expect(model.id != old.id)
        #expect(try draft.calendar() == model)
        let check = try PayCalendarSample(calendar: model, day: day(2024, 2, 1), credit: draft.credit)
        #expect(check.hasSameTerms(as: old, credit: .beginning))
        let preview = try await check.preview()
        #expect(preview.creditDate == preview.period.range.start)
        #expect(try preview.period.first == day(2024, 1, 31))
        #expect(try preview.period.last == day(2024, 2, 28))
        #expect(try preview.dates.map(\.due) == [day(2024, 2, 14), day(2024, 3, 5)])
        #expect(try preview.dates == model.dueDates(for: preview.period))
        draft.payments[1].wantsReminder = false
        let edited = try draft.calendar()
        #expect(edited.payments[1].reminder == nil && old.payments[1].reminder?.second == 3)
        let revised = try PayCalendarSample(calendar: edited, day: check.day, credit: draft.credit)
        #expect(!revised.hasSameTerms(as: old, credit: .beginning) && edited.payments[1].id == second.id)
    }

    @Test func startsEmptyAndRejectsUnsupportedOffsets() throws {
        var draft = PayCalendarDraft(zone: "UTC", source: nil)
        #expect(draft.kind == nil && draft.payments.isEmpty)
        #expect(throws: PayCalendarIssue.scheme) { try draft.calendar() }
        draft.kind = .monthly
        #expect(throws: PayCalendarIssue.startDay) { try draft.calendar() }
        draft.startDay = 1
        var due = PayDueDraft()
        #expect(throws: PayCalendarIssue.label) { try due.rule() }
        due.label = "A"
        #expect(throws: PayCalendarIssue.dueType) { try due.rule() }
        due.kind = .relative
        #expect(throws: PayCalendarIssue.edge) { try due.rule() }
        due.edge = .first
        for text in ["", "3.5", "3660001", "-3660001", "99999999999999999999999"] {
            due.dayOffset = text
            #expect(throws: PayCalendarIssue.dayOffset) { try due.rule() }
        }
        due.dayOffset = "-7"
        #expect(try due.rule().date == .relative(to: .first, days: -7))
        due.kind = .month
        due.monthOffset = "-119988"
        #expect(throws: PayCalendarIssue.monthOffset) { try due.rule() }
        due.monthOffset = "0"
        #expect(throws: PayCalendarIssue.dayInMonth) { try due.rule() }
        due.dayInMonth = 31
        due.wantsReminder = true
        #expect(throws: PayCalendarIssue.reminder) { try due.rule() }
        due.time = WallTime(hour: 10)
        draft.payments = [due, due]
        #expect(throws: PayPeriodCalendar.Problem.invalidPayment) { try draft.calendar() }
    }

    @Test func explicitCustomDatesAndFolds() async throws {
        var draft = PayCalendarDraft(zone: "Australia/Lord_Howe", source: nil)
        draft.kind = .custom
        draft.first = try day(2024, 4, 7)
        draft.last = try day(2024, 4, 6)
        #expect(throws: PayCalendarIssue.range) { try draft.calendar() }
        draft.last = draft.first
        let due = PayDueRule(id: UUID(), label: "P", date: .relative(to: .first, days: 0),
                             reminder: WallTime(hour: 1, minute: 45))
        draft.payments = [PayDueDraft(due)]
        let model = try draft.calendar()
        let sample = try PayCalendarSample(calendar: model, day: nil, credit: .end)
        let result = try await sample.preview()
        let event = try #require(result.dates.first)
        let instant = try #require(event.reminder)
        #expect(event.alternative == instant.addingTimeInterval(1800))
        #expect(PayCalendarDraft(zone: model.zone, source: model).first == draft.first)
    }

    @Test func periodicAndGap() async throws {
        var draft = PayCalendarDraft(zone: "America/New_York", source: nil)
        draft.kind = .repeatingDays
        draft.anchor = try day(2024, 3, 10)
        draft.length = "0"
        #expect(throws: PayCalendarIssue.length) { try draft.calendar() }
        draft.length = "14"
        let model = try draft.calendar()
        let sample = try PayCalendarSample(calendar: model, day: day(2024, 3, 16), credit: .end)
        let preview = try await sample.preview()
        #expect(try preview.period.last == day(2024, 3, 23))
        #expect(preview.period.range.seconds == 335 * 3600)
        #expect(PayCalendarDraft(zone: model.zone, source: model).length == "14")
        draft.payments = [PayDueDraft(.init(id: UUID(), label: "P", date: .relative(to: .first, days: 0),
                                             reminder: WallTime(hour: 2, minute: 30)))]
        let invalid = try PayCalendarSample(calendar: draft.calendar(), day: draft.anchor, credit: .end)
        await #expect(throws: WorkCalendar.ResolutionError.self) { try await invalid.preview() }
    }

    @Test func fullCreditRequiresChoiceAndChangingOnlyThePolicyCreatesNewTerms() async throws {
        let old = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        var draft = PayCalendarDraft(zone: old.zone, source: old)
        let date = try day(2024, 2, 10)
        #expect(throws: PayCalendarIssue.credit) {
            try PayCalendarSample(calendar: draft.calendar(), day: date, credit: draft.credit)
        }
        draft.credit = .end
        let change = try PayCalendarSample(calendar: draft.calendar(), day: date, credit: draft.credit)
        #expect(!change.hasSameTerms(as: old, credit: .beginning))
        #expect(change.hasSameTerms(as: old, credit: .end))
        let reviewed = try await change.preview()
        #expect(reviewed.creditDate == reviewed.period.range.end)
        #expect(try WorkCalendar(timeZone: .gmt).localDay(containing: reviewed.creditDate) == day(2024, 3, 1))
    }
}
