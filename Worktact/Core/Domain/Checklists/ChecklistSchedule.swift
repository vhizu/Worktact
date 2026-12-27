import Foundation

enum ChecklistIssue: Error, Equatable, Sendable {
    case malformed, invalidSchedule, duplicate, wrongTarget, stale, archived, unknownItem
    case missingRequired, alreadyClosed, tooEarly, inactive
}

/// Shift UUIDs are canonical occurrence handles supplied by the repository.
/// Manual invocations use the same operation UUID on retries. Each scheduled
/// slot survives edits to its clock and can occur at most once per civil day.
enum ChecklistSource: Hashable, Codable, Sendable {
    case manual(UUID)
    /// Explicit start from a reminder, scoped to this template and shift.
    case prompted(UUID)
    case shift(UUID)
    case scheduled(slot: UUID, day: LocalDay)

    var isAutomaticallyCreated: Bool {
        switch self {
        case .manual, .prompted: false
        case .shift, .scheduled: true
        }
    }
}

struct ChecklistKey: Hashable, Codable, Sendable {
    let profile: UUID
    let template: UUID
    let source: ChecklistSource
}

struct ChecklistSchedule: Equatable, Codable, Sendable {
    struct Slot: Identifiable, Equatable, Codable, Sendable {
        let id: UUID
        var time: WallTime
    }

    enum Rhythm: Equatable, Codable, Sendable {
        case every(days: Int)
        case weekdays([Int])
    }

    struct Due: Equatable, Sendable {
        let source: ChecklistSource
        /// A gap is returned for review rather than silently creating a task tomorrow.
        let resolution: WorkCalendar.ResolvedTime?
    }

    var zone: String
    var first: LocalDay
    var rhythm: Rhythm
    var slots: [Slot]

    @discardableResult
    func validate() throws -> WorkCalendar {
        guard TimeZone.supportsWorkIdentifier(zone), let zone = TimeZone(identifier: zone),
              !slots.isEmpty, Set(slots.map(\.id)).count == slots.count,
              Set(slots.map(\.time)).count == slots.count else { throw ChecklistIssue.invalidSchedule }
        switch rhythm {
        case .every(let days):
            guard days > 0 else { throw ChecklistIssue.invalidSchedule }
        case .weekdays(let list):
            guard !list.isEmpty, list.allSatisfy({ (1...7).contains($0) }), Set(list).count == list.count
            else { throw ChecklistIssue.invalidSchedule }
        }
        let clock = WorkCalendar(timeZone: zone)
        _ = try clock.dayInterval(on: first)
        return clock
    }

    /// The caller pages over civil dates. No unbounded calendar is materialized.
    func due(on day: LocalDay) throws -> [Due] {
        let calendar = try validate()
        guard day >= first else { return [] }
        switch rhythm {
        case .every(let days):
            guard let distance = first.distance(to: day) else { throw ChecklistIssue.invalidSchedule }
            if !distance.isMultiple(of: days) { return [] }
        case .weekdays(let list):
            guard let index = day.isoWeekday else { throw ChecklistIssue.invalidSchedule }
            if !list.contains(index) { return [] }
        }
        return try slots.sorted { a, b in
            (a.time.hour, a.time.minute, a.time.second) < (b.time.hour, b.time.minute, b.time.second)
        }.map { slot in
            try Task.checkCancellation()
            let source = ChecklistSource.scheduled(slot: slot.id, day: day)
            do { return Due(source: source, resolution: try calendar.resolve(slot.time, on: day)) }
            catch WorkCalendar.ResolutionError.nonexistentTime { return Due(source: source, resolution: nil) }
            catch WorkCalendar.ResolutionError.nonexistentDay { return Due(source: source, resolution: nil) }
        }
    }
}
