import Foundation
import UserNotifications

/// One serialized reconciler owns tracking, workspace and pay notification slots.
actor LocalReminders {
    private enum Inputs: Sendable {
        case complete([TrackingReminder], [ModuleReminderRequest])
        case unavailable(FoundationState)
    }

    private var latest: Inputs?
    private var applying = false
    private var waiting: [CheckedContinuation<Bool, Never>] = []

    /// Invoke only from a deliberate user action in the permission UI.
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

    private static func inventory() async -> [ModuleReminderDelta.Pending] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                let pending = requests.map { request in
                    let trigger = request.trigger as? UNCalendarNotificationTrigger
                    let fire = trigger?.repeats == false ? trigger?.nextTriggerDate() : nil
                    let content = request.content
                    let current = ModuleReminderDelta.Message(id: request.identifier).map {
                        content.title == "Worktact" && content.body == body($0) && content.subtitle.isEmpty &&
                            content.userInfo.isEmpty && content.attachments.isEmpty
                    } ?? false
                    return ModuleReminderDelta.Pending(id: request.identifier, fire: fire,
                        sound: content.sound != nil, contentCurrent: current)
                }
                continuation.resume(returning: pending)
            }
        }
    }

    /// Always supply a complete, committed snapshot for every active profile.
    /// Concurrent edits coalesce. Each waiter learns the final application status.
    func apply(_ requests: [TrackingReminder], modules: [ModuleReminderRequest]) async -> Bool {
        await enqueue(.complete(requests, modules))
    }

    func revokeDisabled(in state: FoundationState) async {
        _ = await enqueue(.unavailable(state))
    }

    private func enqueue(_ input: Inputs) async -> Bool {
        latest = input
        if applying { return await withCheckedContinuation { waiting.append($0) } }
        applying = true
        var issue = false
        while let current = latest {
            latest = nil
            do { issue = try await Self.update(current) }
            catch { issue = true }
        }
        applying = false
        let complete = waiting
        waiting.removeAll()
        for waiter in complete { waiter.resume(returning: issue) }
        return issue
    }

    private static func update(_ input: Inputs) async throws -> Bool {
        let center = UNUserNotificationCenter.current()
        guard case .complete(let tracking, let modules) = input else {
            if case .unavailable(let state) = input {
                let pending = await inventory()
                let remove = try ModuleReminderDelta.disabled(in: state, pending: pending)
                if !remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(remove)) }
            }
            return true
        }
        let permitted = await allowed()
        let pending = await inventory()
        let delta = try ModuleReminderDelta(tracking: tracking, modules: modules, pending: pending,
                                            allowed: permitted, now: Date())
        if !delta.remove.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(delta.remove)) }
        var failed = delta.blocked
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        for value in delta.replace {
            guard value.fire > Date() else {
                center.removePendingNotificationRequests(withIdentifiers: [value.id])
                continue
            }
            let content = UNMutableNotificationContent()
            content.title = "Worktact"
            content.body = body(value.message)
            if value.sound { content.sound = .default }
            let parts = calendar.dateComponents([.calendar,.timeZone,.year,.month,.day,.hour,.minute,.second], from: value.fire)
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            let request = UNNotificationRequest(identifier: value.id, content: content, trigger: trigger)
            do { try await center.add(request) }
            catch {
                // A failed same-ID replacement must not leave an obsolete schedule active.
                center.removePendingNotificationRequests(withIdentifiers: [value.id])
                failed = true
            }
        }
        return failed
    }

    private static func body(_ message: ModuleReminderDelta.Message) -> String {
        switch message {
        case .workspace: String(localized: "Откройте рабочую задачу")
        case .payment: String(localized: "Проверьте календарь выплат")
        case .tracking(.start): String(localized: "Напоминание о начале смены")
        case .tracking(.end): String(localized: "Напоминание об окончании смены")
        case .tracking(.target): String(localized: "Проверьте время перерыва")
        case .tracking(.approachLimit): String(localized: "Осталось немного времени отдыха")
        case .tracking(.limit): String(localized: "Достигнут общий лимит отдыха")
        }
    }
}
