import Foundation
import GRDB

/// Read the projection for every enabled owner at one committed revision.
/// A stale or failed read must never be interpreted as cancelling everything.
extension LocalRepository: ModuleReminderStorage {
    func reminderPlan(_ input: TrackingResult, respondingTo tap: ModuleReminderTap?) throws -> ModuleReminderPlan {
        try access().read { db in
            let state = try FoundationDatabase.read(db)
            guard state == input.state else { throw StoreFailure.stale }
            let tracking = input.snapshot
            let options = tracking.policies.compactMapValues { $0.reminders.modules }
            var workspaces = [UUID: WorkspaceSnapshot]()
            var books = [UUID: PayBook]()
            let modules = state.preferences.modules
            for profile in state.active {
                try Task.checkCancellation()
                let id = profile.id
                guard let choice = options[id] else { continue }
                if modules.contains(.earnings), choice.payments {
                    books[id] = try PayLedger(db: db).read(profile: id)
                }
                if modules.contains(.workspace), choice.tasks || choice.checklists {
                    let oldest = tracking.shifts.lazy.filter { $0.profile == id }.compactMap { $0.phase.start }.min()
                    let since = min(oldest ?? tracking.asOf, tap?.fire ?? tracking.asOf)
                    workspaces[id] = try WorkspaceLedger(db: db).snapshot(
                        profile: profile, shifts: [], suggested: nil, since: since, published: state.revision)
                }
            }
            let batch = try ModuleReminders.project(state: state, tracking: tracking, workspaces: workspaces,
                books: books, options: options, until: tracking.asOf.addingTimeInterval(35 * 86_400))
            let route = try tap.flatMap {
                try ModuleReminders.resolve($0, state: state, tracking: tracking, workspaces: workspaces,
                                            books: books, options: options)
            }
            return ModuleReminderPlan(batch: batch, route: route)
        }
    }
}
