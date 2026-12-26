import Foundation
import UserNotifications

/// Only the nearest tracking requests occupy the local budget. Reconcile on
/// activation and on edits. Notification content contains no profile details.
actor LocalReminders {
    private struct Pending: Sendable {
        var ours: [TrackingReminder] = []
        var obsolete: [String] = []
        var other = 0
    }

    private var latest: [TrackingReminder]?
    private var applying = false

    static func request() async throws -> Bool {
        try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    static func allowed() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                switch settings.authorizationStatus {
                case .authorized, .provisional, .ephemeral: continuation.resume(returning: true)
                default: continuation.resume(returning: false)
                }
            }
        }
    }

    private static func inventory() async -> Pending {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                var pending = Pending()
                for request in requests {
                    let key = request.identifier
                    guard key.hasPrefix(TrackingReminder.prefix) else { pending.other += 1; continue }
                    guard let last = key.split(separator: ".").last,
                          let kind = TrackingReminder.Kind(rawValue: String(last)),
                          let trigger = request.trigger as? UNCalendarNotificationTrigger,
                          let date = trigger.nextTriggerDate() else {
                        pending.obsolete.append(key)
                        continue
                    }
                    pending.ours.append(TrackingReminder(id: key, kind: kind, fire: date, sound: request.content.sound != nil))
                }
                continuation.resume(returning: pending)
            }
        }
    }

    func apply(_ requests: [TrackingReminder]) async -> Bool {
        latest = requests
        if applying { return false }
        applying = true
        defer { applying = false }
        var issue = false
        while let current = latest {
            latest = nil
            do { issue = try await Self.update(current) }
            catch { issue = true }
        }
        return issue
    }

    private static func update(_ requests: [TrackingReminder]) async throws -> Bool {
        let allowed = await allowed()
        let pending = await inventory()
        let budget = max(0, 60 - pending.other)
        let now = Date()
        let desired = requests.compactMap { value -> TrackingReminder? in
            guard value.fire > now else { return nil }
            let date = Date(timeIntervalSinceReferenceDate: value.fire.timeIntervalSinceReferenceDate.rounded(.up))
            return TrackingReminder(id: value.id, kind: value.kind, fire: date, sound: value.sound)
        }
        let delta = try ReminderDelta(desired: desired, pending: pending.ours, capacity: budget, allowed: allowed)
        let center = UNUserNotificationCenter.current()
        let remove = Array(delta.remove) + pending.obsolete
        if !remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: remove) }
        var failed = !allowed && !desired.isEmpty
        for value in delta.replace where value.fire > Date() {
            let content = UNMutableNotificationContent()
            content.title = "Worktact"
            content.body = switch value.kind {
            case .start: String(localized: "Напоминание о начале смены")
            case .end: String(localized: "Напоминание об окончании смены")
            case .target: String(localized: "Проверьте время перерыва")
            case .approachLimit: String(localized: "Осталось немного времени отдыха")
            case .limit: String(localized: "Достигнут общий лимит отдыха")
            }
            if value.sound { content.sound = .default }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let parts = calendar.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute,.second], from: value.fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: value.id, content: content, trigger: trigger)
            do { try await center.add(request) }
            catch { failed = true }
        }
        return failed
    }
}
