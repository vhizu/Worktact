import Foundation

struct TrackingPolicy: Equatable, Codable, Sendable {
    let profile: UUID
    var zone: String
    var revision: Int = 0
    var breaks = BreakPolicy(kinds: [])
    var reminders = ReminderOptions()
    var consent: TrackingConsent?
    var checkedThrough: Date?

    func validate() throws {
        guard revision >= 0, revision < Int.max, TimeZone.supportsWorkIdentifier(zone) else {
            throw TrackingError.invalid
        }
        try breaks.validate()
        try reminders.validate()
        try consent?.validate()
        if let consent {
            guard consent.profile == profile else { throw TrackingError.wrongProfile }
            if let checkedThrough {
                guard checkedThrough >= consent.firstStart, checkedThrough.timeIntervalSinceReferenceDate.isFinite
                else { throw TrackingError.invalidWindow }
            }
        } else if checkedThrough != nil {
            throw TrackingError.invalidWindow
        }
    }

    mutating func setConsent(firstStart: Date?, now: Date) throws {
        let next = firstStart.map { TrackingConsent(profile: profile, decidedAt: now, firstStart: $0) }
        try next?.validate()
        consent = next
        checkedThrough = nil
    }
}

struct TrackingEvent: Equatable, Codable, Identifiable, Sendable {
    enum Category: String, Codable, Sendable { case policy, type, rule, exception, actual }
    enum Reason: String, Codable, Sendable {
        case configure, enable, disable, insert, revise, cancel, clear
        case automatic, confirmedHistory, manual, automaticEnd, manualEnd
        case adjustedStart, adjustedEnd, correction, skipped, rest
    }

    let id: UUID
    let profile: UUID
    let category: Category
    let target: String
    let reason: Reason
    let changed: Date
    let revision: Int

    func validate() throws {
        guard changed.timeIntervalSinceReferenceDate.isFinite, revision > 0,
              !target.isEmpty, target.utf8.count < 256,
              target.utf8.allSatisfy({ (48...57).contains($0) || (65...70).contains($0)
                  || $0 == 45 || $0 == 47 || $0 == 114 || $0 == 120 }) else {
            throw TrackingError.invalid
        }
        let uuid = UUID(uuidString: target)?.uuidString == target
        let valid: Bool
        switch category {
        case .actual:
            let creation = [Reason.manual, .automatic, .confirmedHistory].contains(reason)
            let change = [Reason.automaticEnd, .manualEnd, .adjustedStart, .adjustedEnd, .correction, .rest].contains(reason)
            valid = uuid && (reason == .skipped || (revision == 1 ? creation : change))
        case .policy:
            valid = target == profile.uuidString && [.configure,.enable,.disable].contains(reason)
        case .type: valid = uuid && [.insert,.revise].contains(reason)
        case .rule: valid = uuid && [.insert,.revise,.cancel].contains(reason)
        case .exception:
            valid = target.hasPrefix(profile.uuidString + "/") && [.revise,.clear].contains(reason)
        }
        guard valid else { throw TrackingError.invalid }
    }
}

struct ShiftTypeRecord: Codable, Equatable, Sendable {
    let profile: UUID
    let snapshot: ShiftTypeSnapshot
    let created: Date
    let current: Bool

    func validate() throws {
        guard created.timeIntervalSinceReferenceDate.isFinite else { throw PlanError.invalidType }
        try snapshot.validate()
    }
}

struct RuleRecord: Codable, Equatable, Sendable {
    let profile: UUID
    let version: PlanVersion
    let created: Date
    let cancelled: Date?

    func validate() throws {
        guard created.timeIntervalSinceReferenceDate.isFinite,
              cancelled.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 >= created }) ?? true
        else { throw PlanError.invalidChange }
        _ = try version.largestOffset()
    }
}

struct ExceptionRecord: Codable, Equatable, Sendable {
    let change: PlanChange
    let modified: Date
    let revision: Int
    let retired: Bool

    var originDay: LocalDay? {
        if case let .rule(_, day, _, _) = change.id.origin { return day }
        return nil
    }

    var ruleID: UUID? {
        if case let .rule(id, _, _, _) = change.id.origin { return id }
        return nil
    }

    var destination: WorkInterval? {
        switch change.operation {
        case .absence: nil
        case .extra(_, _, let span), .replace(_, _, let span): span
        }
    }

    func validate() throws {
        guard modified.timeIntervalSinceReferenceDate.isFinite, revision > 0, revision < Int.max,
              !change.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw PlanError.invalidChange }
        switch (change.id.origin,change.operation) {
        case (.rule,.absence): break
        case let (.extra,.extra(title, color, span)), let (.rule,.replace(title, color, span)):
            let clock = WorkCalendar(timeZone: .gmt)
            guard color <= 0xffffff, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  abs(span.start.timeIntervalSinceReferenceDate) < 1e12,
                  abs(span.end.timeIntervalSinceReferenceDate) < 1e12,
                  (try? clock.civilBounds(in: span)) != nil
            else { throw PlanError.invalidChange }
        default: throw PlanError.invalidChange
        }
    }
}
