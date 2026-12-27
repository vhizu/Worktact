import Foundation

extension IntervalSet {
    /// Use this envelope for bounded database reads only. It can contain a gap.
    var envelope: WorkInterval? {
        guard let first = spans.first, let last = spans.last else { return nil }
        return WorkInterval(start: first.start, end: last.end)
    }

    func contains(_ instant: Date) -> Bool { spans.contains { $0.contains(instant) } }
    func overlaps(_ range: WorkInterval) -> Bool { spans.contains { $0.overlaps(range) } }
}

extension WorkCalendar {
    /// Bounds for rule lookup. At a midnight rollback the civil labels seen
    /// inside [start, end) can extend beyond both endpoint labels.
    func civilBounds(in window: WorkInterval) throws -> ClosedRange<LocalDay> {
        let firstSecond = window.start.timeIntervalSinceReferenceDate.rounded(.down)
        let lastSecond = window.end.timeIntervalSinceReferenceDate.rounded(.up) - 1
        let a = Date(timeIntervalSinceReferenceDate: firstSecond)
        let b = Date(timeIntervalSinceReferenceDate: lastSecond)
        guard let left = localDay(containing: a), let right = localDay(containing: b) else {
            throw ResolutionError.invalidInterval
        }
        var lower = min(left, right)
        var upper = max(left, right)
        if timeZone.secondsFromGMT(for: a) > timeZone.secondsFromGMT(for: min(b, a.addingTimeInterval(86400))),
           let previous = lower.adding(days: -1), try coverage(from: previous, through: previous).overlaps(window) {
            lower = previous
        }
        if timeZone.secondsFromGMT(for: b) < timeZone.secondsFromGMT(for: max(a, b.addingTimeInterval(-86400))),
           let next = upper.adding(days: 1), try coverage(from: next, through: next).overlaps(window) {
            upper = next
        }
        return lower...upper
    }

    /// The preimage of a civil date range is not necessarily continuous.
    /// A rollback at 00:01 can put a minute of the next date between two
    /// portions of the preceding one. Resolve each constant-offset piece.
    func coverage(from first: LocalDay, through last: LocalDay) throws -> IntervalSet {
        guard first <= last else { throw ResolutionError.invalidInterval }
        let neutral = WorkCalendar(timeZone: .gmt)
        let lower = try neutral.dayInterval(on: first).start
        let upper = try neutral.dayInterval(on: last).end
        return try preimage(lower: lower, upper: upper)
    }

    /// Neutral instants represent the displayed date and clock, with no zone
    /// conversion yet. Each absolute second can match these labels only once.
    func preimage(lower: Date, upper: Date) throws -> IntervalSet {
        guard lower < upper, lower.timeIntervalSinceReferenceDate.isFinite,
              upper.timeIntervalSinceReferenceDate.isFinite,
              abs(lower.timeIntervalSinceReferenceDate) < 1e12,
              abs(upper.timeIntervalSinceReferenceDate) < 1e12 else { throw ResolutionError.invalidInterval }
        let limit = upper.addingTimeInterval(86400)
        var cursor = lower.addingTimeInterval(-86400)
        var pieces = [WorkInterval]()
        while cursor < limit {
            try Task.checkCancellation()
            let offset = timeZone.secondsFromGMT(for: cursor)
            var stop = limit
            if let transition = timeZone.nextDaylightSavingTimeTransition(after: cursor), transition > cursor {
                stop = min(transition, limit)
            }
            // Historical changes to the base offset are not always reported
            // as DST transitions. Find the first changed second in this piece.
            if timeZone.secondsFromGMT(for: stop.addingTimeInterval(-1)) != offset {
                var lo = cursor
                var hi = stop
                while hi.timeIntervalSince(lo) > 1 {
                    let mid = lo.addingTimeInterval((hi.timeIntervalSince(lo) / 2).rounded(.down))
                    if timeZone.secondsFromGMT(for: mid) == offset { lo = mid }
                    else { hi = mid }
                }
                stop = hi
            }
            let start = max(cursor, lower.addingTimeInterval(-Double(offset)))
            let end = min(stop, upper.addingTimeInterval(-Double(offset)))
            if let interval = WorkInterval(start: start, end: end) { pieces.append(interval) }
            cursor = stop
        }
        return IntervalSet(pieces)
    }
}
