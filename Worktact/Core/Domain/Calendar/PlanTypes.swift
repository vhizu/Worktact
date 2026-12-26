import Foundation

/// A frozen shift type, copied into an effective rule. A slot keeps its own ID
/// even when the same type is selected twice on a single civil day.
struct ShiftTypeSnapshot: Codable, Equatable, Sendable {
    let typeID: UUID
    let versionID: UUID
    let name: String
    let colorRGB: UInt32
    let periods: [WallPeriod]

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !periods.isEmpty, colorRGB <= 0xFFFFFF,
              Set(periods.map(\.id)).count == periods.count else { throw PlanError.invalidType }
        try periods.forEach { try $0.validate() }
    }
}

struct WallPeriod: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let start: WallTime
    let end: WallTime
    let endDayOffset: Int

    func validate() throws {
        let a = (start.hour, start.minute, start.second)
        let b = (end.hour, end.minute, end.second)
        guard (0...3_660_000).contains(endDayOffset), endDayOffset > 0 || a < b
        else { throw PlanError.invalidPeriod }
    }
}

struct DaySlot: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let type: ShiftTypeSnapshot
}

struct PlanVersion: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let effective: LocalDay
    let pattern: CalendarPattern<[DaySlot]>

    func largestOffset() throws -> Int {
        try pattern.validate()
        var largest = 0
        func inspect(_ slots: [DaySlot], first: LocalDay?) throws {
            guard !slots.isEmpty else { return }
            guard let first else { throw PlanError.invalidRange }
            guard Set(slots.map(\.id)).count == slots.count else { throw PlanError.duplicate }
            var longest = 0
            for slot in slots {
                let type = slot.type
                try type.validate()
                for period in type.periods { longest = max(longest, period.endDayOffset) }
            }
            guard longest == 0 || first.adding(days: longest) != nil else { throw PlanError.invalidRange }
            largest = max(largest, longest)
        }
        // Check every occupied position, including those outside the preview.
        func recurring(_ values: [[DaySlot]], position: Int) throws {
            for (index, slots) in values.enumerated() where !slots.isEmpty {
                let delta = (index - position + values.count) % values.count
                try inspect(slots, first: effective.adding(days: delta))
            }
        }
        switch pattern {
        case let .cycle(anchor, values):
            guard let start = anchor.distance(to: effective) else { throw PlanError.invalidRange }
            try recurring(values, position: start % values.count)
        case .weekly(let values):
            guard let weekday = effective.isoWeekday else { throw PlanError.invalidRange }
            try recurring(values, position: weekday - 1)
        case .manual(let byDate):
            for (date, slots) in byDate { try inspect(slots, first: date) }
        }
        return largest
    }
}

struct OccurrenceKey: Hashable, Codable, Sendable {
    let profile: UUID
    let origin: Origin

    enum Origin: Hashable, Codable, Sendable {
        case rule(version: UUID, day: LocalDay, slot: UUID, period: UUID)
        case extra(UUID)
    }

    /// Canonical tie breaker for stable ordering and database uniqueness.
    var storageKey: String {
        switch origin {
        case let .rule(version, day, slot, period):
            let date = "\(day.year)-\(day.month)-\(day.day)"
            return "\(profile)/r/\(version)/\(date)/\(slot)/\(period)"
        case .extra(let id):
            return "\(profile)/x/\(id)"
        }
    }
}

struct PlannedPeriod: Identifiable, Codable, Equatable, Sendable {
    let id: OccurrenceKey
    let title: String
    let colorRGB: UInt32
    let span: WorkInterval
    let zone: String
    let typeVersion: UUID?
    let source: Source
    let repeatedStart: Date?
    let repeatedEnd: Date?

    enum Source: String, Codable, Sendable { case rule, extra, replacement }
}

enum PlanError: Error, Equatable {
    case duplicate, invalidType, invalidPeriod, invalidRange, unknownZone, wrongProfile, invalidChange
}

struct PlanChange: Identifiable, Codable, Equatable, Sendable {
    let id: OccurrenceKey
    let reason: String
    let operation: Operation

    enum Operation: Codable, Equatable, Sendable {
        case absence
        case replace(String, UInt32, WorkInterval)
        case extra(String, UInt32, WorkInterval)
    }
}
