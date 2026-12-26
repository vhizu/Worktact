import Foundation

/// Only newly scheduled starts on or after this instant are automatic. This
/// boundary is independent of calendar anchors and of explicit history imports.
struct TrackingConsent: Codable, Equatable, Sendable {
    let profile: UUID
    let decidedAt: Date
    let firstStart: Date

    func validate() throws {
        guard decidedAt.timeIntervalSinceReferenceDate.isFinite, firstStart >= decidedAt,
              firstStart.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalidWindow }
    }
}

struct HistoryPreview: Equatable, Sendable {
    let profile: UUID
    let starts: WorkInterval
    let candidates: [PlannedPeriod]
    let warnings: [PlanWindow.Warning]

    enum Choice: Equatable, Sendable { case asPlanned, adjusted(WorkInterval) }
}

/// The caller supplies the bounded set of planned starts, existing records
/// with matching keys (even when corrected outside the window), and open shifts.
/// Persist changed records, the replay cursor and the audit in one transaction.
struct Attendance: Sendable {
    let profile: UUID
    let plan: PlanWindow
    let existing: [ActualShift]
    let policy: BreakPolicy

    private func missing() throws -> [PlannedPeriod] {
        var keys = Set<OccurrenceKey>()
        var ids = Set<UUID>()
        for shift in existing {
            try shift.validate()
            guard shift.profile == profile else { throw TrackingError.wrongProfile }
            guard ids.insert(shift.id).inserted else { throw TrackingError.duplicate }
            if let key = shift.planned?.id, !keys.insert(key).inserted { throw TrackingError.duplicate }
        }
        var planned = Set<OccurrenceKey>()
        var result: [PlannedPeriod] = []
        for item in plan.periods {
            guard item.id.profile == profile else { throw TrackingError.wrongProfile }
            guard planned.insert(item.id).inserted else { throw TrackingError.duplicate }
            if !keys.contains(item.id) { result.append(item) }
        }
        return result
    }

    func preview(starts: WorkInterval, now: Date) throws -> HistoryPreview {
        guard starts.end <= now else { throw TrackingError.invalidWindow }
        let rows = try missing().filter { starts.contains($0.span.start) }
        return HistoryPreview(profile: profile, starts: starts, candidates: rows, warnings: plan.warnings)
    }

    private func make(_ item: PlannedPeriod, source: ActualShift.Source,
                      corrected: WorkInterval? = nil, now: Date) throws -> ActualShift {
        let phase: ActualShift.Phase
        if let corrected {
            phase = .finished(corrected)
        } else if item.span.end <= now {
            phase = .finished(item.span)
        } else {
            phase = .working(start: item.span.start, deadline: item.span.end)
        }
        return try ActualShift(id: UUID(), profile: profile, zone: item.zone, planned: item,
                               source: source, phase: phase, policy: policy, now: now)
    }

    /// Only selected rows are proposed for insertion. Discarding a preview
    /// needs no compensating writes. Revalidation prevents accepting stale spans.
    func confirm(_ preview: HistoryPreview, choices: [OccurrenceKey: HistoryPreview.Choice],
                 now: Date) throws -> [ActualShift] {
        guard preview.profile == profile, preview.starts.end <= now,
              Set(choices.keys).isSubset(of: Set(preview.candidates.map(\.id))) else {
            throw TrackingError.outdatedPreview
        }
        let pending = try missing()
        let saved = Set(existing.compactMap { $0.planned?.id })
        let current = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0) })
        var result: [ActualShift] = []
        var seen = Set<OccurrenceKey>()
        for item in preview.candidates {
            guard let choice = choices[item.id], !saved.contains(item.id) else { continue }
            guard current[item.id] == item, preview.starts.contains(item.span.start),
                  seen.insert(item.id).inserted else { throw TrackingError.outdatedPreview }
            switch choice {
            case .asPlanned:
                result.append(try make(item, source: .confirmedHistory, now: now))
            case .adjusted(let corrected):
                result.append(try make(item, source: .confirmedHistory, corrected: corrected, now: now))
            }
        }
        return result
    }

    /// Return only changed values. Even with scheduling disabled, respect a
    /// previously agreed end of an open shift. Never reset its deadline.
    func changes(consent: TrackingConsent?, now: Date) throws -> [ActualShift] {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw TrackingError.invalid }
        let pending = try missing()
        var result: [ActualShift] = []
        for var shift in existing {
            let previous = shift.revision
            try shift.reconcile(at: now)
            if previous != shift.revision { result.append(shift) }
        }
        if let consent {
            try consent.validate()
            guard consent.profile == profile else { throw TrackingError.wrongProfile }
            for item in pending where item.span.start >= consent.firstStart && item.span.start <= now {
                result.append(try make(item, source: .automatic, now: now))
            }
        }
        return result
    }
}
