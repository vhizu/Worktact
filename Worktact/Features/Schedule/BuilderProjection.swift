import Foundation

/// Keep resolver work and the read-only repository calls outside the form's body.
struct BuilderProjection: Sendable, Equatable {
    let query: BuilderQuery
    let proposal: ScheduleProposal
    let days: [PlanDay]
    let summary: PlanSummary
    let conflicts: Set<OccurrenceKey>
    let skipped: Set<OccurrenceKey>
    let repeated: Set<OccurrenceKey>
    let untilExclusive: LocalDay?

    static func load(_ query: BuilderQuery, source: EditorSource,
                     repository: any TrackingRepository) async throws -> Self {
        guard let zone = TimeZone(identifier: source.policy.zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: zone)
        let profile = source.policy.profile
        let proposal = try await repository.preview(query.edit(), policy: source.policy)
        try Task.checkCancellation()
        let start = max(query.draft.effective, source.today)
        let focus = query.focus ?? start
        let dates: [LocalDay]
        switch query.scope {
        case .fortnight:
            dates = (0..<14).compactMap { start.adding(days: $0) }
            guard dates.count == 14 else { throw PlanError.invalidRange }
        case .month:
            dates = (1...31).compactMap { LocalDay(year: focus.year, month: focus.month, day: $0) }
        case .day: dates = [focus]
        }
        guard let first = dates.first else { throw PlanError.invalidRange }
        let range = try calendar.span(starting: first, days: dates.count)
        let live = try await repository.page(for: query.profiles.union([profile]), range: range)
        try Task.checkCancellation()

        let projected: PlanWindow
        if range == proposal.previewRange {
            projected = proposal.window
        } else if range == proposal.additionalRange, let extra = proposal.additionalWindow {
            projected = extra
        } else {
            let resolver = PlanResolver(profile: profile, zone: source.policy.zone,
                                        versions: proposal.versions, changes: source.resolver.changes)
            projected = try resolver.resolve(in: range)
        }
        // EditorSource retains today's predecessors and upcoming rules only.
        // Use the calendar page for unchanged history at the start of a month.
        let today = try calendar.dayInterval(on: source.today).start
        let existing = live.plan.periods.filter { $0.id.profile == profile }
        var periods = projected.periods
        if range.start < today {
            if !source.resolver.versions.isEmpty {
                periods.removeAll { $0.span.start < today }
                periods += existing.filter { $0.span.start < today }
            } else {
                let ids = Set(periods.map(\.id))
                periods += existing.filter { $0.source == .extra && !ids.contains($0.id) }
            }
        }
        periods.sort {
            $0.span.start == $1.span.start ? $0.id.storageKey < $1.id.storageKey : $0.span.start < $1.span.start
        }
        let window = PlanWindow(periods: periods, absences: projected.absences, warnings: projected.warnings)
        let other = live.plan.periods.filter { $0.id.profile != profile }
        var conflicts = try PlanWindow.conflicts(in: periods + other, involving: profile)
        // Follow the transaction's treatment of open facts through their deadline.
        for shift in live.shifts {
            let span: WorkInterval?
            switch shift.phase {
            case .skipped: continue
            case .working(let start, let deadline): span = WorkInterval(start: start, end: deadline ?? range.end)
            case .finished(let elapsed): span = elapsed
            }
            guard let visible = span?.intersection(range) else { continue }
            for period in periods where period.id != shift.planned?.id && period.span.overlaps(visible) {
                conflicts.insert(period.id)
            }
        }
        conflicts.formUnion(proposal.conflicts)
        let days = try dates.map { day -> PlanDay in
            try Task.checkCancellation()
            do {
                let bounds = try calendar.dayInterval(on: day)
                return try PlanDay(id: day, bounds: bounds, periods: periods.filter { $0.span.overlaps(bounds) },
                                   summary: window.summary(in: bounds))
            } catch WorkCalendar.ResolutionError.nonexistentDay {
                return PlanDay(id: day, bounds: nil, periods: [], summary: .empty)
            }
        }
        let warnings = window.warnings + proposal.window.warnings + (proposal.additionalWindow?.warnings ?? [])
        var skipped = Set<OccurrenceKey>()
        var repeated = Set<OccurrenceKey>()
        for warning in warnings {
            switch warning {
            case .skippedTime(let id): skipped.insert(id)
            case .repeatedTime(let id): repeated.insert(id)
            case .missingTarget: continue
            }
        }
        let next = proposal.versions.first { $0.effective > query.draft.effective }
        return try Self(query: query, proposal: proposal, days: days, summary: window.summary(in: range),
                        conflicts: conflicts, skipped: skipped, repeated: repeated, untilExclusive: next?.effective)
    }
}
