import Foundation

/// Data for a local notification. Resolve its IDs again against current
/// permissions, profile and archive status before opening the destination.
struct WorkspaceReminder: Identifiable, Equatable, Sendable {
    enum Destination: Codable, Equatable, Sendable {
        case checklist(UUID)
        case form(UUID)
    }

    enum Timing: Codable, Equatable, Sendable {
        case afterStart(seconds: Int)
        case every(seconds: Int)
        case beforeEnd(seconds: Int)
        case daily(WallTime)
    }

    struct Rule: Identifiable, Equatable, Codable, Sendable {
        let id: UUID
        let profile: UUID
        var enabled: Bool
        var destination: Destination
        var timing: Timing

        func validate() throws {
            switch timing {
            case .afterStart(let offset), .beforeEnd(let offset):
                guard offset >= 0 else { throw ChecklistIssue.invalidSchedule }
            case .every(let interval):
                guard interval > 0 else { throw ChecklistIssue.invalidSchedule }
            case .daily: break
            }
        }
    }

    struct Shift: Equatable, Sendable {
        let profile: UUID
        let id: UUID
        let zone: String
        let start: Date
        let end: Date?
    }

    struct Batch: Equatable, Sendable {
        enum Warning: Equatable, Sendable {
            case missingEnd
            case gap(LocalDay)
            case repeated(LocalDay, chosen: Date)
        }
        var warnings = [Warning]()
        var requests = [WorkspaceReminder]()
    }

    struct Scope: Hashable, Sendable {
        let profile: UUID
        let shift: UUID
        let rule: UUID
        var prefix: String {
            "worktact.workspace." + profile.uuidString + "." + shift.uuidString + "." + rule.uuidString + "."
        }
    }

    let scope: Scope
    let key: String
    let fire: Date
    let target: Destination
    var id: String { scope.prefix + key }

    /// Project strictly future reminders into a finite, exclusive horizon.
    /// The caller assigns a budget after accounting for other modules.
    static func project(_ rule: Rule, shift: Shift, now: Date, until: Date, capacity: Int) throws -> Batch {
        guard rule.profile == shift.profile else { throw ChecklistIssue.wrongTarget }
        try rule.validate()
        guard capacity >= 0, now < until, TimeZone.supportsWorkIdentifier(shift.zone),
              let zone = TimeZone(identifier: shift.zone) else { throw ChecklistIssue.invalidSchedule }
        let calendar = WorkCalendar(timeZone: zone)
        for instant in [shift.start, shift.end, now, until].compactMap({ $0 }) {
            guard calendar.localDay(containing: instant) != nil else { throw ChecklistIssue.invalidSchedule }
        }
        if let end = shift.end, end <= shift.start { throw ChecklistIssue.invalidSchedule }
        var result = Batch()
        let stop = min(until, shift.end ?? until)
        guard rule.enabled, capacity > 0, stop > now, shift.start < until else { return result }
        let scope = Scope(profile: shift.profile, shift: shift.id, rule: rule.id)
        // Preserve precise anchors. For anchors already on the millisecond
        // grid, remove noise from adding an integral number of seconds.
        func shifted(_ anchor: Date, by delta: Double) -> Date {
            let value = anchor.timeIntervalSinceReferenceDate
            let ticks = (value * 1000).rounded(.toNearestOrEven)
            guard ticks / 1000 == value else { return anchor.addingTimeInterval(delta) }
            return Date(timeIntervalSinceReferenceDate: (ticks + delta * 1000) / 1000)
        }
        func append(_ fire: Date, key: String, allowEnd: Bool = false) {
            guard now < fire, fire >= shift.start, fire < until,
                  fire < stop || (allowEnd && fire == shift.end)
            else { return }
            result.requests.append(Self(scope: scope, key: key, fire: fire, target: rule.destination))
        }
        switch rule.timing {
        case .afterStart(let seconds):
            append(shifted(shift.start, by: Double(seconds)), key: "start")
        case .beforeEnd(let seconds):
            guard let end = shift.end else { result.warnings.append(.missingEnd); return result }
            append(shifted(end, by: -Double(seconds)), key: "end", allowEnd: true)
        case .every(let seconds):
            let step = Double(seconds)
            let elapsed = max(0, now.timeIntervalSince(shift.start))
            guard let n = Int(exactly: (elapsed / step).rounded(.down)) else { throw ChecklistIssue.invalidSchedule }
            // Start one tick before the first candidate to retain subsecond boundaries.
            var index = max(1, n)
            while result.requests.count < capacity {
                try Task.checkCancellation()
                let fire = shifted(shift.start, by: Double(index) * step)
                guard fire < stop else { break }
                append(fire, key: "interval." + String(index))
                index += 1
            }
        case .daily(let time):
            guard let lower = calendar.localDay(containing: max(now, shift.start)),
                  let upper = calendar.localDay(containing: stop) else { throw ChecklistIssue.invalidSchedule }
            // At a rollback across midnight both endpoints may be Saturday
            // even though one minute of Sunday lies between them.
            let first = min(lower, upper)
            let final = max(lower, upper)
            var day = first.adding(days: -1) ?? first
            let last = final.adding(days: 1) ?? final
            while day <= last, result.requests.count < capacity {
                try Task.checkCancellation()
                if let next = try? calendar.resolve(time, on: day) {
                    // A shift starting between the two occurrences can still get the second.
                    // Reopening after the first fired must never send a second copy.
                    let chosen = next.date < shift.start ? next.secondOccurrence ?? next.date : next.date
                    if next.secondOccurrence != nil, chosen >= shift.start, chosen > now, chosen < stop {
                        result.warnings.append(.repeated(day, chosen: chosen))
                    }
                    let key = "day.\(day.year).\(day.month).\(day.day)"
                    append(chosen, key: key)
                } else if first <= day, day <= final {
                    let start = max(now, shift.start)
                    let neutral = WorkCalendar(timeZone: .gmt)
                    let missing = try neutral.resolve(time, on: day).date
                    let lowerLabel = start.addingTimeInterval(Double(zone.secondsFromGMT(for: start)))
                    let upperLabel = stop.addingTimeInterval(Double(zone.secondsFromGMT(for: stop)))
                    if lowerLabel < missing && missing < upperLabel { result.warnings.append(.gap(day)) }
                }
                guard day < last, let tomorrow = day.adding(days: 1) else { break }
                day = tomorrow
            }
        }
        return result
    }

    /// Reconcile exactly one rule on one shift. Unrelated Worktact requests
    /// and requests belonging to other modules are never removal candidates.
    struct Delta: Equatable, Sendable {
        let remove: Set<String>
        let replace: [WorkspaceReminder]

        init(scope: Scope, pending: [WorkspaceReminder], desired: [WorkspaceReminder], allowed: Bool) throws {
            var old = [String: WorkspaceReminder]()
            var current = [String: WorkspaceReminder]()
            for row in pending where row.scope == scope {
                guard old.updateValue(row, forKey: row.id) == nil else { throw ChecklistIssue.duplicate }
            }
            for row in desired {
                guard row.scope == scope, !row.key.isEmpty, row.fire.timeIntervalSinceReferenceDate.isFinite
                else { throw ChecklistIssue.wrongTarget }
                guard current.updateValue(row, forKey: row.id) == nil else { throw ChecklistIssue.duplicate }
            }
            if !allowed { current.removeAll() }
            remove = Set(old.keys).subtracting(current.keys)
            replace = current.values.filter { old[$0.id] != $0 }.sorted {
                $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire
            }
        }
    }
}
