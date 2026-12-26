import Foundation
import Testing
@testable import Worktact

struct WorkspaceReminderTests {
    private typealias Reminder = WorkspaceReminder
    private let profile = UUID()
    private let shift = UUID()
    private let target = UUID()
    private let ruleID = UUID()
    private let start = Date(timeIntervalSinceReferenceDate: 123.456)

    private func rule(_ timing: Reminder.Timing) -> Reminder.Rule {
        .init(id: ruleID, profile: profile, enabled: true, destination: .checklist(target), timing: timing)
    }

    private func work(_ end: Date?) -> Reminder.Shift {
        .init(profile: profile, id: shift, zone: "UTC", start: start, end: end)
    }

    @Test func periodicBudgetIsRelativeToTheOriginalShiftAndNotTheRefreshTime() throws {
        let repeatRule = rule(.every(seconds: 17 * 60))
        let end = start.addingTimeInterval(100_000)
        let before = try Reminder.project(repeatRule, shift: work(nil), now: start, until: end, capacity: 4)
        #expect(before.requests.map(\.fire) == [1, 2, 3, 4].map { start.addingTimeInterval(Double($0 * 1020)) })
        let second = try #require(before.requests.dropFirst().first)
        let after = try Reminder.project(repeatRule, shift: work(nil), now: second.fire, until: end, capacity: 2)
        #expect(after.requests == Array(before.requests.suffix(2)))
        #expect(after.requests.allSatisfy { $0.target == .checklist(target) })
        let limit = start.addingTimeInterval(4 * 1020)
        let clipped = try Reminder.project(repeatRule, shift: work(limit), now: start, until: end, capacity: 10)
        #expect(clipped.requests == Array(before.requests.prefix(3)))
        let near = try Reminder.project(rule(.every(seconds: 1)), shift: work(nil),
                                        now: start.addingTimeInterval(100_000_000), until: .distantFuture, capacity: 2)
        #expect(near.requests.map(\.fire) == [start.addingTimeInterval(100_000_001), start.addingTimeInterval(100_000_002)])
    }

    @Test func relativeRemindersRespectBoundsAndUnknownEnd() throws {
        let end = start.addingTimeInterval(3660)
        let now = start.addingTimeInterval(-1)
        func plan(_ timing: Reminder.Timing, _ until: Date = .distantFuture) throws -> [Date] {
            try Reminder.project(rule(timing), shift: work(end), now: now, until: until, capacity: 4).requests.map(\.fire)
        }
        #expect(try plan(.afterStart(seconds: 0)) == [start])
        #expect(try plan(.afterStart(seconds: 3660)).isEmpty)
        let fire = Date(timeIntervalSinceReferenceDate: 183.456)
        #expect(try plan(.beforeEnd(seconds: 3600)) == [fire])
        #expect(try plan(.afterStart(seconds: 60)) == [fire])
        #expect(try plan(.beforeEnd(seconds: 3661)).isEmpty)
        #expect(try plan(.beforeEnd(seconds: 0)) == [end])
        #expect(try plan(.beforeEnd(seconds: 0), end).isEmpty)
        let unknown = try Reminder.project(rule(.beforeEnd(seconds: 60)), shift: work(nil),
                                           now: now, until: end, capacity: 3)
        #expect(unknown.requests.isEmpty && unknown.warnings == [.missingEnd])
        for timing in [Reminder.Timing.every(seconds: 0), .afterStart(seconds: -1), .beforeEnd(seconds: -10)] {
            #expect(throws: ChecklistIssue.invalidSchedule) { try plan(timing) }
        }
    }

    @Test func fractionalBoundariesAreComparedBeforeAnyRounding() throws {
        func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
        func due(_ timing: Reminder.Timing, _ start: Double, _ end: Double, _ now: Double = 99) throws -> [Date] {
            let item = Reminder.Shift(profile: profile, id: shift, zone: "UTC", start: at(start), end: at(end))
            return try Reminder.project(rule(timing), shift: item, now: at(now), until: at(201), capacity: 3).requests.map(\.fire)
        }
        let time = try #require(WallTime(hour: 0, minute: 1, second: 40))
        #expect(try due(.daily(time), 100.0004, 200).isEmpty)
        #expect(try due(.beforeEnd(seconds: 100), 100.0004, 200).isEmpty)
        #expect(try due(.afterStart(seconds: 0), 100.0004, 200) == [at(100.0004)])
        #expect(try due(.beforeEnd(seconds: 0), 100.0004, 200.0006) == [at(200.0006)])
        #expect(try due(.every(seconds: 60), 100, 200, 159.9997) == [at(160)])
    }

