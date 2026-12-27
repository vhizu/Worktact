import Foundation
import GRDB

extension TrackingWriter {
    func otherPeriods(excluding profile: UUID, in range: WorkInterval) throws -> [PlannedPeriod] {
        var periods: [PlannedPeriod] = []
        for (other,zone) in profiles where other != profile {
            let policy = try ScheduleDatabase.policy(other, zone: zone, in: db)
            let resolver = try ScheduleDatabase.resolver(policy, range: range, in: db)
            periods += try resolver.resolve(in: range).periods
        }
        return periods
    }

    /// The editor needs the current rule, its overnight predecessors and upcoming
    /// changes. Historical plans are fetched separately by the calendar page.
    func editable(_ policy: TrackingPolicy) throws -> PlanResolver {
        guard let tz = TimeZone(identifier: policy.zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: tz)
        guard let today = calendar.localDay(containing: now) else { throw PlanError.invalidRange }
        let span = try calendar.dayInterval(on: today)
        let base = try ScheduleDatabase.resolver(policy, range: span, in: db)
        let future = try Row.fetchAll(db, sql: """
            SELECT * FROM ruleVersion WHERE profile=? AND cancelled IS NULL AND effective>? ORDER BY effective
            """, arguments: [policy.profile,today.ordinalKey]).map(ScheduleDatabase.decodeRule)
        var versions = Dictionary(uniqueKeysWithValues: base.versions.map { ($0.id, $0) })
        for record in future { versions[record.version.id] = record.version }
        var edits = Dictionary(uniqueKeysWithValues: base.changes.map { ($0.id,$0) })
        let scheduled = try Row.fetchAll(db, sql: """
            SELECT * FROM scheduleException INDEXED BY exception_source
            WHERE profile=? AND retired=0 AND originDay>=?
            UNION ALL
            SELECT * FROM scheduleException INDEXED BY exception_destination
            WHERE profile=? AND retired=0 AND finish>? AND (originDay IS NULL OR originDay<?)
            """, arguments: [policy.profile,today.ordinalKey,policy.profile,now.timeIntervalSinceReferenceDate,today.ordinalKey])
            .map(ScheduleDatabase.decodeException)
        for entry in scheduled {
            edits[entry.change.id] = entry.change
            if let day = entry.originDay, day < today,
               let row = try Row.fetchOne(db, sql: """
                    SELECT * FROM ruleVersion WHERE profile=? AND cancelled IS NULL AND effective<=?
                    ORDER BY effective DESC LIMIT 1
                    """, arguments: [policy.profile,day.ordinalKey]) {
                let rule = try ScheduleDatabase.decodeRule(row).version
                versions[rule.id] = rule
            }
        }
        return PlanResolver(profile: policy.profile, zone: policy.zone,
                            versions: versions.values.sorted { $0.effective < $1.effective },
                            changes: edits.values.sorted { $0.id.storageKey < $1.id.storageKey })
    }

    func propose(_ edit: ScheduleEdit, policy: TrackingPolicy) throws -> ScheduleProposal {
        let current = try editable(policy)
        let peers = try profiles.compactMap { id, zone -> PlanResolver? in
            guard id != policy.profile else { return nil }
            return try editable(ScheduleDatabase.policy(id, zone: zone, in: db))
        }
        return try current.propose(edit, now: now, peers: peers, otherProfiles: { range in
            try otherPeriods(excluding: policy.profile, in: range)
        }, factConflicts: factConflicts)
    }

    private func factConflicts(_ periods: [PlannedPeriod], in range: WorkInterval) throws -> Set<OccurrenceKey> {
        guard !periods.isEmpty else { return [] }
        var result = Set<OccurrenceKey>()
        for id in profiles.keys {
            for shift in try ShiftDatabase.history(profile: id, range: range, in: db) {
                guard let start = shift.phase.start else { continue }
                let end: Date
                switch shift.phase {
                case .working(_, let deadline): end = deadline ?? range.end
                case .finished(let span): end = span.end
                case .skipped: continue
                }
                guard let span = WorkInterval(start: start, end: end)?.intersection(range) else { continue }
                for row in periods where row.id != shift.planned?.id && row.span.overlaps(span) {
                    result.insert(row.id)
                }
            }
        }
        return result
    }

    /// Resolve the edited calendar in the transaction. A conflict aborts the
    /// entire write until the caller explicitly confirms that particular edit.
    func changeException(_ change: PlanChange, retiring: Bool, policy: TrackingPolicy, accepted: Bool) throws {
        guard change.id.profile == policy.profile else { throw TrackingError.wrongProfile }
        let previous = try ScheduleDatabase.exception(change.id, in: db)
        let version = (previous?.revision ?? 0) + 1
        let record = ExceptionRecord(change: change, modified: now, revision: version, retired: retiring)
        try ScheduleDatabase.save(record, zone: policy.zone, in: db)
        let range: WorkInterval
        if let destination = record.destination, !retiring {
            range = destination
        } else if let day = record.originDay, let zone = TimeZone(identifier: policy.zone) {
            range = try WorkCalendar(timeZone: zone).dayInterval(on: day)
        } else if retiring {
            return
        } else {
            throw PlanError.invalidChange
        }
        let page = try ScheduleDatabase.resolver(policy, range: range, in: db).resolve(in: range)
        if !retiring && page.warnings.contains(.missingTarget(change.id)) { throw TrackingIssue.unknownTarget }
        if case .absence = change.operation, !retiring {
            guard page.absences[change.id] != nil else { throw TrackingIssue.unknownTarget }
            return
        }
        guard let entry = page.periods.first(where: { $0.id == change.id }) else {
            if retiring { return }
            throw TrackingIssue.unknownTarget
        }
        if !accepted {
            let full = try ScheduleDatabase.resolver(policy, range: entry.span, in: db).resolve(in: entry.span)
            let others = try otherPeriods(excluding: policy.profile, in: entry.span)
            if try PlanWindow.conflicts(in: full.periods + others).contains(change.id) {
                throw TrackingIssue.conflict
            }
            if try !factConflicts([entry], in: entry.span).isEmpty { throw TrackingIssue.conflict }
        }
    }
}
