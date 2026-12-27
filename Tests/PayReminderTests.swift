import Foundation
import Testing
@testable import Worktact

struct PayReminderTests {
    @Test func subhourGapWarningIsScopedToTheRealOffsetJump() throws {
        let samples = [("Australia/Lord_Howe", 2024, 10, 6, 2, 15, 2, 30),
                       ("Asia/Kathmandu", 1986, 1, 1, 0, 10, 0, 15)]
        for (zone, year, month, date, hour, minute, nextHour, nextMinute) in samples {
            let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
            let day = try #require(LocalDay(year: year, month: month, day: date))
            let missing = try #require(WallTime(hour: hour, minute: minute))
            let next = try #require(WallTime(hour: nextHour, minute: nextMinute))
            let jump = try clock.resolve(next, on: day).date
            let rule = rule(.relative(to: .first, days: 0), time: missing)
            let schedule = try period(.repeatingDays(anchor: day, length: 1), rules: [rule], zone: zone)
            let result = try PayReminder.project(schedule, profile: profile, now: jump.addingTimeInterval(-10),
                                                 until: jump.addingTimeInterval(10), capacity: 1)
            #expect(result.requests.isEmpty)
            #expect(result.warnings == [.gap(rule.id, day)])
        }
    }

    private let profile = UUID()
    private let utc = WorkCalendar(timeZone: .gmt)
    private let morning = WallTime(hour: 9)!

    private func day(_ month: Int, _ day: Int) -> LocalDay { LocalDay(year: 2024, month: month, day: day)! }

    private func period(_ scheme: PayPeriodCalendar.Scheme, rules: [PayDueRule],
                        zone: String = "UTC") throws -> PayPeriodCalendar {
        try .init(id: UUID(), zone: zone, scheme: scheme, payments: rules)
    }

    private func rule(_ due: PayDueRule.Due, time: WallTime? = nil) -> PayDueRule {
        .init(id: UUID(), label: "Private label", date: due, reminder: time)
    }

