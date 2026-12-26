import Foundation
import Testing
@testable import Worktact

struct PeriodReportTests {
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
