import Foundation

/// A single allocation for the whole app. Preserve the existing tracking priority
/// and count, but never remove, unrelated requests.
struct ModuleReminderDelta: Equatable, Sendable {
    struct Pending: Equatable, Sendable {
        let id: String
        let fire: Date?
        let sound: Bool
        var contentCurrent = true
    }

    enum Message: Equatable, Sendable {
        case tracking(TrackingReminder.Kind)
        case workspace
        case payment

        init?(id: String) {
            if id.hasPrefix(ModuleReminderRequest.workPrefix) { self = .workspace }
            else if id.hasPrefix(ModuleReminderRequest.payPrefix) { self = .payment }
            else if id.hasPrefix(TrackingReminder.prefix), let last = id.split(separator: ".").last,
                    let kind = TrackingReminder.Kind(rawValue: String(last)) {
                self = .tracking(kind)
            } else { return nil }
        }
    }

    struct Request: Equatable, Sendable {
        let id: String
        let fire: Date
        let sound: Bool
        let message: Message

        var pending: Pending { Pending(id: id, fire: fire, sound: sound) }
    }

    let remove: Set<String>
    let replace: [Request]
    let blocked: Bool

    init(
        tracking: [TrackingReminder], modules: [ModuleReminderRequest],
        pending: [Pending], allowed: Bool, now: Date, capacity: Int = 60
    ) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite, capacity >= 0 else { throw TrackingError.invalid }
        var old = [String: Pending]()
        var foreign = 0
        for row in pending {
            if row.id.hasPrefix(TrackingReminder.prefix) || ModuleReminderRequest.owns(row.id) {
                guard old.updateValue(row, forKey: row.id) == nil else { throw TrackingError.duplicate }
            } else { foreign += 1 }
        }
        let room = allowed ? max(0, min(60, capacity) - foreign) : 0
        let clockRequests = try tracking.compactMap { item -> TrackingReminder? in
            guard item.fire.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalid }
            guard item.fire > now else { return nil }
            let second = Date(timeIntervalSinceReferenceDate: item.fire.timeIntervalSinceReferenceDate.rounded(.up))
            return TrackingReminder(id: item.id, kind: item.kind, fire: second, sound: item.sound)
        }
        let priority = try ReminderDelta(desired: clockRequests, pending: [], capacity: room, allowed: allowed)
        var selected = priority.replace.map {
            Request(id: $0.id, fire: $0.fire, sound: $0.sound, message: .tracking($0.kind))
        }
        var other = [String: Request]()
        for item in modules where item.fire > now {
            guard let message = Message(id: item.id), ModuleReminderRequest.owns(item.id) else {
                throw TrackingError.invalid
            }
            let row = Request(id: item.id, fire: item.tap.fire, sound: item.sound, message: message)
            if let former = other.updateValue(row, forKey: row.id), former != row { throw TrackingError.duplicate }
        }
        selected += other.values.sorted {
            $0.fire == $1.fire ? $0.id < $1.id : $0.fire < $1.fire
        }.prefix(room - selected.count)
        remove = Set(old.keys).subtracting(selected.map(\.id))
        replace = selected.filter { old[$0.id] != $0.pending }
        blocked = !allowed && (!clockRequests.isEmpty || !other.isEmpty)
    }
}
