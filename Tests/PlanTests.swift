import Foundation
import Testing
@testable import Worktact

struct PlanTests {
    @Test func everyOccupiedPositionMustHaveARepresentableFirstEnd() throws {
        let first = try date(2026,12,1)
        let anchor = try date(2026,12,2)
        let valid = try slot([period(7,8)])
        let invalid = try slot([period(7,8,3_660_000)])
        let days = [[valid]] + Array(repeating: [DaySlot](), count: 35) + [[invalid]]
        let version = PlanVersion(id: UUID(), effective: first, pattern: .cycle(anchor: first, days: days))
        #expect(throws: PlanError.invalidRange) { try version.largestOffset() }
        let last = try date(9999,12,31)
        let night = try slot([period(20,8,1)])
        let manual = PlanVersion(id: UUID(), effective: first, pattern: .manual([last:[night]]))
        #expect(throws: PlanError.invalidRange) { try manual.largestOffset() }
        let weekly = PlanVersion(id: UUID(), effective: last, pattern: .weekly(mondayFirst: Array(repeating: [night], count: 7)))
        #expect(throws: PlanError.invalidRange) { try weekly.largestOffset() }
        let futureAnchor = PlanVersion(id: UUID(), effective: first, pattern: .cycle(anchor: anchor, days: [[night],[]]))
        let offset = try futureAnchor.largestOffset()
        #expect(offset == 1)
    }

    private let profile = UUID()
    private let calendar = WorkCalendar(timeZone: .gmt)

    private func date(_ y: Int, _ m: Int, _ d: Int) throws -> LocalDay {
        try #require(LocalDay(year: y, month: m, day: d))
    }

    private func period(_ a: Int, _ b: Int, _ offset: Int = 0) throws -> WallPeriod {
        let start = try #require(WallTime(hour: a))
        let end = try #require(WallTime(hour: b))
        return WallPeriod(id: UUID(), start: start, end: end, endDayOffset: offset)
    }

