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

    @Test func invalidOffsetsAndUnexpectedTimestampMagnitudesAreRejected() throws {
        #expect(FormClockInput(.dateTime(unixSeconds: .max, zone: "UTC")) == nil)
        #expect(FormClockInput(.dateTime(unixSeconds: 0, zone: "GMT+00:99")) == nil)
        let value = FormValue.dateTime(unixSeconds: 20, zone: "UTC")
        let editor = try #require(FormClockInput(value))
        #expect(editor.updating(editor.instant) == value)
        #expect(editor.alternate == nil)
    }
}
