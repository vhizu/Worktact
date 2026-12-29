import Foundation

/// A command identifies the exact item seen by the person who initiated it.
/// A change of selected profile must never redirect a delayed button action.
struct ShiftTarget: Equatable, Sendable {
    let profile: UUID
    let id: UUID
    let revision: Int

    init(_ shift: ActualShift) {
        profile = shift.profile
        id = shift.id
        revision = shift.revision
    }

    func verify(_ shift: ActualShift, now: Date) throws {
        guard shift.profile == profile else { throw TrackingError.wrongProfile }
        guard shift.id == id, shift.revision == revision else { throw TrackingError.stale }
        guard now >= shift.modified else { throw TrackingError.invalid }
        guard case .working(_, let deadline) = shift.phase,
              deadline.map({ $0 > now }) ?? true else { throw TrackingError.inactive }
    }
}

struct ShiftMeter: Equatable, Sendable {
    enum Primary: Equatable, Sendable {
        case working(elapsed: TimeInterval, remaining: TimeInterval?)
        case resting(elapsed: TimeInterval, targetRemaining: TimeInterval?)
        case finished
    }

    let primary: Primary
    let progress: Double?
    let rest: RestSummary
    let elapsed: TimeInterval
    /// Unknown when an interrupted break still needs correction.
    let workSeconds: TimeInterval?
    let excludingUnpaidRest: IntervalSet?

    /// Present whole seconds as a partition. Keep the exact elapsed and paid
    /// intervals above for calculations, including subsecond corrections.
    var displayedWorkSeconds: TimeInterval? {
        ShiftDisplay.worked(elapsed: elapsed, rest: rest.allSeconds, exact: workSeconds)
    }

    init(_ shift: ActualShift, now: Date) throws {
        guard now >= shift.modified else { throw RestError.invalidTime }
        let bounds = try shift.bounds(at: now)
        let rest = try shift.rest.summary(in: bounds)
        self.rest = rest
        let span = shift.elapsed(at: now)
        let elapsed = span?.seconds ?? 0
        self.elapsed = elapsed
        if rest.needsCorrection == nil {
            workSeconds = max(0, elapsed - rest.allSeconds)
            excludingUnpaidRest = IntervalSet([span].compactMap { $0 }).excluding(rest.unpaid)
        } else {
            workSeconds = nil
            excludingUnpaidRest = nil
        }
        if bounds.end != nil {
            primary = .finished
            progress = 1
            return
        }
        guard case let .working(start, deadline) = shift.phase else { throw TrackingError.inactive }
        progress = deadline.map { min(1, max(0, elapsed / $0.timeIntervalSince(start))) }
        if let active = rest.active {
            let duration = now.timeIntervalSince(active.start)
            let kind = shift.rest.policy.kinds.first { $0.id == active.kindID }
            let remaining = kind?.targetSeconds.map { Double($0) - duration }
            primary = .resting(elapsed: duration, targetRemaining: remaining)
        } else {
            primary = .working(elapsed: elapsed, remaining: deadline?.timeIntervalSince(now))
        }
    }
}

/// The caller provides open shifts for every active profile, recent completed
/// rows and any linked facts for the bounded plan window, including skips.
struct ShiftOverview: Equatable, Sendable {
    let active: [ActualShift]
    let selected: ActualShift?
    let last: ActualShift?
    let currentPlan: [PlannedPeriod]
    let upcoming: PlannedPeriod?
    let profile: UUID
    let clockIssues: Set<UUID>

    /// Use the same caption in the selector and in the controls that
    /// remain visible after the selector has scrolled off screen.
    func actionOwner(for id: UUID, names: [UUID: String], titles: [UUID: String] = [:]) -> String? {
        guard let index = active.firstIndex(where: { $0.id == id }),
              let name = names[active[index].profile] else { return nil }
        // A literal profile name may already include a number. If any names
        // collide, prefix every row with its unique position in the same
        // chronological order. A changed set clears the explicit selection.
        var seen = Set<String>()
        for item in active {
            guard let label = names[item.profile] else { continue }
            let key = label.folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
            if !seen.insert(key).inserted { return "№ " + String(index + 1) + " · " + name }
        }
        // With no collision between running shifts, keep the profile
        // caption used elsewhere, including when only one shift remains.
        return titles[active[index].profile] ?? name
    }

    var needsSelection: Bool { active.count > 1 && selected == nil }
    var target: ShiftTarget? {
        guard let selected, !clockIssues.contains(selected.id) else { return nil }
        return ShiftTarget(selected)
    }

    init(profile preferred: UUID, selectedID: UUID?, shifts: [ActualShift],
         periods: [PlannedPeriod], now: Date) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalid }
        var issues = Set<UUID>()
        var keys = Set<OccurrenceKey>()
        var ids = Set<UUID>()
        var open: [ActualShift] = []
        var latest: (ActualShift, Date)?
        for var item in shifts {
            try item.validate()
            guard ids.insert(item.id).inserted else { throw TrackingError.duplicate }
            if let key = item.planned?.id, !keys.insert(key).inserted { throw TrackingError.duplicate }
            if item.modified > now {
                issues.insert(item.id)
            }
            try item.reconcile(at: now)
            switch item.phase {
            case .working: open.append(item)
            case .finished(let span):
                guard item.profile == preferred, span.end <= now else { continue }
                if let (previous, end) = latest {
                    if end > span.end || (end == span.end && previous.id.uuidString < item.id.uuidString) {
                        continue
                    }
                }
                latest = (item, span.end)
            case .skipped: break
            }
        }
        active = open.sorted {
            let a = $0.phase.start ?? .distantFuture
            let b = $1.phase.start ?? .distantFuture
            return a == b ? $0.id.uuidString < $1.id.uuidString : a < b
        }
        let chosen = open.count == 1 ? open.first : open.first { $0.id == selectedID }
        selected = chosen
        let scope = chosen?.profile ?? preferred
        profile = scope
        last = scope == preferred ? latest?.0 : nil
        clockIssues = issues
        var seen: [OccurrenceKey: PlannedPeriod] = [:]
        for row in periods where row.id.profile == scope && !keys.contains(row.id) {
            if let earlier = seen[row.id], earlier != row { throw TrackingError.duplicate }
            seen[row.id] = row
        }
        let future = seen.values.sorted { a, b in
            a.span.start == b.span.start ? a.id.storageKey < b.id.storageKey : a.span.start < b.span.start
        }
        currentPlan = future.filter { $0.span.contains(now) }
        upcoming = future.first { $0.span.start > now }
    }
}