    private func slot(_ periods: [WallPeriod]) -> DaySlot {
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "Example",
                                     colorRGB: 0x222222, periods: periods)
        return DaySlot(id: UUID(), type: type)
    }

    private func resolve(_ rules: [PlanVersion], _ window: WorkInterval, _ changes: [PlanChange] = []) throws -> PlanWindow {
        try PlanResolver(profile: profile, zone: "UTC", versions: rules, changes: changes).resolve(in: window)
    }

    @Test func nightRetainsItsVersionAndIdentityAcrossWindows() throws {
        let before = try date(2026,12,31)
        let after = try date(2027,1,1)
        let first = try slot([period(20,8,1)])
        let second = try slot([period(8,12), period(16,20)])
        let old = PlanVersion(id: UUID(), effective: before, pattern: .cycle(anchor: before, days: [[first]]))
        let new = PlanVersion(id: UUID(), effective: after, pattern: .cycle(anchor: after, days: [[second]]))
        let december = try resolve([new,old], calendar.dayInterval(on: before))
        let january = try resolve([old,new], calendar.dayInterval(on: after))
        #expect(december.periods.count == 1)
        try #require(january.periods.count == 3)
        #expect(december.periods.first == january.periods.first)
        #expect(january.periods[0].span.seconds == 12 * 3600)
        #expect(january.periods[0].typeVersion == first.type.versionID)
        #expect(january.periods[1].id != january.periods[2].id)
        #expect(january.periods.dropFirst().reduce(0) { $0 + $1.span.seconds } == 8 * 3600)
        let conflicts = try PlanWindow.conflicts(in: december.periods + january.periods)
        #expect(conflicts.isEmpty)
        let januaryConflicts = try PlanWindow.conflicts(in: january.periods)
        #expect(januaryConflicts.isEmpty)
        let boundary = january.periods[0].span.end
        #expect(january.active(at: boundary) == [january.periods[1]])
        #expect(january.next(after: boundary) == january.periods[2])
    }

    @Test func extraSurvivesOverrideAndVersionChange() throws {
        let day = try date(2024,2,29)
        let range = try calendar.dayInterval(on: day)
        let split = try slot([period(8,12), period(16,20)])
        let rule = PlanVersion(id: UUID(), effective: day, pattern: .manual([day: [split]]))
        let base = try resolve([rule], range)
        try #require(base.periods.count == 2)
        let first = base.periods[0]
        let later = base.periods[1]
        let leave = PlanChange(id: first.id, reason: "Leave", operation: .absence)
        let extra = PlanChange(id: OccurrenceKey(profile: profile, origin: .extra(UUID())), reason: "Extra",
                               operation: .extra("Extra", 1, first.span))
        let revised = try resolve([rule], range, [leave, extra])
        #expect(revised.absences[first.id] == "Leave")
        #expect(revised.periods.map(\.id) == [extra.id, later.id])
        let replacement = PlanChange(id: first.id, reason: "Change", operation: .replace("B", 2, later.span))
        let overlap = try resolve([rule], range, [replacement])
        let conflicts = try PlanWindow.conflicts(in: overlap.periods)
        #expect(conflicts == [first.id, later.id])
        #expect(throws: PlanError.duplicate) { try PlanWindow.conflicts(in: base.periods + overlap.periods) }
        let updated = PlanVersion(id: UUID(), effective: day, pattern: rule.pattern)
        let stale = try resolve([updated], range, [replacement])
        #expect(stale.periods.count == 2)
        #expect(stale.periods.allSatisfy { $0.source == .rule })
        #expect(stale.warnings == [.missingTarget(first.id)])
        let after = try resolve([], range, [leave, extra])
        #expect(after.periods.map(\.id) == [extra.id])
        #expect(after.warnings == [.missingTarget(first.id)])
        let restored = try resolve([rule], range)
        #expect(restored == base)
        #expect(throws: PlanError.duplicate) { try resolve([rule], range, [extra, extra]) }
    }

    @Test func crossProfileOverlapAndMultipleDayContinuation() throws {
        let start = try date(2024,2,28)
        let last = try date(2024,3,1)
        let night = try slot([period(20,8,2)])
        let rule = PlanVersion(id: UUID(), effective: start, pattern: .manual([start: [night]]))
        let range = try calendar.dayInterval(on: last)
        let a = try resolve([rule], range)
        let b = try PlanResolver(profile: UUID(), zone: "UTC", versions: [rule], changes: []).resolve(in: range)
        let entry = try #require(a.periods.first)
        #expect(entry.span.seconds == 36 * 3600)
        let conflicts = try PlanWindow.conflicts(in: a.periods + b.periods)
        #expect(conflicts.count == 2)
        let unrelated = try PlanWindow.conflicts(in: a.periods + b.periods, involving: UUID())
        #expect(unrelated.isEmpty)
        let relevant = try PlanWindow.conflicts(in: a.periods + b.periods, involving: profile)
        #expect(relevant == conflicts)
    }

    @Test func gapAndFoldAreExplicit() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = WorkCalendar(timeZone: zone)
        let spring = try date(2024,3,10)
        let autumn = try date(2024,11,3)
        let rows = try [spring: [slot([period(2,4)])], autumn: [slot([period(1,4)])]]
        let version = PlanVersion(id: UUID(), effective: spring, pattern: .manual(rows))
        let resolver = PlanResolver(profile: profile, zone: zone.identifier, versions: [version], changes: [])
        let gap = try resolver.resolve(in: clock.dayInterval(on: spring))
        #expect(gap.periods.isEmpty && gap.warnings.count == 1)
        let fold = try resolver.resolve(in: clock.dayInterval(on: autumn))
        let item = try #require(fold.periods.first)
        #expect(item.repeatedStart != nil)
        #expect(fold.warnings == [.repeatedTime(item.id)])
        #expect(item.span.seconds == 4 * 3600)
    }

    @Test func previousDayWarningAndAbsenceStayOutsideWindow() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = WorkCalendar(timeZone: zone)
        let gap = try date(2024,3,10)
        let next = try date(2024,3,11)
        let rows = try [gap: [slot([period(2,4), period(2,0,1), period(9,12)])], next: [slot([period(20,8,1)])]]
        let version = PlanVersion(id: UUID(), effective: gap, pattern: .manual(rows))
        let base = PlanResolver(profile: profile, zone: zone.identifier, versions: [version], changes: [])
        let previous = try base.resolve(in: clock.dayInterval(on: gap))
        #expect(previous.warnings.count == 2)
        let target = try #require(previous.periods.first)
        let cancel = PlanChange(id: target.id, reason: "Away", operation: .absence)
        let resolver = PlanResolver(profile: profile, zone: zone.identifier, versions: [version], changes: [cancel])
        let window = try resolver.resolve(in: clock.dayInterval(on: next))
        #expect(window.absences.isEmpty)
        #expect(window.warnings.isEmpty)
        #expect(window.periods.count == 1)
    }

    @Test func lookbackClipsAtBeginningOfCalendar() throws {
        let origin = try date(1,1,1)
        let rows = try [origin: [slot([period(20,8,1)])]]
        let version = PlanVersion(id: UUID(), effective: origin, pattern: .manual(rows))
        let resolved = try resolve([version], calendar.dayInterval(on: origin))
        #expect(resolved.periods.count == 1)
    }

    @Test func exclusiveMidnightExcludesFollowingDayAcrossZones() throws {
        let day = try date(2026,12,1)
        for name in ["UTC","America/New_York","Pacific/Apia"] {
            let zone = try #require(TimeZone(identifier: name))
            let clock = WorkCalendar(timeZone: zone)
            let range = try clock.dayInterval(on: day)
            let last = try clock.lastDay(in: range)
            #expect(last == day)
            let extended = try #require(WorkInterval(start: range.start, end: range.end.addingTimeInterval(0.01)))
            let following = try clock.lastDay(in: extended)
            #expect(following == day.adding(days: 1))
        }
    }
}
