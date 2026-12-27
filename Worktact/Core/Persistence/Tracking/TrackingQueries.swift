import Foundation
import GRDB

extension TrackingWriter {
    func policy(for id: UUID) throws -> TrackingPolicy {
        guard let zone = profiles[id] else { throw TrackingIssue.inactiveProfile }
        return try ScheduleDatabase.policy(id, zone: zone, in: db)
    }

    func editor(for id: UUID) throws -> EditorSource {
        guard scheduleEnabled else { throw TrackingIssue.disabled }
        let policy = try policy(for: id)
        guard let zone = TimeZone(identifier: policy.zone),
              let today = WorkCalendar(timeZone: zone).localDay(containing: now) else { throw PlanError.unknownZone }
        return try EditorSource(policy: policy, types: ScheduleDatabase.types(id, in: db).map(\.snapshot),
                                resolver: editable(policy), today: today)
    }

    func page(for ids: Set<UUID>, range: WorkInterval) throws -> TrackingPage {
        var periods: [PlannedPeriod] = []
        var exceptions: [PlanChange] = []
        var absences: [OccurrenceKey:String] = [:]
        var warnings: [PlanWindow.Warning] = []
        var restDays: [UUID: Set<LocalDay>] = [:]
        var shifts: [UUID:ActualShift] = [:]
        for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) {
            try Task.checkCancellation()
            let policy = try policy(for: id)
            for item in try ShiftDatabase.history(profile: id, range: range, in: db) {
                shifts[item.id] = item
            }
            guard scheduleEnabled else { continue }
            let resolver = try ScheduleDatabase.resolver(policy, range: range, in: db)
            let visible = try resolver.resolve(in: range)
            exceptions += resolver.changes
            periods += visible.periods
            absences.merge(visible.absences) { first, _ in first }
            warnings += visible.warnings
            restDays[id] = visible.restDays[id]
            let linked = Set(shifts.values.compactMap { $0.planned?.id })
            for item in visible.periods where !linked.contains(item.id) {
                if let fact = try ShiftDatabase.linked(item.id, in: db) { shifts[fact.id] = fact }
            }
        }
        periods.sort {
            $0.span.start == $1.span.start ? $0.id.storageKey < $1.id.storageKey : $0.span.start < $1.span.start
        }
        let facts = shifts.values.sorted { left, right in
            let a = left.phase.start ?? left.planned?.span.start ?? .distantPast
            let b = right.phase.start ?? right.planned?.span.start ?? .distantPast
            return a == b ? left.id.uuidString < right.id.uuidString : a < b
        }
        var open: [(UUID,Date)] = []
        var overlaps = Set<UUID>()
        var conflicts = try PlanWindow.conflicts(in: periods)
        for item in facts {
            guard let start = item.phase.start else { continue }
            let end: Date
            switch item.phase {
            case .working(_, let deadline): end = deadline ?? range.end
            case .finished(let span): end = span.end
            case .skipped: continue
            }
            guard let actual = WorkInterval(start: start, end: end)?.intersection(range) else { continue }
            open.removeAll { $0.1 <= actual.start }
            if !open.isEmpty {
                overlaps.insert(item.id)
                overlaps.formUnion(open.map { $0.0 })
            }
            open.append((item.id, actual.end))
            for plan in periods where plan.id != item.planned?.id && plan.span.overlaps(actual) {
                conflicts.insert(plan.id)
                overlaps.insert(item.id)
            }
        }
        return TrackingPage(range: range, plan: PlanWindow(periods: periods, absences: absences, warnings: warnings,
                                                          restDays: restDays),
                            shifts: facts, exceptions: exceptions, conflicts: conflicts, factConflicts: overlaps, asOf: now)
    }

    /// A start warning can be due before a future shift enters the dashboard.
    /// Query just the uncovered portion of the shifted window. End warnings
    /// always fall inside their shift, so the regular overlap page covers them.
    private func additionalStarts(_ policy: TrackingPolicy, horizon: WorkInterval) throws -> [PlannedPeriod] {
        guard scheduleEnabled, let lead = policy.reminders.beforeStart, lead > 0,
              let zone = TimeZone(identifier: policy.zone) else { return [] }
        let clock = WorkCalendar(timeZone: zone)
        let start = max(horizon.end, horizon.start.addingTimeInterval(Double(lead) - 1))
        var end = horizon.end.addingTimeInterval(Double(lead))
        guard start.timeIntervalSinceReferenceDate < 1e12, clock.localDay(containing: start) != nil else { return [] }
        if clock.localDay(containing: end) == nil {
            guard let last = LocalDay(year: 9999, month: 12, day: 31) else { throw PlanError.invalidRange }
            end = try clock.dayInterval(on: last).end
        }
        guard let tail = WorkInterval(start: start, end: end) else { return [] }
        let source = try ScheduleDatabase.resolver(policy, range: tail, in: db)
        var results: [PlannedPeriod] = []
        for row in try source.resolve(in: tail).periods where tail.contains(row.span.start) {
            try Task.checkCancellation()
            if try ShiftDatabase.linked(row.id, in: db) == nil { results.append(row) }
        }
        return results
    }

    func snapshot() throws -> TrackingSnapshot {
        guard let horizon = WorkInterval(start: now, end: now.addingTimeInterval(35 * 86400)) else {
            throw TrackingError.invalidWindow
        }
        let data = try page(for: Set(profiles.keys), range: horizon)
        var upcoming = data.plan.periods
        var policies: [UUID:TrackingPolicy] = [:]
        var facts = Dictionary(uniqueKeysWithValues: data.shifts.map { ($0.id,$0) })
        var reminders: [TrackingReminder] = []
        var refresh = now.addingTimeInterval(3600)
        for id in profiles.keys {
            let policy = try policy(for: id)
            policies[id] = policy
            if let row = try Row.fetchOne(db, sql: """
                SELECT * FROM actualShift INDEXED BY actual_by_end
                WHERE profile=? AND status='finished' AND finish<=? ORDER BY finish DESC LIMIT 1
                """, arguments: [id, now.timeIntervalSinceReferenceDate]) {
                let recent = try ShiftDatabase.unpack(row, in: db)
                facts[recent.id] = recent
            }
            let plans = data.plan.periods.filter { $0.id.profile == id }
            let entries = facts.values.filter { $0.profile == id }
            let linked = Set(entries.compactMap { $0.planned?.id })
            if scheduleEnabled, let tz = TimeZone(identifier: policy.zone) {
                var next = plans.first { $0.span.start > now && !linked.contains($0.id) }
                if next == nil {
                    next = try editable(policy).firstStart(onOrAfter: horizon.end, excluding: {
                        try ShiftDatabase.linked($0, in: db) != nil
                    })
                }
                let calendar = WorkCalendar(timeZone: tz)
                if let next, let day = calendar.localDay(containing: next.span.start) {
                    let coverage = try calendar.coverage(from: day, through: day)
                    if let bounds = coverage.envelope, bounds.end > horizon.end {
                        let source = try ScheduleDatabase.resolver(policy, range: bounds, in: db)
                        for period in try source.resolve(in: bounds).periods
                            where period.span.start >= horizon.end && coverage.contains(period.span.start) {
                            if try ShiftDatabase.linked(period.id, in: db) == nil { upcoming.append(period) }
                        }
                    }
                }
            }
            let planner = TrackingReminders(profile: id, options: policy.reminders, archived: false,
                                            scheduleEnabled: scheduleEnabled)
            let reminderPlans = try plans + additionalStarts(policy, horizon: horizon)
            reminders += try planner.desired(in: horizon, plan: reminderPlans, shifts: entries)
            for item in plans {
                if item.span.start > now { refresh = min(refresh, item.span.start) }
                if item.span.end > now { refresh = min(refresh, item.span.end) }
            }
            for item in entries {
                if case .working(_, let deadline) = item.phase, let deadline, deadline > now {
                    refresh = min(refresh, deadline)
                }
            }
            if let tz = TimeZone(identifier: policy.zone) {
                let calendar = WorkCalendar(timeZone: tz)
                if let today = calendar.localDay(containing: now) {
                    refresh = min(refresh, try calendar.dayInterval(on: today).end)
                }
            }
        }
        // Sparse previews can be years away. Check their actual intervals,
        // including overnight tails, against all profiles. A conflicting plan
        // is not necessarily the next visible shift of its own profile.
        var conflicts = data.conflicts
        let shown = Set(upcoming.map(\.id))
        for item in upcoming where item.span.end > horizon.end && !conflicts.contains(item.id) {
            try Task.checkCancellation()
            let start = max(horizon.end, item.span.start)
            let end = min(start.addingTimeInterval(28 * 86400), item.span.end)
            guard let window = WorkInterval(start: start, end: end) else { throw TrackingError.invalidWindow }
            let more = try page(for: Set(profiles.keys), range: window)
            conflicts.formUnion(more.conflicts.intersection(shown))
            // The first page catches everything already in progress. For a
            // longer tail only new starts can add a conflict. Jump to those
            // instead of resolving all intervening days for every refresh.
            guard end < item.span.end, !conflicts.contains(item.id) else { continue }
            for policy in policies.values {
                let a = end.timeIntervalSinceReferenceDate
                let b = item.span.end.timeIntervalSinceReferenceDate
                let key = item.id.storageKey
                let fact = try Int.fetchOne(db, sql: """
                    SELECT 1 FROM actualShift INDEXED BY actual_by_end
                    WHERE profile=? AND status='finished' AND finish>? AND begin<? AND occurrence IS NOT ?
                    UNION ALL
                    SELECT 1 FROM actualShift INDEXED BY actual_open
                    WHERE profile=? AND status='working' AND begin<? AND (deadline IS NULL OR deadline>?)
                        AND occurrence IS NOT ?
                    LIMIT 1
                    """, arguments: [policy.profile,a,b,key,policy.profile,b,a,key])
                if fact != nil { conflicts.insert(item.id); break }
                if let next = try editable(policy).firstStart(onOrAfter: end, excluding: { $0 == item.id }),
                   next.span.start < item.span.end {
                    conflicts.insert(item.id)
                    if shown.contains(next.id) { conflicts.insert(next.id) }
                    break
                }
            }
        }
        return TrackingSnapshot(policies: policies, shifts: Array(facts.values), periods: upcoming,
                                conflicts: conflicts, reminders: reminders, asOf: now, refreshAt: refresh)
    }
}
