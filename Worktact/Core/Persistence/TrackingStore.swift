import Foundation
import GRDB

extension LocalRepository: TrackingRepository {
    func refreshTracking() throws -> TrackingResult {
        try updateTracking(nil, revision: nil)
    }

    func perform(_ command: TrackingCommand, revision: Int) throws -> TrackingResult {
        try updateTracking(command, revision: revision)
    }

    private func updateTracking(_ command: TrackingCommand?, revision: Int?) throws -> TrackingResult {
        let now = clock.now()
        let queue = try access()
        let tracked = try queue.write { db in
            let before = try FoundationDatabase.read(db)
            let writer = TrackingWriter(state: before, now: now, in: db)
            let result = try writer.run(command, revision: revision, state: before)
            if result.state != before {
                _ = try FoundationArchive.encode(result.state)
                guard try FoundationDatabase.read(db) == result.state else { throw StoreFailure.damaged }
            }
            return result
        }
        // Attendance has committed. Failure to recover a checklist must not
        // roll back the shift or tell the user that their command failed.
        guard tracked.state.preferences.modules.contains(.workspace) else { return tracked }
        do {
            return try queue.write { db in
                let pass = try ChecklistEngine(db: db, now: now).reconcile(tracked.state)
                let updated = pass.changed ? try Self.advance(tracked.state, in: db) : tracked.state
                return TrackingResult(state: updated, snapshot: tracked.snapshot, checklistDeadline: pass.next,
                                      checklistClockWarning: pass.clockWarning, startedShift: tracked.startedShift)
            }
        } catch {
            var recoverable = tracked
            recoverable.checklistIssue = true
            return recoverable
        }
    }

    func page(for profiles: Set<UUID>, range: WorkInterval) throws -> TrackingPage {
        let now = clock.now()
        return try access().read { db in
            let reader = try TrackingWriter(state: FoundationDatabase.read(db), now: now, in: db, includingArchived: true)
            return try reader.page(for: profiles, range: range)
        }
    }

    func statistics(profile: UUID, first: LocalDay, last: LocalDay, night: NightBand?) throws -> PeriodReport {
        let now = clock.now()
        return try access().read { db in
            let reader = try TrackingWriter(state: FoundationDatabase.read(db), now: now, in: db, includingArchived: true)
            let zone = try reader.policy(for: profile).zone
            return try PeriodReport.calculate(profile: profile, zone: zone, first: first, last: last, night: night) {
                try reader.page(for: [profile], range: $0)
            }
        }
    }

    func editor(for profile: UUID) throws -> EditorSource {
        let now = clock.now()
        return try access().read { db in
            try TrackingWriter(state: FoundationDatabase.read(db), now: now, in: db).editor(for: profile)
        }
    }

    func preview(_ edit: ScheduleEdit, policy: TrackingPolicy) throws -> ScheduleProposal {
        let now = clock.now()
        return try access().read { db in
            try TrackingWriter(state: FoundationDatabase.read(db), now: now, in: db).proposal(edit, policy: policy)
        }
    }

    func history(for profile: UUID, range: WorkInterval) throws -> HistoryPreview {
        let now = clock.now()
        return try access().read { db in
            try TrackingWriter(state: FoundationDatabase.read(db), now: now, in: db).history(for: profile, range: range)
        }
    }
}
