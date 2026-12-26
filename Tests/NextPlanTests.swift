import Foundation
import Testing
@testable import Worktact

struct NextPlanTests {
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
