import Foundation

/// A work revision cannot detect the passage of time during a live shift.
/// Compare the effect of the edit at two instants, each with its own baseline.
struct PayFactorReview: Equatable, Sendable {
    private struct Effect: Equatable, Sendable {
        let prior: [Decimal?]
        let proposed: [Decimal?]
        let eligibility: [Set<PayMark>]
        let uncovered: [Bool]
        let versions: [UUID]
        let lines: [UUID]
        let missing: [PayMissing?]

        init(_ old: PayProjection.Totals, _ new: PayProjection.Totals) {
            func values(_ totals: PayProjection.Totals) -> [Decimal?] {
                let sums = totals.settlement
                return [sums.gross, sums.deductions, sums.net, sums.balance].map { $0?.amount.decimal }
            }
            func amounts(_ item: PayProjection.Totals) -> [Decimal?] {
                item.components.flatMap(\.estimate.lines).map { line in
                    if case let .calculated(money, _) = line.result { return money.amount.decimal }
                    return nil
                }
            }
            let all = (old.components + new.components).flatMap(\.estimate.lines)
            versions = (old.components + new.components).map(\.version.id)
            lines = all.map(\.id)
            missing = all.map { line in
                if case let .incomplete(issue) = line.result { return issue }
                return nil
            }
            prior = values(old) + amounts(old)
            proposed = values(new) + amounts(new)
            eligibility = [old.missingEligibility, new.missingEligibility]
            uncovered = [!old.uncovered.spans.isEmpty, !new.uncovered.spans.isEmpty]
        }

        func agrees(with fresh: Self, live: Bool) -> Bool {
            guard versions == fresh.versions, lines == fresh.lines, missing == fresh.missing,
                  eligibility == fresh.eligibility, uncovered == fresh.uncovered,
                  prior.count == fresh.prior.count, proposed.count == fresh.proposed.count else { return false }
            if self == fresh { return true }
            guard prior.count == proposed.count else { return false }
            func sameDirection(_ old: Decimal?, _ current: Decimal?) -> Bool {
                guard let old, let current else { return old == current }
                return old == current || (old > 0 && current > 0) || (old < 0 && current < 0)
            }
            for i in prior.indices {
                let a = prior[i], b = proposed[i], c = fresh.prior[i], d = fresh.proposed[i]
                if a == c && b == d { continue }
                // A premium can start on both sides even when the edit's delta
                // is constant. Check each side before comparing that delta.
                guard sameDirection(a, c), sameDirection(b, d) else { return false }
                guard let a, let b, let c, let d else {
                    // One side may become known by supplying a missing input.
                    guard live else { return false }
                    continue
                }
                let first = b - a, current = d - c
                if first == current { continue }
                // An explicit live calculation may keep accruing. It cannot
                // introduce, cancel or reverse any component's financial effect.
                guard live, sameDirection(first, current) else { return false }
            }
            return true
        }
    }

    let event: PayEvent
    let asOf: Date
    let active: Bool
    var allowAccrual = false
    private let actual: Effect
    private let combined: Effect?
    private let conflicts: [[PayProjection.Conflict]]
    private let issues: [PayProjection.ForecastIssue?]
    private let archive: [Bool]

    init(event: PayEvent, before: PayProjection, after: PayProjection, at date: Date, work: PayWorkSource) throws {
        guard case let .factors(input, bucket, _) = event.entry, event.profile == work.profile,
              before.bucket == bucket, after.bucket == bucket, before.period == after.period,
              event.recorded <= date else { throw PayCorrectionIssue.stale }
        try after.checkInputs(for: input.version)
        self.event = event
        asOf = date
        active = before.period.coverage.contains(date) && work.facts.contains {
            if case .active = $0.stage { return true }
            return false
        }
        actual = Effect(before.actual, after.actual)
        if let a = before.combined, let b = after.combined { combined = Effect(a, b) }
        else { combined = nil }
        conflicts = [before.conflicts, after.conflicts]
        issues = [before.forecastIssue, after.forecastIssue]
        archive = [before.archiveHistoryIncomplete, after.archiveHistoryIncomplete]
    }

    func verify(event recorded: PayEvent, before: PayProjection, after: PayProjection,
                at date: Date, work: PayWorkSource) throws {
        guard recorded.id == event.id, recorded.profile == event.profile, recorded.entry == event.entry,
              recorded.recorded >= asOf, date >= asOf else { throw PayCorrectionIssue.stale }
        let fresh = try Self(event: recorded, before: before, after: after, at: date, work: work)
        let live = active && fresh.active && allowAccrual
        guard active == fresh.active, conflicts == fresh.conflicts, issues == fresh.issues, archive == fresh.archive,
              actual.agrees(with: fresh.actual, live: live) else { throw PayCorrectionIssue.stale }
        switch (combined, fresh.combined) {
        case (nil, nil): return
        case let (old?, new?) where old.agrees(with: new, live: live): return
        default: throw PayCorrectionIssue.stale
        }
    }
}
