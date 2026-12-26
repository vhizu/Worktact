import Foundation

/// A derived view of elapsed time. Source segments and their IDs stay intact.
struct IntervalSet: Equatable, Sendable {
    let spans: [WorkInterval]

    init(_ input: [WorkInterval]) {
        var result: [WorkInterval] = []
        for span in input.sorted(by: { $0.start < $1.start }) {
            if let previous = result.last, previous.end >= span.start,
               let merged = WorkInterval(start: previous.start, end: max(previous.end, span.end)) {
                result[result.count - 1] = merged
            } else {
                result.append(span)
            }
        }
        spans = result
    }

    var seconds: TimeInterval { spans.reduce(0) { $0 + $1.seconds } }

    func clipped(to bounds: WorkInterval) -> Self {
        Self(spans.compactMap { $0.intersection(bounds) })
    }

    /// Consume normalized exclusions once, including cuts spanning multiple work segments.
    func excluding(_ cuts: Self) -> Self {
        var next = 0
        var result: [WorkInterval] = []
        for span in spans {
            var cursor = span.start
            while next < cuts.spans.count {
                let cut = cuts.spans[next]
                if cut.start >= span.end { break }
                if let before = WorkInterval(start: cursor, end: cut.start) {
                    result.append(before)
                }
                cursor = max(cursor, cut.end)
                if cut.end >= span.end { break }
                next += 1
            }
            if let tail = WorkInterval(start: cursor, end: span.end) { result.append(tail) }
        }
        return Self(result)
    }
}
