import Foundation
import Testing
@testable import Worktact

struct PlanSummaryTests {
    private let profile = UUID()

    private func day(_ year: Int, _ month: Int, _ day: Int) throws -> LocalDay {
        try #require(LocalDay(year: year, month: month, day: day))
    }

    private func span(_ start: Double, _ end: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: Date(timeIntervalSinceReferenceDate: start),
                                  end: Date(timeIntervalSinceReferenceDate: end)))
    }

    private func item(_ interval: WorkInterval, id: OccurrenceKey? = nil) -> PlannedPeriod {
        PlannedPeriod(id: id ?? OccurrenceKey(profile: profile, origin: .extra(UUID())),
                      title: "Example", colorRGB: 0, span: interval, zone: "UTC",
                      typeVersion: nil, source: .extra, repeatedStart: nil, repeatedEnd: nil)
    }

    private func window(_ items: [PlannedPeriod]) -> PlanWindow {
        PlanWindow(periods: items, absences: [:], warnings: [])
    }

    @Test func unionPerProfileCountsStartsAndReportsCrossProfileConflicts() throws {
        let range = try span(0, 30)
        let incoming = try item(span(-5, 10))
        let overlap = try item(span(5, 17))
        let adjacent = try item(span(17, 35))
        let other = try item(span(12, 16), id: OccurrenceKey(profile: UUID(), origin: .extra(UUID())))
        let excluded = try [item(span(-10, 0)), item(span(30, 36))]
        let input = window([other, adjacent, incoming, overlap, incoming] + excluded)
        let summary = try input.summary(in: range)
        #expect(summary.count == 4)
        #expect(summary.starts == 3)
        #expect(summary.seconds == 34)
        #expect(summary.conflictIDs == [incoming.id, overlap.id, other.id])
    }

    @Test func overlappingPagesRetryOutOfOrderAndClipToCoverage() throws {
        let range = try span(0, 30)
        let spanning = try item(span(-2, 26))
        let last = try item(span(26, 32))
        let ignored = try item(span(0, 4))
        let early = try span(-5, 12)
        let late = try span(10, 40)
        var pages = PlanSummaryAccumulator(in: range)
        try pages.append(window([spanning, last, ignored]), covering: late)
        try pages.append(window([spanning, last]), covering: late)
        #expect(throws: PlanError.invalidRange) { try pages.summary() }
        try pages.append(window([spanning]), covering: early)
        let total = try pages.summary()
        let single = try window([spanning, last]).summary(in: range)
        #expect(total == single)
        #expect(total.count == 2)
        #expect(total.starts == 1)
        #expect(total.seconds == 30)
        #expect(total.conflictIDs.isEmpty)
    }

    @Test func gapsAndInconsistentOccurrencesCannotMasqueradeAsCompletePages() throws {
        let range = try span(0, 30)
        let first = try item(span(0, 20))
        let edited = try item(span(0, 21), id: first.id)
        let bad = window([first, edited])
        #expect(throws: PlanError.duplicate) { try bad.summary(in: range) }
        var pages = PlanSummaryAccumulator(in: range)
        try pages.append(window([first]), covering: span(0, 10))
        try pages.append(window([]), covering: span(20, 30))
        #expect(throws: PlanError.duplicate) {
            try pages.append(window([edited]), covering: span(10, 20))
        }
        #expect(throws: PlanError.invalidRange) { try pages.summary() }
        #expect(throws: PlanError.invalidRange) {
            try pages.append(window([]), covering: span(30, 40))
        }
        try pages.append(window([first]), covering: span(10, 20))
        let result = try pages.summary()
        #expect(result.starts == 1)
        #expect(result.seconds == 20)
    }

    @Test func resolverPagesAndCalendarAgreeOnOneMultiDayOccurrence() throws {
        let start = try day(2024, 2, 28)
        let leap = try day(2024, 2, 29)
        let finish = try day(2024, 3, 1)
        let calendar = WorkCalendar(timeZone: .gmt)
        let first = try calendar.dayInterval(on: start)
        let middle = try calendar.dayInterval(on: leap)
        let last = try calendar.dayInterval(on: finish)
        let range = try #require(WorkInterval(start: first.start, end: last.end))
        let evening = try #require(WallTime(hour: 20))
        let morning = try #require(WallTime(hour: 8))
        let period = WallPeriod(id: UUID(), start: evening, end: morning, endDayOffset: 2)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "Example",
                                     colorRGB: 0, periods: [period])
        let slot = DaySlot(id: UUID(), type: type)
        let rule = PlanVersion(id: UUID(), effective: start, pattern: .manual([start: [slot]]))
        let resolver = PlanResolver(profile: profile, zone: "UTC", versions: [rule], changes: [])
        let complete = try resolver.resolve(in: range)
        let shift = try #require(complete.periods.first)
        var pages = PlanSummaryAccumulator(in: range)
        for page in [first, middle, last] {
            try pages.append(resolver.resolve(in: page), covering: page)
        }
        let combined = try pages.summary()
        let resolved = try complete.summary(in: range)
        #expect(combined == resolved)
        #expect(combined.count == 1)
        #expect(combined.starts == 1)
        #expect(combined.seconds == 36 * 3600)

        let february = try complete.month(containing: start, zone: "UTC")
        let march = try complete.month(containing: finish, zone: "UTC")
        #expect(february.count == 29)
        #expect(march.count == 31)
        let opening = try #require(february.first { $0.id == start })
        let fullDay = try #require(february.last)
        let closing = try #require(march.first)
        #expect(opening.continuationIDs.isEmpty)
        #expect(opening.continuesAfterIDs == [shift.id])
        #expect(fullDay.continuationIDs == [shift.id])
        #expect(fullDay.continuesAfterIDs == [shift.id])
        #expect(closing.continuationIDs == [shift.id])
        #expect(closing.continuesAfterIDs.isEmpty)
        #expect(closing.periods == [shift])
        #expect(closing.summary.starts == 0)
        #expect(closing.summary.count == 1)
        #expect(closing.summary.seconds == 8 * 3600)
        #expect((february + march).reduce(0) { $0 + $1.summary.seconds } == combined.seconds)
    }

    @Test func displayZoneChangesTheDayAndTieOrderIsStable() throws {
        let date = try day(2000, 12, 31)
        let a = try item(span(0, 100))
        let b = try item(span(0, 120))
        let input = window([a, b, b])
        let west = try input.month(containing: date, zone: "America/Los_Angeles")
        let east = try input.month(containing: date, zone: "Asia/Tokyo")
        let shown = try #require(west.last)
        #expect(shown.periods.map(\.id.storageKey) == [a.id.storageKey, b.id.storageKey].sorted())
        #expect(shown.summary.conflictIDs == [a.id, b.id])
        #expect(east.allSatisfy { $0.summary == .empty })
        #expect(throws: PlanError.unknownZone) { try input.month(containing: date, zone: "Unknown/Zone") }
        let changed = try item(span(0, 101), id: a.id)
        #expect(throws: PlanError.duplicate) {
            try window([a, changed]).month(containing: date, zone: "America/Los_Angeles")
        }
    }

    @Test func daylightSavingChangesElapsedTimeInBothDirections() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let calendar = WorkCalendar(timeZone: zone)
        for (date, hours) in try [(day(2024, 3, 10), 23.0), (day(2024, 11, 3), 25.0)] {
            let shift = try item(calendar.dayInterval(on: date))
            let month = try window([shift]).month(containing: date, zone: zone.identifier)
            let selected = try #require(month.first { $0.id == date })
            #expect(selected.summary.seconds == hours * 3600)
            #expect(selected.summary.starts == 1)
            #expect(selected.continuesAfterIDs.isEmpty)
            #expect(month.filter { !$0.periods.isEmpty }.count == 1)
        }
    }

    @Test func skippedCivilDateKeepsItsCellAndNoTime() throws {
        let zone = try #require(TimeZone(identifier: "Pacific/Apia"))
        let calendar = WorkCalendar(timeZone: zone)
        let before = try calendar.dayInterval(on: day(2011, 12, 29))
        let skipped = try day(2011, 12, 30)
        let after = try calendar.dayInterval(on: day(2011, 12, 31))
        let interval = try #require(WorkInterval(start: before.start, end: after.end))
        let shift = item(interval)
        let month = try window([shift]).month(containing: skipped, zone: zone.identifier)
        #expect(month.count == 31)
        #expect(month.filter(\.isSkipped).map(\.id) == [skipped])
        let missing = try #require(month.first { $0.id == skipped })
        #expect(missing.periods.isEmpty)
        #expect(missing.summary == .empty)
        #expect(month.reduce(0) { $0 + $1.summary.seconds } == 48 * 3600)
        #expect(month.last?.continuationIDs == [shift.id])
    }
}
