import Foundation

extension PlanResolver {
    /// Keep the visual preview small. Inspect a full seasonal cycle when
    /// recurring jobs coexist, at least one pass through either pattern, and
    /// every known one-off or manual interval, even years beyond the preview.
    /// Future zone rules can still change, so this is not a perpetual guarantee.
    func reviewWindows(after start: Date, through stop: LocalDay?, rule: PlanVersion,
                       alongside peers: [PlanResolver]) throws -> IntervalSet {
        guard let tz = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let clock = WorkCalendar(timeZone: tz)
        let limit = try stop.map { try clock.dayInterval(on: $0).start } ?? .distantFuture
        guard start < limit else { return IntervalSet([]) }
        var spans: [WorkInterval] = []
        func include(_ from: Date, _ end: Date) {
            if let range = WorkInterval(start: max(from, start), end: min(end, limit)) {
                spans.append(range)
            }
        }
        func length(_ version: PlanVersion) -> Int {
            switch version.pattern {
            case .cycle(_, let days): days.count
            case .weekly: 7
            case .manual: 0
            }
        }
        let own = length(rule)
        guard own > 0 else { return IntervalSet([]) }
        func reviewLength(alongside other: Int) -> Int {
            // Infrequent shifts on two different cycles may meet only after
            // many repetitions. Search a joint cycle where practical, without
            // making preview time unbounded for large coprime lengths.
            var a = own, b = other
            while b > 0 { (a, b) = (b, a % b) }
            let (joint, overflow) = (own / a).multipliedReportingOverflow(by: other)
            let paired = overflow ? 3660 : min(3660, joint)
            return max(400, max(own, other, paired) + 2)
        }
        let offset = try rule.largestOffset()
        if own > 14 || offset > 0 {
            include(start, start.addingTimeInterval(Double(max(400, own + 2)) * 86400))
        }
        if stop != nil, offset > 0 {
            // Resolve the final instant under the outgoing rule. This picks up
            // every interval still crossing the boundary, including multi-day
            // ones. The proposal checks their entire tails against plans and facts.
            include(limit.addingTimeInterval(-1), limit)
        }
        for resolver in peers + [self] {
            try Task.checkCancellation()
            for change in resolver.changes {
                switch change.operation {
                case .extra(_,_,let span), .replace(_,_,let span): include(span.start, span.end)
                case .absence: break
                }
            }
            guard resolver.profile != profile else { continue }
            guard let peerZone = TimeZone(identifier: resolver.zone) else { throw PlanError.unknownZone }
            let calendar = WorkCalendar(timeZone: peerZone)
            for version in resolver.versions {
                try Task.checkCancellation()
                let effective = try calendar.dayInterval(on: version.effective).start
                guard effective < limit else { continue }
                if case .manual(let dates) = version.pattern {
                    for (day, slots) in dates where !slots.isEmpty {
                        let offset = slots.flatMap { $0.type.periods }.map(\.endDayOffset).max() ?? 0
                        guard let last = day.adding(days: offset) else { throw PlanError.invalidRange }
                        guard let first = try? calendar.dayInterval(on: day),
                              let end = try? calendar.dayInterval(on: last) else { continue }
                        include(first.start, end.end)
                    }
                } else {
                    let from = max(start, effective)
                    let count = reviewLength(alongside: length(version))
                    include(from, from.addingTimeInterval(Double(count) * 86400))
                }
            }
        }
        return IntervalSet(spans)
    }
}
