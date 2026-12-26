import Foundation

/// All identity changes happen on explicit edits, never while rendering a view.
struct BuilderDraft {
    let baseline: ScheduleDraft
    var schedule: ScheduleDraft
    private(set) var pendingTypes: [ShiftTypeSnapshot] = []
    private var suggestions = Set<UUID>()
    var cycleIndex = 0
    var weekIndex = 0
    var manualDay: LocalDay

    init(source: EditorSource, editing: PlanVersion?) {
        var start = source.today
        if let editing {
            start = editing.effective
        } else if !source.resolver.versions.isEmpty {
            let occupied = Set(source.resolver.versions.map(\.effective))
            while let next = start.adding(days: 1) {
                start = next
                if !occupied.contains(start) { break }
            }
        }
        let initial = ScheduleDraft(effective: start, copying: editing)
        baseline = initial
        schedule = initial
        manualDay = initial.manual.keys.min() ?? start
    }

    var dirty: Bool { schedule != baseline || !pendingTypes.isEmpty }

    /// Unused example types from a discarded preset must not populate the profile.
    var savedTypes: [ShiftTypeSnapshot] {
        let active: [[DaySlot]]
        switch schedule.mode {
        case .cycle: active = schedule.cycle
        case .week: active = schedule.week
        case .manual: active = Array(schedule.manual.values)
        }
        let referenced = Set(active.flatMap { $0.map(\.type.typeID) })
        return pendingTypes.filter { !suggestions.contains($0.typeID) || referenced.contains($0.typeID) }
    }

    var otherModeChanged: Bool {
        (schedule.mode != .cycle && (schedule.cycle != baseline.cycle || schedule.anchor != baseline.anchor))
            || (schedule.mode != .week && schedule.week != baseline.week)
            || (schedule.mode != .manual && schedule.manual != baseline.manual)
    }

    var empty: Bool {
        switch schedule.mode {
        case .cycle: schedule.cycle.allSatisfy(\.isEmpty)
        case .week: schedule.week.allSatisfy(\.isEmpty)
        case .manual: schedule.manual.values.allSatisfy(\.isEmpty)
        }
    }

    var slots: [DaySlot] {
        get {
            switch schedule.mode {
            case .cycle: schedule.cycle[cycleIndex]
            case .week: schedule.week[weekIndex]
            case .manual: schedule.manual[manualDay] ?? []
            }
        }
        set {
            switch schedule.mode {
            case .cycle: schedule.cycle[cycleIndex] = newValue
            case .week: schedule.week[weekIndex] = newValue
            case .manual: schedule.manual[manualDay] = newValue.isEmpty ? nil : newValue
            }
        }
    }

    /// Representative date for elapsed-time hints. The full preview uses the resolver.
    var sampleDay: LocalDay? {
        let effective = schedule.effective
        switch schedule.mode {
        case .manual: return manualDay
        case .week:
            guard let weekday = effective.isoWeekday else { return nil }
            return effective.adding(days: (weekIndex - (weekday - 1) + 7) % 7)
        case .cycle:
            guard let delta = schedule.anchor.distance(to: effective) else { return nil }
            let count = schedule.cycle.count
            return effective.adding(days: (cycleIndex - delta % count + count) % count)
        }
    }

    func catalog(_ source: EditorSource) -> [ShiftTypeSnapshot] {
        let updated = Set(pendingTypes.map(\.typeID))
        return pendingTypes + source.types.filter { !updated.contains($0.typeID) }
    }

    mutating func assign(_ type: ShiftTypeSnapshot, replacing id: UUID? = nil) {
        if let id {
            guard let index = slots.firstIndex(where: { $0.id == id }) else { return }
            slots[index] = DaySlot(id: id, type: type)
        } else {
            slots.append(DaySlot(id: UUID(), type: type))
        }
    }

    mutating func apply(_ snapshot: ShiftTypeSnapshot, to target: BuilderTypeTarget) {
        suggestions.remove(snapshot.typeID)
        pendingTypes.removeAll { $0.typeID == snapshot.typeID }
        pendingTypes.append(snapshot)
        switch target {
        case .add: assign(snapshot)
        case .copy(let id): assign(snapshot, replacing: id)
        case .shared: schedule.useNewType(snapshot)
        }
    }