    @Test func previousPeriodCanPayInTheNextMonthWithNoDuplicateRequests() throws {
        let payday = rule(.month(of: .last, offset: 1, day: 31), time: morning)
        let silent = rule(.relative(to: .last, days: 1))
        let schedule = try period(.repeatingDays(anchor: day(1, 1), length: 7), rules: [payday, silent])
        let now = try utc.dayInterval(on: day(2, 1)).start
        let until = try utc.dayInterval(on: day(4, 1)).start
        let batch = try PayReminder.project(schedule, profile: profile, now: now, until: until, capacity: 10)
        #expect(batch.requests.map(\.due) == [day(2, 29), day(3, 31)])
        #expect(batch.requests.allSatisfy { $0.rule == payday.id && !$0.id.contains(payday.label) })
        let next = try PayReminder.project(schedule, profile: profile, now: now, until: until, capacity: 1)
        #expect(next.requests == Array(batch.requests.prefix(1)))
        let foreign = try PayReminder.project(schedule, profile: UUID(), now: now, until: until, capacity: 1)
        #expect(next.requests.first?.id != foreign.requests.first?.id)
        #expect(try PayReminder.project(schedule, profile: profile, now: batch.requests[0].fire,
                                        until: batch.requests[1].fire, capacity: 10).requests.isEmpty)
    }

    @Test func explicitPeriodSupportsEarlyAndLatePaymentsButNoRecurrence() throws {
        let early = rule(.relative(to: .first, days: -28), time: morning)
        let late = rule(.relative(to: .last, days: 45), time: morning)
        let other = rule(.month(of: .first, offset: -1, day: 2), time: morning)
        let schedule = try period(.custom(first: day(2, 1), last: day(2, 29)), rules: [late, early, other])
        let now = try utc.dayInterval(on: day(1, 1)).start
        let until = try utc.dayInterval(on: day(6, 1)).start
        let result = try PayReminder.project(schedule, profile: profile, now: now, until: until, capacity: 5)
        #expect(result.requests.map(\.due) == [day(1, 2), day(1, 4), day(4, 14)])
        #expect(result.requests.map(\.rule) == [other.id, early.id, late.id])
        #expect(try PayReminder.project(schedule, profile: profile, now: now, until: until, capacity: 0).requests.isEmpty)
    }

    @Test func clockGapDoesNotSuppressTheOtherPaymentAndFoldChoosesFirstOnly() throws {
        let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: "Europe/Berlin")))
        let unusual = WallTime(hour: 2, minute: 30)!
        let normal = rule(.relative(to: .first, days: 0), time: morning)
        let dst = rule(.relative(to: .first, days: 0), time: unusual)
        let schedule = try period(.repeatingDays(anchor: day(1, 1), length: 1),
                                  rules: [normal, dst], zone: clock.timeZone.identifier)
        func result(_ day: LocalDay) throws -> PayReminder.Batch {
            let window = try clock.dayInterval(on: day)
            return try PayReminder.project(schedule, profile: profile, now: window.start,
                                           until: window.end, capacity: 8)
        }
        let gap = try result(day(3, 31))
        #expect(gap.requests.map(\.rule) == [normal.id])
        #expect(gap.warnings == [.gap(dst.id, day(3, 31))])
        let evening = try clock.resolve(#require(WallTime(hour: 18)), on: day(3, 31)).date
        let quiet = try PayReminder.project(schedule, profile: profile, now: evening,
                                            until: evening.addingTimeInterval(300), capacity: 8)
        #expect(quiet.warnings.isEmpty && quiet.requests.isEmpty)
        let fall = day(10, 27)
        let first = try clock.resolve(unusual, on: fall)
        let fold = try result(fall)
        #expect(fold.requests.map(\.rule) == [dst.id, normal.id])
        #expect(fold.warnings == [.repeated(dst.id, fall, chosen: first.date)])
        #expect(fold.requests.first?.fire == first.date)
    }

    @Test func noReminderOriginatesOnSkippedCivilDay() throws {
        let zone = "Pacific/Apia"
        let calendar = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        let last = try #require(LocalDay(year: 2011, month: 12, day: 31))
        let interval = try calendar.dayInterval(on: last)
        let payment = rule(.relative(to: .first, days: 1), time: morning)
        let schedule = try period(.repeatingDays(anchor: last, length: 1), rules: [payment], zone: zone)
        let batch = try PayReminder.project(schedule, profile: profile, now: interval.start,
                                            until: interval.end, capacity: 5)
        #expect(batch.requests.isEmpty)
    }

    @Test func partiallyRepresentableSourceMonthKeepsBothValidRules() throws {
        let early = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let start = try utc.dayInterval(on: early).start
        let normal = rule(.relative(to: .first, days: 0), time: morning)
        let distant = rule(.month(of: .first, offset: 24_000, day: 31), time: morning)
        let schedule = try period(.monthly(startDay: 31), rules: [distant, normal])
        let batch = try PayReminder.project(schedule, profile: profile, now: start,
                                            until: start.addingTimeInterval(31 * 86400), capacity: 5)
        // January 1 of year 1 has no preceding month. January 31 still
        // begins a real period and both rules fall due in January 2001.
        let firstEdge = try #require(LocalDay(year: 1, month: 1, day: 31))
        let firstStart = try utc.dayInterval(on: firstEdge).start
        let earliest = try #require(try schedule.period(containing: firstStart))
        let payments = try schedule.dueDates(for: earliest)
        let expected = try #require(payments.first)
        #expect(expected.due == LocalDay(year: 2001, month: 1, day: 31))
        #expect(batch.requests.count == 2)
        #expect(Set(batch.requests.map(\.rule)) == [normal.id, distant.id])
        #expect(batch.requests.allSatisfy { $0.fire == expected.reminder })
        let impossible = try period(.monthly(startDay: 31), rules: [
            rule(.month(of: .first, offset: 24_001, day: 31), time: morning), normal
        ])
        let only = try PayReminder.project(impossible, profile: profile, now: start,
                                           until: start.addingTimeInterval(31 * 86400), capacity: 5)
        #expect(only.requests.map(\.rule) == [normal.id])
    }

    @Test func monthEndsAgreeWithTheAuthoritativePayPeriod() throws {
        let rule = rule(.relative(to: .last, days: 2), time: morning)
        let schedule = try period(.monthly(startDay: 31), rules: [rule])
        let start = try utc.dayInterval(on: day(2, 15)).start
        let end = try utc.dayInterval(on: day(4, 2)).start
        let batch = try PayReminder.project(schedule, profile: profile, now: start, until: end, capacity: 10)
        let dates = try [day(2, 20), day(3, 20)].map { date in
            let instant = try utc.dayInterval(on: date).start
            let period = try #require(try schedule.period(containing: instant))
            let occurrences = try schedule.dueDates(for: period)
            return try #require(occurrences.first?.due)
        }
        #expect(batch.requests.map(\.due) == dates)
        #expect(throws: PayPeriodCalendar.Problem.invalidDate) {
            try PayReminder.project(schedule, profile: profile, now: end, until: start, capacity: 8)
        }
    }
}
