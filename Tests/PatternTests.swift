import Foundation
import Testing
@testable import Worktact

struct PatternTests {
    typealias Pattern = CalendarPattern<Int>

    @Test(arguments: [
        [1,1,0,0], [1,1,1,0,0,0], [1,1,0,2,2,0,0,0], [2,0,1,0,1], [1]
    ])
    func arbitraryCyclesBothSidesOfLeapAnchor(_ days: [Int]) throws {
        let anchor = try #require(LocalDay(year: 2024, month: 2, day: 29))
        let rule = Pattern.cycle(anchor: anchor, days: days)
        let start = try #require(anchor.adding(days: -days.count))
        let end = try #require(anchor.adding(days: 2 * days.count))
        var collected: [Int] = []
        try rule.forEachDay(in: start..<end) { _, value in
            collected.append(try #require(value))
            return true
        }
        #expect(collected == days + days + days)
    }

    @Test func fixedWeekAcrossNewYear() throws {
        let monday = try #require(LocalDay(year: 2024, month: 12, day: 30))
        let end = try #require(monday.adding(days: 14))
        let week = [1,1,0,1,1,2,0]
        let plan = Pattern.weekly(mondayFirst: week)
        var collected: [Int] = []
        try plan.forEachDay(in: monday..<end) { _, value in
            collected.append(try #require(value))
            return true
        }
        #expect(collected == week + week)
    }

    @Test func noImplicitRepetitionAndNoEagerExpansion() throws {
        let date = try #require(LocalDay(year: 2026, month: 1, day: 1))
        let end = try #require(date.adding(days: 200_000))
        let rule = Pattern.manual([date: 2])
        let stored = try JSONEncoder().encode(rule)
        let decoded = try JSONDecoder().decode(Pattern.self, from: stored)
        #expect(decoded == rule)
        var collected: [Int?] = []
        try decoded.forEachDay(in: date..<end) { _, value in
            collected.append(value)
            return collected.count < 3
        }
        #expect(collected == [2, nil, nil])
    }

    @Test func rejectMissingDaysBeforeIndexing() throws {
        let anchor = try #require(LocalDay(year: 2024, month: 2, day: 29))
        #expect(throws: Pattern.PatternError.emptyCycle) {
            try Pattern.cycle(anchor: anchor, days: []).value(on: anchor)
        }
        #expect(throws: Pattern.PatternError.incompleteWeek) {
            try Pattern.weekly(mondayFirst: [1,2]).value(on: anchor)
        }
    }
}
