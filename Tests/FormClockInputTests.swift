import Foundation
import Testing
@testable import Worktact

struct FormClockInputTests {
    @Test func civilInputUsesTheSuppliedZoneThenStaysStable() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let now = Date(timeIntervalSince1970: 13)
        let day = try #require(FormClockInput.seed(.date, now: now, zone: zone))
        let time = try #require(FormClockInput.seed(.time, now: now, zone: zone))
        #expect(day == .date(year: 1969, month: 12, day: 31))
        #expect(time == .time(hour: 19, minute: 0, second: 13))
        let editor = try #require(FormClockInput(time))
        #expect(editor.updating(editor.instant, seconds: 0) == .time(hour: 19, minute: 0, second: 0))
        #expect(editor.updating(editor.instant, seconds: 60) == nil)
        #expect(FormClockInput(.date(year: 1900, month: 2, day: 29)) == nil)
        #expect(FormClockInput(.date(year: 2000, month: 2, day: 29)) != nil)
    }

    @Test func bothDSTOccurrencesPreserveSecondsAndSourceZone() throws {
        let zone = "America/New_York"
        let first = FormValue.dateTime(unixSeconds: 1_730_611_819, zone: zone)
        let second = FormValue.dateTime(unixSeconds: 1_730_615_419, zone: zone)
        let earlier = try #require(FormClockInput(first))
        let later = try #require(FormClockInput(second))
        #expect(earlier.alternate == second)
        #expect(later.alternate == first)
        #expect(earlier.updating(earlier.instant) == first)
        #expect(earlier.updating(later.instant, seconds: 0) == .dateTime(unixSeconds: 1_730_615_400, zone: zone))
        #expect(earlier.zone.identifier == zone)
    }

    @Test func dateOnlyEditCannotMoveAMissingTimeForward() throws {
        let field = FormField(label: "X", kind: .dateTime)
        for (zone, month, day, minute) in [("America/New_York", 3, 10, 30), ("Europe/Berlin", 3, 31, 30),
                                          ("Australia/Lord_Howe", 10, 6, 15)] {
            let civil = try #require(LocalDay(year: 2024, month: month, day: day))
            let prior = try #require(civil.adding(days: -1))
            let wall = try #require(WallTime(hour: 2, minute: minute, second: 27))
            let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
            let actual = try clock.resolve(wall, on: prior).date
            let source = try #require(FormClockInput.seed(.dateTime, now: actual, zone: clock.timeZone))
            let editor = try #require(FormClockInput(source))
            let selected = try WorkCalendar(timeZone: .gmt).dayInterval(on: civil).start
            #expect(editor.replacing(.date, with: selected) == nil)
            let next = try #require(editor.replacing(.date, with: selected.addingTimeInterval(86400)))
            let changed = try #require(FormClockInput(next))
            #expect(clock.wallTime(at: changed.instant) == wall)
            var draft = FormInputDraft(preview: FormDraft(title: "A", fields: [field]), locale: .current)
            draft[field.id] = .invalidClock(previous: source)
            #expect(draft.issues[field.id] == .clock)
            #expect(throws: FormInputIssue.clock) { try draft.checkedAnswers() }
            draft[field.id].selection = source
            #expect(try draft.checkedAnswers().first?.value == source)
        }
    }

    @Test func historicalZoneWithOffsetSecondsRetainsTheDisplayedInstant() throws {
        let source = FormValue.dateTime(unixSeconds: -2_615_690_416, zone: "Europe/Berlin")
        let editor = try #require(FormClockInput(source))
        #expect(editor.supportsPicker)
        #expect(editor.replacing(.date, with: editor.face) == source)
        #expect(editor.replacing(.time, with: editor.face) == source)
    }

    @Test func rollbackThroughMidnightPreservesLaterOccurrenceOnPreviousDate() throws {
        let source = FormValue.dateTime(unixSeconds: 1_289_097_060, zone: "America/St_Johns")
        let editor = try #require(FormClockInput(source))
        #expect(editor.replacing(.date, with: editor.face) == source)
        #expect(editor.replacing(.time, with: editor.face) == source)
        let clock = WorkCalendar(timeZone: editor.zone)
        let day = try #require(clock.localDay(containing: editor.instant))
        let time = try #require(clock.wallTime(at: editor.instant))
        let resolved = try clock.resolve(time, on: day)
        #expect(resolved.date == editor.instant || resolved.secondOccurrence == editor.instant)
        if let first = editor.alternate, let original = FormClockInput(first), original.instant < editor.instant {
            #expect(resolved.date == original.instant)
            #expect(resolved.secondOccurrence == editor.instant)
        }
    }

    @Test func neutralPickersKeepFoldOffsetAndRejectNonGregorianDates() throws {
        #expect(FormClockInput(.date(year: 1500, month: 2, day: 29)) == nil)
        let lower = try #require(FormClockInput(.dateTime(unixSeconds: -62_135_596_800, zone: "UTC")))
        let upper = try #require(FormClockInput(.dateTime(unixSeconds: 253_402_300_799, zone: "GMT+1800")))
        #expect(!lower.supportsPicker && !upper.supportsPicker)
        #expect(FormClockInput.seed(.date, now: Date(timeIntervalSince1970: -70_000_000_000), zone: .gmt) == nil)
        for tick in [Int64(1_730_611_819), 1_730_615_419] {
            let source = FormValue.dateTime(unixSeconds: tick, zone: "America/New_York")
            let editor = try #require(FormClockInput(source))
            #expect(editor.replacing(.date, with: editor.face) == source)
            #expect(editor.replacing(.time, with: editor.face) == source)
        }
    }

    @Test func invalidOffsetsAndUnexpectedTimestampMagnitudesAreRejected() throws {
        #expect(FormClockInput(.dateTime(unixSeconds: .max, zone: "UTC")) == nil)
        #expect(FormClockInput(.dateTime(unixSeconds: 0, zone: "GMT+00:99")) == nil)
        let value = FormValue.dateTime(unixSeconds: 20, zone: "UTC")
        let editor = try #require(FormClockInput(value))
        #expect(editor.updating(editor.instant) == value)
        #expect(editor.alternate == nil)
    }
}
