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
    /// When a version moves, also preview the other boundary. Distant
    /// boundaries never cause every intervening year to be materialized.
    let additionalRange: WorkInterval?
    let additionalWindow: PlanWindow?
    /// Summarize the intervening pages separately instead of retaining years
    /// of IDs. Conflicts includes the first conflicting page as a witness.
    let interveningStartsAdded: Int
    let interveningStartsRemoved: Int
    let firstInterveningConflict: WorkInterval?
    let outsideConflict: WorkInterval?
    let checkedUntil: Date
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
                 peers: [PlanResolver] = [],
                 otherProfiles: (WorkInterval) throws -> [PlannedPeriod] = { _ in [] },
                 factConflicts: ([PlannedPeriod], WorkInterval) throws -> Set<OccurrenceKey> = { _,_ in [] }) throws -> ScheduleProposal {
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
        let previewStart = max(first, today)
        let span = try calendar.span(starting: previewStart, days: days)
        let additional = last > previewStart ? try calendar.span(starting: last, days: days) : nil
        let proposed = PlanResolver(profile: profile, zone: zone, versions: next, changes: changes)
        let after = try proposed.resolve(in: span)
        let extra = try additional.map { try proposed.resolve(in: $0) }
        let before = try resolve(in: span)
        var conflicts = Set<OccurrenceKey>()
        var old = Set(before.periods.map(\.id))
        var new = Set(after.periods.map(\.id))
        var checkedEdges = Set<OccurrenceKey>()
        func compare(_ window: PlanWindow, in range: WorkInterval) throws -> Set<OccurrenceKey> {
            let others = try otherProfiles(range).filter { $0.span.overlaps(range) }
            guard others.allSatisfy({ $0.id.profile != profile }) else { throw PlanError.wrongProfile }
            let plans = try PlanWindow.conflicts(in: window.periods + others, involving: profile)
            var result = try plans.union(factConflicts(window.periods, range))
            // A shift on the last preview day can overlap a different job
            // which starts only after midnight, beyond the visible window.
            for item in window.periods where item.span.end > range.end && checkedEdges.insert(item.id).inserted {
                var cursor = range.end
                while cursor < item.span.end {
                    try Task.checkCancellation()
                    let end = min(item.span.end, cursor.addingTimeInterval(28 * 86400))
                    guard let tail = WorkInterval(start: cursor, end: end) else { throw PlanError.invalidRange }
                    let rest = try proposed.resolve(in: tail).periods + otherProfiles(tail)
                    let collisions = rest.filter { $0.id != item.id && $0.span.overlaps(tail) }
                    if !collisions.isEmpty {
                        result.insert(item.id)
                        result.formUnion(collisions.map(\.id))
                    }
                    result.formUnion(try factConflicts([item], tail))
                    cursor = end
                }
            }
            return result
        }
        conflicts.formUnion(try compare(after, in: span))
        var startsAdded = 0
        var startsRemoved = 0
        var firstConflict: WorkInterval?
        if let additional, let extra {
            old.formUnion(try resolve(in: additional).periods.map(\.id))
            new.formUnion(extra.periods.map(\.id))
            conflicts.formUnion(try compare(extra, in: additional))
            var cursor = span.end
            while cursor < additional.start {
                try Task.checkCancellation()
                guard let origin = calendar.localDay(containing: cursor),
                      let distance = origin.distance(to: last), distance > 0 else { throw PlanError.invalidRange }
                let page = try calendar.span(starting: origin, days: min(28, distance))
                guard page.end > cursor, page.end <= additional.start else { throw PlanError.invalidRange }
                let previous = try resolve(in: page)
                let updated = try proposed.resolve(in: page)
                let earlier = Set(previous.periods.filter { page.contains($0.span.start) }.map(\.id))
                let later = Set(updated.periods.filter { page.contains($0.span.start) }.map(\.id))
                startsAdded += later.subtracting(earlier).subtracting(new).count
                startsRemoved += earlier.subtracting(later).subtracting(old).count
                let overlap = try compare(updated, in: page)
                if firstConflict == nil && !overlap.isEmpty {
                    conflicts.formUnion(overlap)
                    firstConflict = page
                }
                cursor = page.end
            }
        }
        // A finite manual rule can be checked in full even when the only
        // assignment is months after the visible preview. Include its tails.
        // Cancelling a future version can also expose a previous manual rule.
        let previous = versions.sorted { $0.effective < $1.effective }
        for rule in next {
            guard case .manual(let entries) = rule.pattern else { continue }
            for day in entries.keys.sorted() where day >= max(today, first) {
                try Task.checkCancellation()
                guard next.last(where: { $0.effective <= day })?.id == rule.id,
                      previous.last(where: { $0.effective <= day })?.id != rule.id else { continue }
                let visible = try calendar.dayInterval(on: day)
                let sample = try proposed.resolve(in: visible)
                let targets = sample.periods.filter {
                    guard case let .rule(version, origin, _, _) = $0.id.origin else { return false }
                    return version == rule.id && origin == day
                }
                guard !targets.isEmpty else { continue }
                let matches = try compare(sample, in: visible)
                if targets.contains(where: { matches.contains($0.id) }) { conflicts.formUnion(matches) }
            }
        }
        var outsideConflict: WorkInterval?
        var checkedUntil = additional?.end ?? span.end
        let until = next.first { $0.effective > last }?.effective
        if conflicts.isEmpty, let active = next.last(where: { $0.effective <= last }),
           previous.last(where: { $0.effective <= last })?.id != active.id {
            let windows = try proposed.reviewWindows(after: additional?.end ?? span.end, through: until,
                                                     rule: active, alongside: peers)
            search: for period in windows.spans {
                var cursor = period.start
                while cursor < period.end {
                    try Task.checkCancellation()
                    let end = min(period.end, cursor.addingTimeInterval(28 * 86400))
                    guard let page = WorkInterval(start: cursor, end: end) else { throw PlanError.invalidRange }
                    let sample = try proposed.resolve(in: page)
                    let overlap = try compare(sample, in: page)
                    if cursor <= checkedUntil { checkedUntil = max(checkedUntil, end) }
                    if let match = sample.periods.first(where: { overlap.contains($0.id) }) {
                        outsideConflict = match.span
                        conflicts.formUnion(overlap)
                        break search
                    }
                    cursor = end
                }
            }
        }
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
                                window: after, additionalRange: additional, additionalWindow: extra,
                                interveningStartsAdded: startsAdded, interveningStartsRemoved: startsRemoved,
                                firstInterveningConflict: firstConflict, outsideConflict: outsideConflict,
                                checkedUntil: checkedUntil,
                                replaced: old.subtracting(new),
                                added: new.subtracting(old), conflicts: conflicts, unresolved: unresolved,
                                untilExclusive: until)
    }
}

extension WorkCalendar {
    /// Resolve civil dates inside the window, avoiding a dependency on the
    /// existence of the following day (e.g. the dateline change in Apia).
    func span(starting first: LocalDay, days: Int) throws -> WorkInterval {
        guard days > 0, let last = first.adding(days: days - 1) else { throw PlanError.invalidRange }
        var left = first
        var right = last
        while left <= right {
            let start: Date
            do { start = try dayInterval(on: left).start }
            catch ResolutionError.nonexistentDay {
                guard let next = left.adding(days: 1) else { break }
                left = next
                continue
            }
            do {
                if let span = try WorkInterval(start: start, end: dayInterval(on: right).end) { return span }
                break
            } catch ResolutionError.nonexistentDay {
                guard let prior = right.adding(days: -1) else { break }
                right = prior
            }
        }
        throw PlanError.invalidRange
    }
}
