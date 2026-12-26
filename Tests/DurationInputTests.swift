import Foundation
import Testing
@testable import Worktact

struct DurationInputTests {
    @Test func arbitraryDurationBlankAndZeroAreDistinct() throws {
        let blank = try DurationInput.parse("  ")
        let minutes = try DurationInput.parse("273")
        let exact = try DurationInput.parse("28:00:01")
        #expect(blank == nil)
        #expect(minutes == 16380)
        #expect(exact == 100801)
        for duration in [0,1,39,60,61,3600,100801,Int.max] {
            let value = try DurationInput.parse(DurationInput.render(duration))
            #expect(value == duration)
        }
    }

    @Test func noSignOverflowOrAmbiguousClockComponents() throws {
        for value in ["-2","+1","1:2","2:60","0:00:90","2:00:30:12","0:",":30","x",String(Int.max)] {
            #expect(throws: RestError.invalidRule) { try DurationInput.parse(value) }
        }
    }
}
