import Foundation
import Testing
@testable import Worktact

struct PeriodReportTests {
    @Test func ruleSearchFindsMidnightEvenIfTheWindowStartsAndEndsInOctober() throws {
        let zone = "America/St_Johns"
        let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        let nov = try #require(LocalDay(year: 2009, month: 11, day: 1))
        let oct = try #require(nov.adding(days: -1))
        let start = try WorkCalendar(timeZone: .gmt).dayInterval(on: nov).start.addingTimeInterval(9000)
        let window = try #require(WorkInterval(start: start.addingTimeInterval(-1), end: start.addingTimeInterval(61)))
        let bounds = try clock.civilBounds(in: window)
        #expect(bounds == oct...nov)
        let after = try #require(WorkInterval(start: start, end: start.addingTimeInterval(3661)))
        #expect(try clock.civilBounds(in: after) == oct...nov)
        let wall = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 0)),
                                  end: #require(WallTime(hour: 1)), endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "N", colorRGB: 0, periods: [wall])
        let slot = DaySlot(id: UUID(), type: type)
        let rule = PlanVersion(id: UUID(), effective: nov, pattern: .manual([nov:[slot]]))
        let profile = UUID()
        let key = OccurrenceKey(profile: profile, origin: .extra(UUID()))
        let back = try #require(WorkInterval(start: start.addingTimeInterval(120), end: start.addingTimeInterval(180)))
        let extra = PlanChange(id: key, reason: "A", operation: .extra("A", 1, back))
        let source = PlanResolver(profile: profile, zone: zone, versions: [rule], changes: [extra])
        #expect(try source.resolve(in: window).periods.map(\.span.start) == [start])
        #expect(try source.firstStart(onOrAfter: window.start, excluding: { _ in false })?.span.start == start)
        #expect(try source.firstStart(onOrAfter: window.end, excluding: { _ in false })?.id == key)
    }

    @Test func midnightRollbackAssignsOnlyTheRepeatedMinutesToThePreviousMonth() throws {
        let zone = "America/St_Johns"
        let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        let oct = try #require(LocalDay(year: 2009, month: 10, day: 31))
        let nov = try #require(oct.adding(days: 1))
        let utc = WorkCalendar(timeZone: .gmt)
        let origin = try utc.dayInterval(on: nov).start
        // A one-minute November island is followed by 59 October minutes.
        let midnight = origin.addingTimeInterval(9000)
        let start = midnight.addingTimeInterval(900)
        let end = start.addingTimeInterval(1800)
        let profile = UUID()
        let span = try #require(WorkInterval(start: start, end: end))
        let actual = try ActualShift(id: UUID(), profile: profile, zone: zone, planned: nil, source: .manual,
                                     phase: .finished(span), policy: BreakPolicy(kinds: []), now: end)
        let planned = PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), title: "Test",
                                    colorRGB: 1, span: span, zone: zone, typeVersion: nil, source: .extra,
                                    repeatedStart: nil, repeatedEnd: nil)
        func page(_ range: WorkInterval) -> TrackingPage {
            let visible = span.overlaps(range)
            return TrackingPage(range: range, plan: PlanWindow(periods: visible ? [planned] : [], absences: [:], warnings: []),
                                shifts: visible ? [actual] : [], exceptions: [], conflicts: [], factConflicts: [], asOf: end)
        }
        let before = try clock.coverage(from: oct, through: oct)
        let after = try clock.coverage(from: nov, through: nov)
        for n in -60...180 {
            let instant = midnight.addingTimeInterval(Double(n * 60))
            #expect(before.contains(instant) == (clock.localDay(containing: instant) == oct))
            #expect(after.contains(instant) == (clock.localDay(containing: instant) == nov))
        }
        #expect(before.spans.count == 2 && after.spans.count == 2)
        let october = try PeriodReport.calculate(profile: profile, zone: zone, first: oct, last: oct, night: nil, page: page)
        let november = try PeriodReport.calculate(profile: profile, zone: zone, first: nov, last: nov, night: nil, page: page)
        #expect(october.worked == 1800 && october.actualStarts == 1 && october.plannedStarts == 1)
        #expect(november.worked == 0 && november.actualStarts == 0 && november.plannedStarts == 0)
        #expect(october.daysOff == 0 && november.daysOff == 1)
        for instant in [start, midnight] {
            let month = try CalendarSlice.month(of: instant, in: zone)
            #expect(month.contains(instant))
            let slice = try CalendarSlice(page: page(month), ids: [profile], zone: zone)
            let expected = instant == start ? 1 : 0
            #expect(slice.starts(upcomingFrom: nil).count == expected)
            #expect(slice.days.map(\.summary.starts).reduce(0, +) == expected)
            #expect(slice.days.flatMap { slice.facts(on: $0) }.count == expected)
        }
    }

    @Test func oneShiftAcrossAnIslandIsClippedTwiceButCountedOnce() throws {
        let zone = "America/St_Johns"
        let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        let day = try #require(LocalDay(year: 2009, month: 10, day: 31))
        let coverage = try clock.coverage(from: day, through: day)
        let range = try #require(coverage.envelope)
        let boundary = try #require(coverage.spans.first?.end)
        let span = try #require(WorkInterval(start: boundary.addingTimeInterval(-60), end: boundary.addingTimeInterval(120)))
        let id = UUID()
        let shift = try ActualShift(id: UUID(), profile: id, zone: zone, planned: nil, source: .manual,
                                    phase: .finished(span), policy: BreakPolicy(kinds: []), now: span.end)
        let summary = try WorkSummary(profile: id, range: range, plan: PlanWindow(periods: [], absences: [:], warnings: []),
                                      shifts: [shift], night: nil, now: span.end, coverage: coverage)
        #expect(summary.starts == 1 && summary.shifts == 1)
        #expect(summary.elapsed == 120 && summary.worked == 120 && summary.outsidePlan == 120)
        #expect(summary.overlapping.isEmpty)
    }

    @Test func splitOverPageEdgeDoesNotDoubleCountStartsOrAbsences() throws {
        let profile = UUID()
        let day = try #require(LocalDay(year: 2024, month: 2, day: 1))
        let last = try #require(day.adding(days: 60))
        let leap = try #require(day.adding(days: 28))
        let edge = try WorkCalendar(timeZone: .gmt).dayInterval(on: leap).start
        let span = try #require(WorkInterval(start: edge.addingTimeInterval(-14400), end: edge.addingTimeInterval(28800)))
        let actual = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                                     phase: .finished(span), policy: BreakPolicy(kinds: []), now: span.end)
        let key = OccurrenceKey(profile: profile, origin: .rule(version: UUID(), day: leap, slot: UUID(), period: UUID()))
        let next = PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), title: "Test",
                                 colorRGB: 3, span: span, zone: "UTC", typeVersion: nil, source: .extra,
                                 repeatedStart: nil, repeatedEnd: nil)
        let night = try NightBand(start: #require(WallTime(hour: 22)), end: #require(WallTime(hour: 6)))
        var pages = 0
        let result = try PeriodReport.calculate(profile: profile, zone: "UTC", first: day, last: last, night: night) { range in
            pages += 1
            let visible = span.overlaps(range)
            let plan = PlanWindow(periods: visible ? [next] : [], absences: [key:"Leave"], warnings: [])
            return TrackingPage(range: range, plan: plan, shifts: visible ? [actual] : [], exceptions: [],
                                conflicts: [], factConflicts: [], asOf: span.end)
        }
        #expect(pages == 3)
        #expect(result.plannedStarts == 1 && result.actualStarts == 1)
        #expect(result.daysOff == 59)
        #expect(result.absences == ["Leave":1])
        #expect(result.worked == 43200 && result.planned == 43200)
        #expect(result.nightWork == 28800)
        #expect(result.outsidePlan == 0)
    }

    @Test func invalidRangesAndChangingSnapshotsCannotProduceTotals() throws {
        let start = try #require(LocalDay(year: 2027, month: 1, day: 1))
        let end = try #require(start.adding(days: 30))
        #expect(throws: PlanError.invalidRange) {
            try PeriodReport.calculate(profile: UUID(), zone: "UTC", first: end, last: start, night: nil) { _ in
                throw StoreFailure.damaged
            }
        }
        #expect(throws: StoreFailure.stale) {
            try PeriodReport.calculate(profile: UUID(), zone: "UTC", first: start, last: end, night: nil) { page in
                TrackingPage(range: page, plan: PlanWindow(periods: [], absences: [:], warnings: []), shifts: [],
                             exceptions: [], conflicts: [], factConflicts: [], asOf: page.start)
            }
        }
    }
}
