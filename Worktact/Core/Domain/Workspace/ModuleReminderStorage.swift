import Foundation

struct ModuleReminderPlan: Sendable {
    let batch: ModuleReminders.Batch
    let route: ModuleReminderRoute?
}

protocol ModuleReminderStorage: Sendable {
    func reminderPlan(_ input: TrackingResult, respondingTo tap: ModuleReminderTap?) async throws -> ModuleReminderPlan
}
