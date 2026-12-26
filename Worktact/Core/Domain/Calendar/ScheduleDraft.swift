import Foundation

/// Each mode retains its own unsaved edits. Only the currently selected
/// pattern enters a version. Nothing here has access to storage or tracking.
struct ScheduleDraft: Equatable, Sendable {
    enum Mode: String, CaseIterable, Sendable { case cycle, week, manual }
    enum Example: CaseIterable, Sendable { case twoTwo, threeThree, fiveTwo }
    let id: UUID
    var effective: LocalDay
    var anchor: LocalDay
    var mode = Mode.cycle
    var cycle: [[DaySlot]] = [[]]
    var week: [[DaySlot]] = Array(repeating: [], count: 7)
    var manual: [LocalDay: [DaySlot]] = [:]

    init(id: UUID = UUID(), effective: LocalDay, copying version: PlanVersion? = nil) {
        self.id = id
        self.effective = effective
        self.anchor = effective
        guard let version else { return }
        switch version.pattern {
        case let .cycle(date, days):
            anchor = date
            cycle = days
        case .weekly(let days):
            mode = .week
            week = days
        case .manual(let dates):
            mode = .manual
            manual = dates.filter { $0.key >= effective }
        }
    }

    mutating func fill(_ example: Example, with type: ShiftTypeSnapshot) {
        mode = .cycle
        let counts: (Int,Int) = switch example {
        case .twoTwo: (2,2)
        case .threeThree: (3,3)
        case .fiveTwo: (5,2)
        }
        cycle = (0..<counts.0).map { _ in [DaySlot(id: UUID(), type: type)] }
            + Array(repeating: [], count: counts.1)
    }

    mutating func moveDay(from: Int, to: Int) throws {
        guard mode == .cycle, cycle.indices.contains(from), cycle.indices.contains(to) else {
            throw PlanError.invalidChange
        }
        let day = cycle.remove(at: from)
        cycle.insert(day, at: to)
    }

    /// A shared edit affects matching slots of this draft only. A one-off
    /// variant gets a separate type ID and leaves the other slots untouched.
    mutating func useNewType(_ snapshot: ShiftTypeSnapshot) {
        func replaced(_ slots: [DaySlot]) -> [DaySlot] {
            slots.map { $0.type.typeID == snapshot.typeID ? DaySlot(id: $0.id, type: snapshot) : $0 }
        }
        cycle = cycle.map(replaced)
        week = week.map(replaced)
        manual = manual.mapValues(replaced)
    }

    func version() throws -> PlanVersion {
        let pattern: CalendarPattern<[DaySlot]>
        switch mode {
        case .cycle: pattern = .cycle(anchor: anchor, days: cycle)
        case .week: pattern = .weekly(mondayFirst: week)
        case .manual:
            guard manual.keys.allSatisfy({ $0 >= effective }) else { throw PlanError.invalidRange }
            pattern = .manual(manual.filter { !$0.value.isEmpty })
        }
        let version = PlanVersion(id: id, effective: effective, pattern: pattern)
        _ = try version.largestOffset()
        return version
    }
}

struct ScheduleProposal: Equatable, Sendable {
    let versions: [PlanVersion]
    let affectedSince: LocalDay
    let previewRange: WorkInterval
    let window: PlanWindow
    let replaced: Set<OccurrenceKey>
    let added: Set<OccurrenceKey>
    let conflicts: Set<OccurrenceKey>
    /// These overrides remain in storage for explicit review even if the new
    /// pattern no longer contains their original target.
    let unresolved: Set<OccurrenceKey>
    let untilExclusive: LocalDay?
}

enum ScheduleEdit: Sendable {
    case insert(PlanVersion)
    case revise(futureID: UUID, replacement: PlanVersion)
    case cancel(futureID: UUID)
}

extension PlanResolver {
    /// Existing history is immutable. A first rule may describe past *plans*
    /// without ever granting permission to create past facts.
    func propose(_ edit: ScheduleEdit, now: Date, through days: Int = 14,
                 otherProfiles: [PlannedPeriod] = []) throws -> ScheduleProposal {
        guard let tz = TimeZone(identifier: zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: tz)
        guard let today = calendar.localDay(containing: now), days > 0 else { throw PlanError.invalidRange }
        var next = versions
        let target: UUID?
        let incoming: PlanVersion?
        switch edit {
        case .insert(let value): target = nil; incoming = value
        case let .revise(id, value): target = id; incoming = value
        case .cancel(let id): target = id; incoming = nil
        }
        var affected: [LocalDay] = []
        if let target {
            guard let index = next.firstIndex(where: { $0.id == target }),
                  next[index].effective > today else { throw PlanError.invalidChange }
            affected.append(next.remove(at: index).effective)
        }
        if let incoming {
            guard versions.isEmpty || incoming.effective > today else { throw PlanError.invalidChange }
            guard !versions.contains(where: { $0.id == incoming.id }),
                  !next.contains(where: { $0.effective == incoming.effective }) else { throw PlanError.duplicate }
            _ = try incoming.largestOffset()
            next.append(incoming)
            affected.append(incoming.effective)
        }
        next.sort { $0.effective < $1.effective }
        guard let first = affected.min(), let last = affected.max() else { throw PlanError.invalidRange }
        let previewStart = incoming?.effective ?? first
        guard let limit = previewStart.adding(days: days),
              let span = try WorkInterval(start: calendar.dayInterval(on: previewStart).start,
                                          end: calendar.dayInterval(on: limit).start)
        else { throw PlanError.invalidRange }
        let before = try resolve(in: span)
        let proposed = PlanResolver(profile: profile, zone: zone, versions: next, changes: changes)
        let after = try proposed.resolve(in: span)
        guard otherProfiles.allSatisfy({ $0.id.profile != profile }) else { throw PlanError.wrongProfile }
        let conflicts = try PlanWindow.conflicts(in: after.periods + otherProfiles.filter { $0.span.overlaps(span) })
        let old = Set(before.periods.map(\.id))
        let new = Set(after.periods.map(\.id))
        let unresolved = Set(after.warnings.compactMap { warning -> OccurrenceKey? in
            guard case .missingTarget(let key) = warning else { return nil }
            return key
        })
        for change in changes where unresolved.contains(change.id) {
            if case .replace(_, _, let moved) = change.operation, moved.start <= now,
               !before.warnings.contains(.missingTarget(change.id)) {
                throw PlanError.invalidChange
            }
        }
        return ScheduleProposal(versions: next, affectedSince: first, previewRange: span,
                                window: after, replaced: old.subtracting(new),
                                added: new.subtracting(old), conflicts: conflicts, unresolved: unresolved,
                                untilExclusive: next.first { $0.effective > last }?.effective)
    }
}
