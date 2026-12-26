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
        func jointLength(alongside other: Int) -> Int {
            // Infrequent shifts on two different cycles may meet only after
            // many repetitions. Search a joint cycle where practical, without
            // making preview time unbounded for large coprime lengths.
            var a = own, b = other
            while b > 0 { (a, b) = (b, a % b) }
            let (joint, overflow) = (own / a).multipliedReportingOverflow(by: other)
            return overflow ? 3_660_000 : min(3_660_000, joint)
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
                    let joint = jointLength(alongside: length(version))
                    let count = max(400, max(own, length(version), min(3660, joint)) + 2)
                    include(from, from.addingTimeInterval(Double(count) * 86400))
                    if joint > count, let first = clock.localDay(containing: from) {
                        // A sparse pair may meet decades later. Project only
                        // occupancy flags, then resolve the candidate dates in
                        // both real work zones, including overrides and folds.
                        let ownDays = try rule.occupancy(starting: first)
                        let peerDays = try version.occupancy(starting: first)
                        let spread = zone == resolver.zone ? 0 : 2
                        var budget = 128
                        for day in (count - 2)..<(joint + 2) {
                            if day % 1024 == 0 { try Task.checkCancellation() }
                            guard let hours = ownDays[day % ownDays.count] else { continue }
                            guard ((day - spread)...(day + spread)).contains(where: {
                                guard let otherHours = peerDays[$0 % peerDays.count] else { return false }
                                return spread != 0 || hours.overlaps(otherHours)
                            }) else { continue }
                            guard let date = first.adding(days: day) else { break }
                            if let stop, date >= stop { break }
                            guard let span = try? clock.dayInterval(on: date) else { continue }
                            include(span.start, span.end)
                            budget -= 1
                            if budget == 0 { break }
                        }
                    }
                }
            }
        }
        return IntervalSet(spans)
    }
}

private extension PlanVersion {
    /// Coarse wall-clock envelope for each cycle position. Ignore disjoint
    /// windows only when both jobs share a zone. A spillover from the previous
    /// repetition reserves the whole day here. Only real intervals decide.
    func occupancy(starting day: LocalDay) throws -> [Range<Int>?] {
        let slots: [[DaySlot]]
        let position: Int
        switch pattern {
        case .cycle(let anchor, let values):
            guard !values.isEmpty, let n = anchor.distance(to: day) else { throw PlanError.invalidRange }
            slots = values
            position = (n % slots.count + slots.count) % slots.count
        case .weekly(let values):
            guard values.count == 7, let weekday = day.isoWeekday else { throw PlanError.invalidRange }
            slots = values
            position = weekday - 1
        case .manual: throw PlanError.invalidRange
        }
        var last = -1
        func seconds(_ time: WallTime) -> Int { (time.hour * 60 + time.minute) * 60 + time.second }
        var windows = Array<Range<Int>?>(repeating: nil, count: slots.count)
        for i in 0..<(slots.count * 2) {
            let index = (position + i) % slots.count
            let continuation = last >= i
            var lower = continuation ? 0 : 86400
            var upper = continuation ? 86400 : 0
            for slot in slots[index] {
                for period in slot.type.periods {
                    last = max(last, i + period.endDayOffset)
                    lower = min(lower, seconds(period.start))
                    upper = max(upper, period.endDayOffset > 0 ? 86400 : seconds(period.end))
                }
            }
            if i >= slots.count && lower < upper { windows[i - slots.count] = lower..<upper }
        }
        return windows
    }
}
