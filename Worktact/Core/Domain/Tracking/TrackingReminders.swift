import Foundation

struct ReminderOptions: Codable, Equatable, Sendable {
    var beforeStart: Int?
    var beforeEnd: Int?
    var breakTargets = false
    var restLimit = false
    var sound = false
    var modules: ModuleReminderOptions?

    func validate() throws {
        for lead in [beforeStart, beforeEnd].compactMap({ $0 }) where lead < 0 {
            throw TrackingError.invalid
        }
    }
}

struct TrackingReminder: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case start, end, target, approachLimit, limit }
    static let prefix = "worktact.tracking."
    let id: String
    let kind: Kind
    let fire: Date
    let sound: Bool
}

struct ReminderDelta: Equatable, Sendable {
    let remove: Set<String>
    let replace: [TrackingReminder]

    /// Apply the budget once across profiles. Only this feature's requests
    /// are owned here. Other modules keep their own stable identifiers.
    init(desired: [TrackingReminder], pending: [TrackingReminder], capacity: Int, allowed: Bool) throws {
        guard capacity >= 0 else { throw TrackingError.invalid }
        var old: [String: TrackingReminder] = [:]
        var current: [String: TrackingReminder] = [:]
        for entry in pending where entry.id.hasPrefix(TrackingReminder.prefix) {
            guard old.updateValue(entry, forKey: entry.id) == nil else { throw TrackingError.duplicate }
        }
        for entry in desired {
            guard entry.id.hasPrefix(TrackingReminder.prefix),
                  entry.fire.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalid }
            if let prior = current[entry.id], prior != entry { throw TrackingError.duplicate }
            current[entry.id] = entry
        }
        let chosen = current.values.sorted {
            $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire
        }.prefix(allowed ? capacity : 0)
        remove = Set(old.keys).subtracting(chosen.map(\.id))
        replace = chosen.filter { old[$0.id] != $0 }
    }
}

struct TrackingReminders: Sendable {
    let profile: UUID
    let options: ReminderOptions
    let archived: Bool
    let scheduleEnabled: Bool

    /// Build notification intents only. No permission prompt, scheduling,
    /// financial content, profile names or notes are involved.
    func desired(in horizon: WorkInterval, plan: [PlannedPeriod], shifts: [ActualShift]) throws -> [TrackingReminder] {
        try options.validate()
        guard !archived else { return [] }
        let now = horizon.start
        var output: [TrackingReminder] = []
        var linked = Set<OccurrenceKey>()
        var ids = Set<UUID>()
        func instant(_ date: Date) -> Date {
            Date(timeIntervalSinceReferenceDate: (date.timeIntervalSinceReferenceDate * 1000).rounded() / 1000)
        }
        func add(_ scope: String, _ kind: TrackingReminder.Kind, _ fire: Date) {
            let fire = instant(fire)
            guard fire > now, horizon.contains(fire) else { return }
            let key = TrackingReminder.prefix + profile.uuidString + "." + scope + "." + kind.rawValue
            output.append(TrackingReminder(id: key, kind: kind, fire: fire, sound: options.sound))
        }
        func ending(_ scope: String, start: Date, end: Date) {
            guard let lead = options.beforeEnd else { return }
            let fire = end.addingTimeInterval(-Double(lead))
            if fire > start { add(scope, .end, fire) }
        }
        for item in shifts {
            guard item.profile == profile else { throw TrackingError.wrongProfile }
            try item.validate()
            guard ids.insert(item.id).inserted else { throw TrackingError.duplicate }
            if let key = item.planned?.id, !linked.insert(key).inserted { throw TrackingError.duplicate }
            guard case let .working(start, deadline) = item.phase, item.modified <= now,
                  deadline.map({ $0 > now }) ?? true else { continue }
            let scope = item.planned?.id.storageKey ?? item.id.uuidString
            if let deadline { ending(scope, start: start, end: deadline) }
            let summary = try item.rest.summary(in: item.bounds(at: now))
            guard let active = summary.active,
                  let kind = item.rest.policy.kinds.first(where: { $0.id == active.kindID }) else { continue }
            let key = item.id.uuidString + "." + active.id.uuidString
            var limitWarning: Date?
            var limitReached: Date?
            if options.restLimit, kind.countsTowardLimit, let seconds = summary.limitSeconds {
                // Derive the deadline from immutable timestamps. Cancelling a
                // changing "now" against elapsed fractions causes alert churn.
                let before = RestBounds(start: start, end: nil, now: active.start)
                let used = try item.rest.summary(in: before).countedSeconds
                let limit = instant(active.start.addingTimeInterval(Double(seconds) - used))
                if deadline.map({ limit < $0 }) ?? true {
                    add(key, .limit, limit)
                    limitReached = limit
                }
                if let lead = item.rest.policy.warningBeforeLimit, lead > 0 {
                    let warning = instant(limit.addingTimeInterval(-Double(lead)))
                    if deadline.map({ warning < $0 }) ?? true {
                        add(key, .approachLimit, warning)
                        limitWarning = warning
                    }
                }
            }
            if options.breakTargets, let target = kind.targetSeconds {
                let fire = instant(active.start.addingTimeInterval(Double(target - (kind.warningBeforeTarget ?? 0))))
                if fire != limitWarning, fire != limitReached, deadline.map({ fire < $0 }) ?? true {
                    add(key, .target, fire)
                }
            }
        }
        if scheduleEnabled {
            var seen: [OccurrenceKey: PlannedPeriod] = [:]
            for item in plan where !linked.contains(item.id) {
                guard item.id.profile == profile else { throw TrackingError.wrongProfile }
                if let prior = seen[item.id] {
                    guard item == prior else { throw TrackingError.duplicate }
                    continue
                }
                seen[item.id] = item
                if let lead = options.beforeStart {
                    add(item.id.storageKey, .start, item.span.start.addingTimeInterval(-Double(lead)))
                }
                ending(item.id.storageKey, start: item.span.start, end: item.span.end)
            }
        }
        return output.sorted { $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire }
    }
}