    mutating func suggest(_ candidate: ShiftTypeSnapshot, source: EditorSource) -> ShiftTypeSnapshot {
        if let found = catalog(source).first(where: { known in
            known.name == candidate.name && known.periods.elementsEqual(candidate.periods) { a, b in
                a.start == b.start && a.end == b.end && a.endDayOffset == b.endDayOffset
            }
        }) { return found }
        suggestions.insert(candidate.typeID)
        pendingTypes.append(candidate)
        return candidate
    }

    mutating func reset(_ example: ScheduleDraft.Example?, using type: ShiftTypeSnapshot?) {
        cycleIndex = 0
        if let example, let type {
            schedule.fill(example, with: type)
        } else {
            schedule.cycle = [[]]
        }
    }

    mutating func removeDay() {
        guard schedule.cycle.count > 1 else { return }
        schedule.cycle.remove(at: cycleIndex)
        cycleIndex = min(cycleIndex, schedule.cycle.count - 1)
    }

    mutating func moveDay(to destination: Int) {
        guard schedule.mode == .cycle, schedule.cycle.indices.contains(destination) else { return }
        do {
            try schedule.moveDay(from: cycleIndex, to: destination)
            cycleIndex = destination
        } catch { return }
    }
}

enum BuilderTypeTarget {
    case add, copy(UUID), shared
}

struct BuilderTypeRequest: Identifiable {
    let id = UUID()
    let target: BuilderTypeTarget
    let initial: ShiftTypeSnapshot?
}

struct BuilderPeriod: Identifiable, Equatable {
    let id: UUID
    var start: WallTime
    var end: WallTime
    var offset: String

    init(_ value: WallPeriod) {
        id = value.id
        start = value.start
        end = value.end
        offset = String(value.endDayOffset)
    }

    static func example(from: Int, to: Int, days: Int = 0) -> Self? {
        guard let start = WallTime(hour: from), let end = WallTime(hour: to) else { return nil }
        return Self(WallPeriod(id: UUID(), start: start, end: end, endDayOffset: days))
    }

    var period: WallPeriod? {
        guard let offset = Int(offset) else { return nil }
        let result = WallPeriod(id: id, start: start, end: end, endDayOffset: offset)
        do {
            try result.validate()
            return result
        } catch { return nil }
    }
}

struct BuilderTypeDraft: Equatable {
    let typeID: UUID
    var name: String
    var color: UInt32
    var periods: [BuilderPeriod]

    init(_ request: BuilderTypeRequest) {
        let original = request.initial
        if case .shared = request.target, let original {
            typeID = original.typeID
        } else {
            typeID = UUID()
        }
        name = original?.name ?? ""
        color = original?.colorRGB ?? 0x287D75
        periods = original?.periods.map(BuilderPeriod.init)
            ?? [BuilderPeriod.example(from: 8, to: 20)].compactMap { $0 }
    }

    var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !periods.isEmpty && periods.allSatisfy { $0.period != nil }
    }

    func snapshot() throws -> ShiftTypeSnapshot {
        guard valid else { throw PlanError.invalidType }
        let result = ShiftTypeSnapshot(typeID: typeID, versionID: UUID(),
                                       name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                       colorRGB: color, periods: periods.compactMap(\.period))
        try result.validate()
        return result
    }
}

/// A preview is valid only for the exact submitted input, including the range.
struct BuilderQuery: Equatable, Sendable {
    enum Scope: Equatable, Sendable { case fortnight, month, day }
    let draft: ScheduleDraft
    let futureID: UUID?
    let scope: Scope
    let focus: LocalDay?
    let profiles: Set<UUID>
    let refresh: Int

    func edit() throws -> ScheduleEdit {
        let rule = try draft.version()
        if let futureID { return .revise(futureID: futureID, replacement: rule) }
        return .insert(rule)
    }
}
