import Foundation
import UserNotifications

/// Retain this delegate strongly in the composition root. No userInfo, custom
/// actions or untrusted URLs are needed to address a destination.
final class ModuleReminderDelegate: NSObject, UNUserNotificationCenterDelegate {
    private let receive: @MainActor @Sendable (ModuleReminderTap) -> Void

    init(receive: @escaping @MainActor @Sendable (ModuleReminderTap) -> Void) {
        self.receive = receive
        super.init()
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let request = notification.request
        guard ModuleReminderRequest.owns(request.identifier) ||
              request.identifier.hasPrefix(TrackingReminder.prefix) else { return [] }
        return request.content.sound == nil ? [.banner] : [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              ModuleReminderRequest.owns(request.identifier) else { return }
        if request.trigger == nil, request.identifier.hasPrefix(ModuleReminderRequest.workPrefix) {
            let tap = ModuleReminderTap(id: request.identifier, fire: response.notification.date, immediate: true)
            await receive(tap)
            return
        }
        guard let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats else { return }
        var components = trigger.dateComponents
        components.calendar = Calendar(identifier: .gregorian)
        components.timeZone = .gmt
        guard let fire = components.date else { return }
        let tap = ModuleReminderTap(id: request.identifier, fire: fire)
        await receive(tap)
    }
}
