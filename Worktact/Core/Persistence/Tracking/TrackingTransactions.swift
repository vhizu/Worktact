import Foundation
import GRDB

/// Operations use a single clock reading. Always invoke inside a caller-owned
/// write transaction, including a refresh that may catch up missed shifts.
extension TrackingWriter {
    init(state: FoundationState, now: Date, in db: Database, includingArchived: Bool = false) {
        let rows = includingArchived ? state.profiles : state.active
        self.init(profiles: Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.zone) }),
                  scheduleEnabled: state.preferences.modules.contains(.schedule), now: now, db: db)
    }

    /// Never synthesize missed attendance while enabling a schedule. Consent
    /// must come from a separate command, with an explicit start boundary.
    func transition(from prior: FoundationState, to updated: FoundationState) throws {
        let nowEnabled = updated.preferences.modules.contains(.schedule)
        for before in prior.profiles {
            guard let after = updated.profiles.first(where: { $0.id == before.id }) else {
                throw StoreFailure.invalid
            }
            if !before.archived && after.archived {
                guard try ShiftDatabase.open(profile: before.id, in: db).isEmpty else {
                    throw TrackingIssue.activeShift
                }
            }
            if !before.archived && (after.archived || (scheduleEnabled && !nowEnabled)) {
                _ = try TrackingReplay.reconcile(before.id, zone: before.zone, enabled: false, now: now, in: db)
            }
            if before.zone != after.zone {
                let id = before.id
                // Existing recurring schedules are bound to a civil time zone.
                // A profile edit cannot reinterpret those historical dates.
                guard try ShiftDatabase.open(profile: id, in: db).isEmpty,
                      try Int.fetchOne(db, sql: "SELECT 1 FROM ruleVersion WHERE profile=? LIMIT 1", arguments: [id]) == nil,
                      try Int.fetchOne(db, sql: "SELECT 1 FROM scheduleException WHERE profile=? LIMIT 1", arguments: [id]) == nil
                else { throw TrackingIssue.zoneInUse }
                var policy = try ScheduleDatabase.policy(id, zone: before.zone, in: db)
                if policy.revision > 0 {
                    policy.zone = after.zone
                    policy.revision += 1
                    try ScheduleDatabase.save(policy, in: db)
                    try TrackingJournal.insert(TrackingEvent(id: UUID(), profile: id, category: .policy,
                                                             target: id.uuidString, reason: .configure,
                                                             changed: now, revision: policy.revision), in: db)
                }
            }
        }
    }

    func catchUp() throws -> Bool {
        var changed = false
        for (id, zone) in profiles {
            var more = true
            while more {
                try Task.checkCancellation()
                let page = try TrackingReplay.reconcile(id, zone: zone, enabled: scheduleEnabled, now: now, in: db)
                if page.changes > 0 { changed = true }
                more = page.hasMore
            }
        }
        return changed
    }

    func run(_ command: TrackingCommand?, revision: Int?, state: FoundationState) throws -> TrackingResult {
        var result = state
        let replayed = try catchUp()
        var performed = false
        if let command {
            let previous = try TrackingJournal.prior(command.id, in: db)
            if previous == nil && state.revision != revision { throw StoreFailure.stale }
            performed = try perform(command)
        }
        if replayed || performed {
            result.revision += 1
            try result.validate()
            try db.execute(sql: "UPDATE configuration SET revision=? WHERE id=1", arguments: [result.revision])
        }
        var output = try TrackingResult(state: result, snapshot: snapshot())
        if performed, let command, case .start(_, nil, _) = command.operation,
           state.preferences.modules.contains(.workspace) {
            guard let event = try TrackingJournal.prior(command.id, in: db),
                  event.profile == command.profile, event.category == .actual, event.reason == .manual,
                  let id = UUID(uuidString: event.target) else { throw StoreFailure.damaged }
            output.startedShift = id
        }
        return output
    }

    func proposal(_ edit: ScheduleEdit, policy expected: TrackingPolicy) throws -> ScheduleProposal {
        guard scheduleEnabled else { throw TrackingIssue.disabled }
        let policy = try policy(for: expected.profile)
        guard policy.revision == expected.revision else { throw StoreFailure.stale }
        return try propose(edit, policy: policy)
    }

    func history(for id: UUID, range: WorkInterval) throws -> HistoryPreview {
        guard scheduleEnabled else { throw TrackingIssue.disabled }
        guard range.seconds <= HistorySelection.pageLength else { throw TrackingError.invalidWindow }
        let policy = try policy(for: id)
        let input = try TrackingReplay.attendance(policy, in: range, db: db)
        return try input.preview(starts: range, now: now)
    }
}
