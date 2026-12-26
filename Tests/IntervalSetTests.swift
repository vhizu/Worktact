import Foundation
import Testing
@testable import Worktact

struct IntervalSetTests {
    private func span(_ a: Int, _ b: Int) throws -> WorkInterval {
        try #require(WorkInterval(start: Date(timeIntervalSince1970: TimeInterval(a)),
                                  end: Date(timeIntervalSince1970: TimeInterval(b))))
    }

    @Test func clippingAndOverlappingExclusions() throws {
        let work = try IntervalSet([span(16,20), span(8,12), span(16,20)])
        let cuts = try IntervalSet([span(7,9), span(10,17), span(11,15), span(18,19)])
        let remainder = work.excluding(cuts)
        let expected = try [span(9,10), span(17,18), span(19,20)]
        #expect(work.seconds == 8)
        #expect(remainder.spans == expected)
        #expect(remainder.excluding(cuts) == remainder)
        let range = try span(12,18)
        #expect(remainder.clipped(to: range).seconds == 1)
    }

    @Test func compareEveryDiscretePairAgainstPointwiseMembership() throws {
        let inputs = try (0..<7).flatMap { a in try ((a+1)...7).map { b in try span(a,b) } }
        let work = try IntervalSet([span(0,2), span(3,5), span(6,7)])
        for a in inputs {
            for b in inputs {
                let result = work.excluding(IntervalSet([a,b]))
                var expected = 0
                for index in 0..<7 {
                    let point = Date(timeIntervalSince1970: TimeInterval(index))
                    let inside = work.spans.contains { $0.contains(point) }
                    if inside && !a.contains(point) && !b.contains(point) { expected += 1 }
                }
                #expect(result.seconds == TimeInterval(expected))
            }
        }
    }
}