    @Test func dailyAlarmIncludesAnInterveningDateAcrossMidnightRollback() throws {
        let anchor = try #require(ISO8601DateFormatter().date(from: "2009-11-01T02:30:00Z"))
        let from = anchor.addingTimeInterval(-10)
        let to = anchor.addingTimeInterval(80)
        let item = Reminder.Shift(profile: profile, id: shift, zone: "America/St_Johns", start: from, end: to)
        let midnight = try #require(WallTime(hour: 0))
        let batch = try Reminder.project(rule(.daily(midnight)), shift: item, now: from, until: to, capacity: 1)
        #expect(batch.requests.map(\.fire) == [anchor])
    }

    @Test func repeatedAndMissingHoursStayInTheWorkZone() throws {
        let zone = "America/New_York"
        let calendar = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        let time = try #require(WallTime(hour: 1, minute: 30))
        let day = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let fold = try calendar.resolve(time, on: day)
        let second = try #require(fold.secondOccurrence)
        let end = second.addingTimeInterval(7200)
        func due(_ from: Date, _ now: Date) throws -> Reminder.Batch {
            let work = Reminder.Shift(profile: profile, id: shift, zone: zone, start: from, end: end)
            return try Reminder.project(rule(.daily(time)), shift: work, now: now, until: end, capacity: 2)
        }
        let early = fold.date.addingTimeInterval(-3600)
        let late = fold.date.addingTimeInterval(60)
        #expect(try due(early, early).requests.map(\.fire) == [fold.date])
        #expect(try due(early, late).requests.isEmpty)
        #expect(try due(early, late).warnings.isEmpty)
        #expect(try due(late, late).requests.map(\.fire) == [second])
        #expect(try due(late, late).warnings == [.repeated(day, chosen: second)])
        let spring = try #require(LocalDay(year: 2024, month: 3, day: 10))
        let range = try calendar.dayInterval(on: spring)
        let one = Reminder.Shift(profile: profile, id: shift, zone: zone, start: range.start, end: range.end)
        let gap = try #require(WallTime(hour: 2, minute: 15))
        let result = try Reminder.project(rule(.daily(gap)), shift: one, now: range.start, until: range.end, capacity: 3)
        #expect(result.requests.isEmpty && result.warnings == [.gap(spring)])
        let before = range.start.addingTimeInterval(-36000)
        let prior = Reminder.Shift(profile: profile, id: shift, zone: zone, start: before, end: range.end)
        let outside = try Reminder.project(rule(.daily(gap)), shift: prior, now: before, until: range.start, capacity: 3)
        #expect(outside.requests.isEmpty && outside.warnings.isEmpty)
    }

    @Test func reconciliationIsScopedAndRouteChangesReplaceTheSameIdentifier() throws {
        let end = start.addingTimeInterval(500)
        var active = rule(.afterStart(seconds: 240))
        func request(_ rule: Reminder.Rule) throws -> Reminder {
            let batch = try Reminder.project(rule, shift: work(end), now: start, until: end, capacity: 3)
            return try #require(batch.requests.first)
        }
        let first = try request(active)
        active.destination = .form(target)
        active.timing = .afterStart(seconds: 300)
        let second = try request(active)
        #expect(first.id == second.id && second.target == .form(target))
        let other = try request(.init(id: UUID(), profile: profile, enabled: true, destination: .form(target),
                                      timing: .afterStart(seconds: 300)))
        let change = try Reminder.Delta(scope: first.scope, pending: [first, other], desired: [second], allowed: true)
        #expect(change.replace == [second] && change.remove.isEmpty)
        let unchanged = try Reminder.Delta(scope: first.scope, pending: [second, other], desired: [second], allowed: true)
        #expect(unchanged.replace.isEmpty && unchanged.remove.isEmpty)
        let off = try Reminder.Delta(scope: first.scope, pending: [second, other], desired: [second], allowed: false)
        #expect(off.replace.isEmpty && off.remove == [second.id])
        #expect(throws: ChecklistIssue.wrongTarget) {
            try Reminder.Delta(scope: first.scope, pending: [], desired: [other], allowed: true)
        }
        #expect(throws: ChecklistIssue.duplicate) {
            try Reminder.Delta(scope: first.scope, pending: [], desired: [first, second], allowed: true)
        }
        let wrong = Reminder.Rule(id: ruleID, profile: UUID(), enabled: true, destination: .form(target),
                                  timing: .afterStart(seconds: 45))
        #expect(throws: ChecklistIssue.wrongTarget) { try request(wrong) }
    }
}
