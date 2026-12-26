import Foundation
import Testing
@testable import Worktact

struct TimeTests {
    private let utc = WorkCalendar(timeZone: .gmt)

    @Test func civilDistanceAcrossLeapAndDST() throws {
        let first = try day(2024, 2, 26)
        let last = try day(2024, 3, 31)
        #expect(first.distance(to: last) == 34)
        #expect(last.distance(to: first) == -34)
        #expect(first.isoWeekday == 1)
        #expect(last.isoWeekday == 7)
    }

    @Test func decodingRevalidatesTimeValues() throws {
        let decoder = JSONDecoder()
        let valid = try day(2024, 2, 29)
        let data = try JSONEncoder().encode(valid)
        let restored = try decoder.decode(LocalDay.self, from: data)
        #expect(restored == valid)
        #expect(throws: DecodingError.self) {
            try decoder.decode(LocalDay.self, from: Data(#"{"year":2023,"month":2,"day":29}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(WallTime.self, from: Data(#"{"hour":24,"minute":0,"second":0}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try decoder.decode(WorkInterval.self, from: Data(#"{"start":20,"end":5}"#.utf8))
        }
    }

    private func day(_ year: Int, _ month: Int, _ day: Int) throws -> LocalDay {
        try #require(LocalDay(year: year, month: month, day: day))
    }

    private func time(_ hour: Int, _ minute: Int = 0) throws -> WallTime {
        try #require(WallTime(hour: hour, minute: minute))
    }

    private func zone(_ identifier: String) throws -> WorkCalendar {
        let zone = try #require(TimeZone(identifier: identifier))
        return WorkCalendar(timeZone: zone)
    }

    private func interval(_ start: TimeInterval, _ end: TimeInterval) throws -> WorkInterval {
        try #require(WorkInterval(
            start: Date(timeIntervalSinceReferenceDate: start),
            end: Date(timeIntervalSinceReferenceDate: end)
        ))
    }

    @Test func invalidCivilInputsDoNotNormalize() {
        #expect(LocalDay(year: 2023, month: 2, day: 29) == nil)
        #expect(LocalDay(year: 2100, month: 2, day: 29) == nil)
        #expect(LocalDay(year: 2024, month: 4, day: 31) == nil)
        #expect(WallTime(hour: 24) == nil)
        #expect(WallTime(hour: 23, minute: 60) == nil)
        #expect(WallTime(hour: -1) == nil)
        #expect(WallTime(hour: 0, minute: 0, second: 60) == nil)
    }

    @Test func halfHourTransitionPreservesRepeatedTimeAndRejectsGap() throws {
        let clock = try zone("Australia/Lord_Howe")
        let fall = try day(2024, 4, 7)
        let repeated = try clock.resolve(time(1, 45), on: fall)
        let earlier = try utc.resolve(time(14, 45), on: day(2024, 4, 6)).date
        #expect(repeated.date == earlier)
        #expect(repeated.secondOccurrence == earlier.addingTimeInterval(1800))
        let spring = try day(2024, 10, 6)
        let missing = try time(2, 15)
        #expect(throws: WorkCalendar.ResolutionError.nonexistentTime(spring, missing)) {
            try clock.resolve(missing, on: spring)
        }
        #expect(try clock.resolve(time(2, 30), on: spring).secondOccurrence == nil)
    }

    @Test func leapDayIsASeparateCalendarDay() throws {
        let before = try day(2024, 2, 28)
        let leap = try day(2024, 2, 29)
        let after = try day(2024, 3, 1)
        #expect(before.adding(days: 1) == leap)
        #expect(before.adding(days: 2) == after)
        #expect(after.adding(days: -1) == leap)
        #expect(before < leap && leap < after)
        #expect(before.adding(days: .max) == nil)
    }

    @Test func invalidIntervalsAreRejected() {
        let instant = Date(timeIntervalSinceReferenceDate: 0)
        #expect(WorkInterval(start: instant, end: instant) == nil)
        #expect(WorkInterval(start: instant, end: instant.addingTimeInterval(-1)) == nil)
        #expect(WorkInterval(start: instant, end: Date(timeIntervalSinceReferenceDate: .infinity)) == nil)
    }

    @Test func adjacentIntervalsShareNoElapsedTime() throws {
        let first = try interval(0, 5.5)
        let second = try interval(5.5, 10)
        #expect(first.seconds == 5.5)
        #expect(first.contains(first.start))
        #expect(!first.contains(second.start))
        #expect(!first.overlaps(second))
        #expect(first.intersection(second) == nil)
        #expect(first.subtracting(second) == [first])
    }

    @Test func subtractingClipsBothEdgesAndPreservesOrder() throws {
        let whole = try interval(0, 10)
        let early = try interval(0, 3)
        let late = try interval(7, 10)
        let middle = try interval(3, 7)
        let left = try interval(-5, 7)
        let right = try interval(3, 15)
        #expect(whole.overlaps(middle))
        #expect(left.intersection(right) == middle)
        #expect(whole.subtracting(middle) == [early, late])
        #expect(whole.subtracting(left) == [late])
        #expect(whole.subtracting(right) == [early])
        #expect(whole.subtracting(whole).isEmpty)
    }

    @Test func overnightShiftIsCountedOnceAcrossYearBoundary() throws {
        let december = try day(2024, 12, 31)
        let january = try day(2025, 1, 1)
        let night = try utc.interval(on: december, start: time(20), end: time(8), endDayOffset: 1).interval
        let firstDay = try utc.dayInterval(on: december)
        let nextDay = try utc.dayInterval(on: january)
        #expect(night.seconds == 12 * 3600)
        let firstPart = try #require(night.intersection(firstDay))
        let nextPart = try #require(night.intersection(nextDay))
        #expect(firstPart.seconds == 4.0 * 3600)
        #expect(nextPart.seconds == 8.0 * 3600)
        #expect(firstPart.seconds + nextPart.seconds == night.seconds)
        #expect(!firstDay.overlaps(nextDay))
    }

    @Test func endDayMustBeExplicitAndCanSpanMultipleDays() throws {
        let start = try day(2024, 2, 28)
        let midnight = try time(0)
        let morning = try time(8)
        let evening = try time(20)
        let full = try utc.interval(on: start, start: midnight, end: midnight, endDayOffset: 1)
        let extended = try utc.interval(on: start, start: evening, end: morning, endDayOffset: 2)
        #expect(full.interval.seconds == 24 * 3600)
        #expect(extended.interval.seconds == 36 * 3600)
        #expect(throws: WorkCalendar.ResolutionError.invalidInterval) {
            try utc.interval(on: start, start: evening, end: morning, endDayOffset: 0)
        }
        #expect(throws: WorkCalendar.ResolutionError.invalidDayOffset) {
            try utc.interval(on: start, start: morning, end: evening, endDayOffset: -1)
        }
    }

    @Test func splitShiftExcludesGap() throws {
        let date = try day(2024, 5, 10)
        let morning = try utc.interval(on: date, start: time(8), end: time(12), endDayOffset: 0).interval
        let evening = try utc.interval(on: date, start: time(16), end: time(20), endDayOffset: 0).interval
        #expect(!morning.overlaps(evening))
        #expect(morning.seconds + evening.seconds == 8 * 3600)
    }

    @Test func springGapIsRejectedAndNightLosesOneHour() throws {
        let calendar = try zone("America/New_York")
        let before = try day(2024, 3, 9)
        let transition = try day(2024, 3, 10)
        let missing = try time(2, 30)
        #expect(throws: WorkCalendar.ResolutionError.nonexistentTime(transition, missing)) {
            try calendar.resolve(missing, on: transition)
        }
        let bounds = try calendar.dayInterval(on: transition)
        let night = try calendar.interval(on: before, start: time(20), end: time(8), endDayOffset: 1)
        #expect(bounds.seconds == 23 * 3600)
        #expect(night.interval.seconds == 11 * 3600)
        #expect(night.secondStart == nil)
        #expect(night.secondEnd == nil)
    }

    @Test func autumnFoldRetainsBothInstantsAndNightGainsOneHour() throws {
        let calendar = try zone("America/New_York")
        let before = try day(2024, 11, 2)
        let transition = try day(2024, 11, 3)
        let bounds = try calendar.dayInterval(on: transition)
        let night = try calendar.interval(on: before, start: time(20), end: time(8), endDayOffset: 1)
        let part = try calendar.interval(on: before, start: time(20), end: time(1, 30), endDayOffset: 1)
        #expect(bounds.seconds == 25 * 3600)
        #expect(night.interval.seconds == 13 * 3600)
        #expect(part.interval.end == Date(timeIntervalSince1970: 1_730_611_800))
        #expect(part.secondEnd == Date(timeIntervalSince1970: 1_730_615_400))
    }

    @Test func skippedCivilDateIsNotMovedToTheFollowingDay() throws {
        let calendar = try zone("Pacific/Apia")
        let skipped = try day(2011, 12, 30)
        #expect(throws: WorkCalendar.ResolutionError.nonexistentDay(skipped)) {
            try calendar.dayInterval(on: skipped)
        }
    }

    @Test func halfHourTransitionPreservesRealDuration() throws {
        let calendar = try zone("Australia/Lord_Howe")
        let transition = try day(2024, 10, 6)
        let bounds = try calendar.dayInterval(on: transition)
        let missing = try time(2, 15)
        #expect(bounds.seconds == 1_410 * 60)
        #expect(throws: WorkCalendar.ResolutionError.nonexistentTime(transition, missing)) {
            try calendar.resolve(missing, on: transition)
        }
    }

    @Test func localDayDependsOnWorkZoneForOneInjectedInstant() throws {
        struct FixedClock: WorkClock {
            func now() -> Date { Date(timeIntervalSince1970: 0) }
        }
        let clock: any WorkClock = FixedClock()
        let west = try zone("America/Los_Angeles")
        let east = try zone("Asia/Tokyo")
        let previousDay = try day(1969, 12, 31)
        let nextDay = try day(1970, 1, 1)
        #expect(west.localDay(containing: clock.now()) == previousDay)
        #expect(east.localDay(containing: clock.now()) == nextDay)
    }
}
