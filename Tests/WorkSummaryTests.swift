import Foundation
import Testing
@testable import Worktact

struct WorkSummaryTests {
    private let profile = UUID()
    private let rest = UUID()
    private var policy: BreakPolicy {
        BreakPolicy(kinds: [BreakKind(id: rest, name: "Sample", paid: true, countsTowardLimit: true)])
    }
    private func at(_ h: Double) -> Date { Date(timeIntervalSinceReferenceDate: 3600 * h) }
    private func span(_ a: Double, _ b: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: at(a), end: at(b)))
    }
    private func closed(_ a: Double, _ b: Double) throws -> ActualShift {
        try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                        phase: .finished(span(a,b)), policy: policy, now: at(b))
    }
    private func night() throws -> NightBand {
        let late = try #require(WallTime(hour: 22))
        let early = try #require(WallTime(hour: 6))
        return NightBand(start: late, end: early)
    }

    @Test func crossYearNightIsClippedAndPaidBreakIsStillRest() throws {
        var shift = try closed(-4,8)
        try shift.editRest(revision: 1, now: at(9)) { ledger, bounds in
            try ledger.add(id: UUID(), kind: rest, span: span(-0.5,0.5), in: bounds)
        }
        let planned = try PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), title: "Sample",
                                        colorRGB: 0, span: span(-3,7), zone: "UTC", typeVersion: nil,
                                        source: .extra, repeatedStart: nil, repeatedEnd: nil)
        func report(_ page: WorkInterval) throws -> WorkSummary {
            try WorkSummary(profile: profile, range: page,
                            plan: PlanWindow(periods: [planned], absences: [:], warnings: []),
                            shifts: [shift,shift], night: night(), now: at(10))
        }
        let total = try report(span(-24,24))
        #expect(total.elapsed == 12 * 3600)
        #expect(total.worked == 11.0 * 3600)
        #expect(total.nightWork == 7.0 * 3600)
        #expect(total.recordedBreaks == 3600)
        #expect(total.outsidePlan == 2.0 * 3600)
        #expect(total.shifts == 1 && total.starts == 1)
        let first = try report(span(-24,0))
        let second = try report(span(0,24))
        #expect(first.starts + second.starts == total.starts)
        #expect(second.starts == 0 && second.shifts == 1)
        #expect(first.recordedBreaks == 1800 && second.recordedBreaks == 1800)
        #expect(first.plan.seconds + second.plan.seconds == total.plan.seconds)
    }

    @Test func overlapCountsEachSecondOnceAndReportsAllConflictingShifts() throws {
        let left = try closed(8,12)
        let right = try closed(10,16)
        let adjacent = try closed(16,20)
        let totals = try WorkSummary(profile: profile, range: span(0,24),
                                     plan: PlanWindow(periods: [], absences: [:], warnings: []),
                                     shifts: [right, left, adjacent], night: nil, now: at(24))
        #expect(totals.worked == 12.0 * 3600)
        #expect(totals.nightWork == nil)
        #expect(totals.overlapping == [left.id,right.id])
    }

    @Test func forgottenBreakPreventsInventedTotals() throws {
        var item = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                                   phase: .working(start: at(8), deadline: at(20)), policy: policy, now: at(8))
        try item.editRest(revision: 1, now: at(14)) { ledger, bounds in
            try ledger.start(id: UUID(), kind: rest, in: bounds)
        }
        let summary = try WorkSummary(profile: profile, range: span(0,24),
                                      plan: PlanWindow(periods: [], absences: [:], warnings: []),
                                      shifts: [item], night: night(), now: at(24))
        #expect(summary.needsCorrection == [item.id])
        #expect(summary.worked == nil && summary.outsidePlan == nil && summary.nightWork == nil)
        #expect(summary.elapsed == 12 * 3600 && summary.recordedBreaks == 0)
    }

    @Test func repeatedClockLabelsCountEachRealSecondOnce() throws {
        let stJohns = try WorkCalendar(timeZone: #require(TimeZone(identifier: "America/St_Johns")))
        let anchor = try #require(ISO8601DateFormatter().date(from: "2009-11-01T02:30:00Z"))
        let band = try NightBand(start: #require(WallTime(hour: 0)), end: #require(WallTime(hour: 6)))
        for (length, expected) in [(59.0,59.0), (60,60), (3660,120)] {
            let page = try #require(WorkInterval(start: anchor, end: anchor.addingTimeInterval(length)))
            #expect(try band.periods(in: page, calendar: stJohns).seconds == expected)
        }
        let ny = try WorkCalendar(timeZone: #require(TimeZone(identifier: "America/New_York")))
        let date = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let narrow = try NightBand(start: #require(WallTime(hour: 1, minute: 15)),
                                   end: #require(WallTime(hour: 1, minute: 45)))
        let periods = try narrow.periods(in: ny.dayInterval(on: date), calendar: ny)
        #expect(periods.spans.count == 2 && periods.seconds == 3600)
    }

    @Test func nightBandRespectsClockChanges() throws {
        let tz = try #require(TimeZone(identifier: "America/New_York"))
        let calendar = WorkCalendar(timeZone: tz)
        for (month, day, hours) in [(3,9,7.0),(11,2,9.0)] {
            let date = try #require(LocalDay(year: 2024, month: month, day: day))
            let lower = try #require(WallTime(hour: 20))
            let upper = try #require(WallTime(hour: 8))
            let shift = try calendar.interval(on: date, start: lower, end: upper, endDayOffset: 1)
            let band = try night().periods(in: shift.interval, calendar: calendar)
            #expect(band.seconds == hours * 3600)
        }
    }

    @Test func unrelatedSkippedNightDoesNotInvalidateDaylightWork() throws {
        for (name,year,month,day,hour,minute) in [
            ("America/New_York",2024,3,10,2,30), ("Pacific/Apia",2011,12,31,6,0)
        ] {
            let zone = try #require(TimeZone(identifier: name))
            let calendar = WorkCalendar(timeZone: zone)
            let date = try #require(LocalDay(year: year, month: month, day: day))
            let start = try #require(WallTime(hour: 10))
            let end = try #require(WallTime(hour: 12))
            let lower = try #require(WallTime(hour: 22))
            let upper = try #require(WallTime(hour: hour, minute: minute))
            let work = try calendar.interval(on: date, start: start, end: end, endDayOffset: 0)
            let band = NightBand(start: lower, end: upper)
            let seconds = try band.periods(in: work.interval, calendar: calendar).seconds
            #expect(seconds == 0)
        }
    }
}
