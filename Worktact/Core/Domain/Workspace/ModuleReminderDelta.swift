import Foundation

/// A chronological allocation shared by every profile, with tracking first
/// for simultaneous requests. Unrelated requests still occupy slots.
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
        var immediate = false

        var pending: Pending { Pending(id: id, fire: immediate ? nil : fire, sound: sound) }
    }

    let remove: Set<String>
    let replace: [Request]
    struct Delivery: Equatable, Sendable {
        var retry = false
        var missedStart = false

        mutating func failed(_ request: Request) {
            if request.immediate { missedStart = true }
            else { retry = true }
        }
    }

    let delivery: Delivery
    var blocked: Bool { delivery.retry || delivery.missedStart }

    /// A failed read is not an empty schedule. Only revoke module requests
    /// that are impossible under the last committed profile settings.
    static func disabled(in state: FoundationState, pending: [Pending]) throws -> Set<String> {
        try state.validate()
        let enabled = state.preferences.modules
        let active = Set(state.active.map(\.id))
        var remove = Set<String>()
        for request in pending {
            let module: Module
            let prefix: String
            if request.id.hasPrefix(ModuleReminderRequest.workPrefix) {
                module = .workspace
                prefix = ModuleReminderRequest.workPrefix
            } else if request.id.hasPrefix(ModuleReminderRequest.payPrefix) {
                module = .earnings
                prefix = ModuleReminderRequest.payPrefix
            } else { continue }
            if !enabled.contains(module) {
                remove.insert(request.id)
                continue
            }
            let owner = request.id.dropFirst(prefix.count).prefix { $0 != "." }
            if let id = UUID(uuidString: String(owner)), !active.contains(id) {
                remove.insert(request.id)
            }
        }
        return remove
    }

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
        let clocks = priority.replace.map {
            Request(id: $0.id, fire: $0.fire, sound: $0.sound, message: .tracking($0.kind))
        }
        var other = [String: Request]()
        var retained = [String: ModuleReminderRequest]()
        for item in modules where !item.immediate && item.fire <= now && item.tap.fire > now {
            guard let queued = old[item.id], queued.fire == item.tap.fire, queued.sound == item.sound,
                  queued.contentCurrent else { continue }
            if let prior = retained[item.deliverySlot],
               prior.fire < item.fire || (prior.fire == item.fire && prior.id <= item.id) { continue }
            retained[item.deliverySlot] = item
        }
        let immediateSlots = Set(modules.lazy.filter(\.immediate).map(\.deliverySlot))
        for item in modules where item.immediate || item.tap.fire > now {
            guard let message = Message(id: item.id), ModuleReminderRequest.owns(item.id) else {
                throw TrackingError.invalid
            }
            if item.immediate {
                guard item.fire <= now, message == .workspace else { throw TrackingError.invalid }
                if retained[item.deliverySlot] != nil { continue }
                if let id = item.coincidentIDs.first(where: { id in
                    guard let queued = old[id] else { return false }
                    return queued.contentCurrent && queued.sound == item.sound &&
                        (queued.fire == nil || queued.fire == item.systemSecond)
                }), let queued = old[id] {
                    other[id] = Request(id: id, fire: item.systemSecond, sound: item.sound,
                                        message: message, immediate: queued.fire == nil)
                    continue
                }
                if item.retainOnly { continue }
                // A matching automatic start can already be en route. Do
                // not replace a valid pending trigger with a second alert.
                if let queued = old[item.id], queued.contentCurrent, queued.sound == item.sound,
                   queued.fire == nil || queued.fire == item.systemSecond {
                    other[item.id] = Request(id: item.id, fire: item.systemSecond, sound: item.sound,
                                             message: message, immediate: queued.fire == nil)
                } else {
                    other[item.id] = Request(id: item.id, fire: item.systemSecond, sound: item.sound,
                                             message: message, immediate: true)
                }
                continue
            }
            let row = Request(id: item.id, fire: item.tap.fire, sound: item.sound, message: message)
            // No catch-up alerts. A valid queued action also covers another
            // rule resolving to the same target in the same system second.
            if item.fire <= now {
                guard retained[item.deliverySlot]?.id == item.id, old[item.id] == row.pending else { continue }
            } else if retained[item.deliverySlot] != nil || immediateSlots.contains(item.deliverySlot) { continue }
            if let former = other.updateValue(row, forKey: row.id), former != row { throw TrackingError.duplicate }
        }
        let selected = (clocks + Array(other.values)).sorted {
            if $0.fire != $1.fire { return $0.fire < $1.fire }
            let first = $0.id.hasPrefix(TrackingReminder.prefix)
            let second = $1.id.hasPrefix(TrackingReminder.prefix)
            if first != second { return first }
            return $0.id < $1.id
        }.prefix(room)
        remove = Set(old.keys).subtracting(selected.map(\.id))
        replace = Array(selected).filter { old[$0.id] != $0.pending }
        let included = Set(selected.map(\.id))
        delivery = Delivery(
            retry: !allowed && (!clockRequests.isEmpty || other.values.contains { !$0.immediate }),
            missedStart: other.values.contains { $0.immediate && !included.contains($0.id) }
        )
    }
}
