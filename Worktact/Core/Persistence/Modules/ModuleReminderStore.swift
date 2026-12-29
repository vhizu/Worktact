import Foundation
import GRDB

/// Read the projection for every enabled owner at one committed revision.
/// A stale or failed read must never be interpreted as cancelling everything.
extension LocalRepository: ModuleReminderStorage {
    /// The Today snapshot only retains the most recently finished shift.
    /// This lookup is a hint. Resolution below independently regenerates the
    /// complete identifier and trigger time from the committed rules.
    private static func reminderShift(_ tap: ModuleReminderTap, owner: UUID, db: Database) throws -> ActualShift? {
        let prefix = ModuleReminderRequest.workPrefix + owner.uuidString + "."
        guard tap.id.utf8.count <= 512, tap.id.hasPrefix(prefix),
              let key = tap.id.dropFirst(prefix.count).split(separator: ".", maxSplits: 1).first else { return nil }
        if let id = UUID(uuidString: String(key)) {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM actualShift WHERE profile=? AND id=?",
                                             arguments: [owner, id]) else { return nil }
            return try ShiftDatabase.unpack(row, in: db)
        }
        guard key.hasPrefix(owner.uuidString + "/"),
              let row = try Row.fetchOne(db, sql: "SELECT * FROM actualShift WHERE profile=? AND occurrence=?",
                                         arguments: [owner, String(key)]) else { return nil }
        return try ShiftDatabase.unpack(row, in: db)
    }

    func reminderPlan(_ input: TrackingResult, respondingTo tap: ModuleReminderTap?) throws -> ModuleReminderPlan {
        try access().read { db in
            let state = try FoundationDatabase.read(db)
            guard state == input.state else { throw StoreFailure.stale }
            let tracking = input.snapshot
            var shifts = tracking.shifts
            let now = tracking.asOf.timeIntervalSinceReferenceDate
            let second = now.rounded(.down)
            let options = tracking.policies.compactMapValues { $0.reminders.modules }
            var workspaces = [UUID: WorkspaceSnapshot]()
            var books = [UUID: PayBook]()
            let modules = state.preferences.modules
            let ledger = WorkspaceLedger(db: db)
            // Scheduled runs have no shift foreign key. Read only a matching
            // occurrence inside this transaction, even for a much older tap.
            func scheduledRun(_ key: ChecklistKey) throws -> ChecklistRun? {
                guard let head = try ledger.head(profile: key.profile, kind: "run", target: key.storageKey)
                else { return nil }
                guard case .run(let run) = head, run.id == key else { throw StoreFailure.damaged }
                return run
            }
            for profile in state.active {
                try Task.checkCancellation()
                let id = profile.id
                guard let choice = options[id] else { continue }
                if modules.contains(.earnings), choice.payments {
                    books[id] = try PayLedger(db: db).reminderCalendars(id)
                }
                if modules.contains(.workspace), choice.tasks || choice.checklists {
                    var linked = Set(shifts.lazy.filter { $0.profile == id }.map(\.id))
                    // Today's latest finished shift is insufficient when several
                    // shifts finish between the same two system seconds. Scope
                    // the extra read to this profile and the elapsed fraction.
                    if second < now {
                        let rows = try Row.fetchAll(db, sql: """
                            SELECT * FROM actualShift INDEXED BY actual_by_end
                            WHERE profile=? AND status='finished' AND finish>? AND finish<=?
                            """, arguments: [id, second, now])
                        for row in rows {
                            try Task.checkCancellation()
                            let key: UUID = try row.decode(forColumn: "id")
                            if linked.insert(key).inserted {
                                shifts.append(try ShiftDatabase.unpack(row, in: db))
                            }
                        }
                    }
                    if let tap, let shift = try Self.reminderShift(tap, owner: id, db: db),
                       linked.insert(shift.id).inserted {
                        shifts.append(shift)
                    }
                    workspaces[id] = try ledger.snapshot(
                        profile: profile, shifts: [], suggested: nil,
                        scope: .reminders(shifts: linked), published: state.revision)
                }
            }
            let replay = TrackingSnapshot(policies: tracking.policies, shifts: shifts, periods: tracking.periods,
                                          conflicts: tracking.conflicts, reminders: tracking.reminders,
                                          asOf: tracking.asOf, refreshAt: tracking.refreshAt)
            let batch = try ModuleReminders.project(state: state, tracking: replay, workspaces: workspaces,
                books: books, options: options, until: tracking.asOf.addingTimeInterval(35 * 86_400),
                purpose: .scheduling, startedShift: tap == nil ? input.startedShift : nil, scheduledRun: scheduledRun)
            let route = try tap.flatMap {
                try ModuleReminders.resolve($0, state: state, tracking: replay, workspaces: workspaces,
                                            books: books, options: options) { key in
                    let run = try scheduledRun(key)
                    // The writer drains old occurrences in bounded batches.
                    // Retain this tap for a retry while recovery is pending.
                    if run == nil, input.checklistIssue ||
                        input.checklistDeadline.map({ $0 <= tracking.asOf.addingTimeInterval(1) }) == true {
                        throw ChecklistIssue.inactive
                    }
                    return run
                }
            }
            return ModuleReminderPlan(batch: batch, route: route)
        }
    }
}
