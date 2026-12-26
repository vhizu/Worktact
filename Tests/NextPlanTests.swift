import Foundation
import Testing
@testable import Worktact

struct NextPlanTests {
    @Test func upcomingListExcludesContinuationsOtherProfilesAndSkippedStarts() throws {
        let month = try CalendarSlice.month(of: Date(timeIntervalSinceReferenceDate: 0), in: "UTC")
        let owner = UUID()
        func row(_ profile: UUID, _ start: Double) throws -> PlannedPeriod {
            let instant = month.start.addingTimeInterval(start)
            let span = try #require(WorkInterval(start: instant, end: instant.addingTimeInterval(7200)))
            return PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), title: "A",
                                 colorRGB: 1, span: span, zone: "UTC", typeVersion: nil, source: .extra,
                                 repeatedStart: nil, repeatedEnd: nil)
        }
        let rows = try [row(owner,-1), row(owner,100), row(UUID(),200), row(owner,300), row(owner,400)]
        let skip = try ActualShift(id: UUID(), profile: owner, zone: "UTC", planned: rows[3], source: .manual,
                                   phase: .skipped, policy: BreakPolicy(kinds: []), now: month.start)
        let plan = PlanWindow(periods: rows, absences: [:], warnings: [])
        let page = TrackingPage(range: month, plan: plan, shifts: [skip], exceptions: [], conflicts: [],
                                factConflicts: [], asOf: month.start.addingTimeInterval(200))
        let slice = try CalendarSlice(page: page, ids: [owner], zone: "UTC")
        #expect(slice.starts(upcomingFrom: page.asOf) == [rows[4]])
        #expect(slice.starts(upcomingFrom: nil) == [rows[1],rows[3],rows[4]])
        #expect(slice.days.first?.continuationIDs.contains(rows[0].id) == true)
        let all = try CalendarSlice(page: page, ids: [owner,rows[2].id.profile], zone: "UTC")
        #expect(all.starts(upcomingFrom: page.asOf) == [rows[2],rows[4]])
    }

    @Test func jumpToSparseFutureRuleAndIgnoreAlreadyLinkedWork() throws {
        let calendar = WorkCalendar(timeZone: .gmt)
        let start = try #require(LocalDay(year: 2027, month: 1, day: 1))
        let distant = try #require(start.adding(days: 3000))
        let second = try #require(distant.adding(days: 20))
        let wall = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 9)),
                                  end: #require(WallTime(hour: 11)), endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "Example", colorRGB: 3, periods: [wall])
        let slot = DaySlot(id: UUID(), type: type)
        let off = PlanVersion(id: UUID(), effective: start, pattern: .cycle(anchor: start, days: [[]]))
        let manual = PlanVersion(id: UUID(), effective: distant, pattern: .manual([distant:[slot],second:[slot]]))
        let profile = UUID()
        let id = OccurrenceKey(profile: profile, origin: .extra(UUID()))
        let extra = try PlanChange(id: id, reason: "Extra",
                                   operation: .extra("Added", 3, calendar.dayInterval(on: second)))
        let resolver = PlanResolver(profile: profile, zone: "UTC", versions: [manual,off], changes: [extra])
        let now = try calendar.dayInterval(on: start).start
        let initial = try resolver.firstStart(onOrAfter: now, excluding: { _ in false })
        let first = try #require(initial)
        #expect(calendar.localDay(containing: first.span.start) == distant)
        let next = try resolver.firstStart(onOrAfter: first.span.start, excluding: { $0 == first.id })
        #expect(next?.id == id)
        let last = try resolver.firstStart(onOrAfter: next?.span.start ?? now, excluding: { $0 == id })
        #expect(last?.source == .rule)
        let empty = try resolver.firstStart(onOrAfter: now, excluding: { _ in true })
        #expect(empty == nil)
    }
}
