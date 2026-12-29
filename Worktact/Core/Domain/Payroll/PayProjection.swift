import Foundation

enum PayTrackingIssue: Error, Equatable, Sendable {
    case unfinishedBreaks(Set<UUID>)
}

/// The optional link is the stable occurrence key. A manually added fact can
/// stand alone. An edited fact can fall completely outside its original plan.
struct PayWorkSource: Sendable {
    struct Plan: Sendable {
        let link: String
        var intervals: [WorkInterval]

        init(link: String, interval: WorkInterval) {
            self.link = link
            intervals = [interval]
        }
    }

    struct Fact: Sendable {
        enum Stage: Sendable {
            case cancelled
            case closed(PayClock.Work)
            case active(start: Date, expectedEnd: Date?, breaks: [PayClock.Rest])
        }
        let id: UUID
        let link: String?
        let stage: Stage
        var shiftType: PayShiftIdentity = .untyped
    }

    let profile: UUID
    var plans: [Plan]
    let facts: [Fact]
    var pendingBreaks: Set<UUID> = []
    var historyOnly = false
    var availability = ProfileAvailability()

    mutating func applyAvailability(archived: Bool, gaps: [ProfileArchiveGap]) throws {
        let calendar = try ProfileAvailability(archived: archived, gaps: gaps)
        historyOnly = archived
        availability = calendar
        // Split the occurrence's time, never its identity. A linked fact
        // suppresses every remaining fragment of the same planned shift.
        var seen = Set<String>()
        plans = try plans.compactMap { plan in
            try Task.checkCancellation()
            guard !plan.link.isEmpty, seen.insert(plan.link).inserted else { throw PayBook.Issue.duplicate }
            var filtered = plan
            filtered.intervals = plan.intervals.flatMap(calendar.portions)
            return filtered.intervals.isEmpty ? nil : filtered
        }
    }

    enum Origin: Hashable, Sendable {
        case fact(UUID)
        case plan(String)
    }

    func work(at now: Date, observe: (Origin, PayClock.Work, Bool) throws -> Void = { _, _, _ in }) throws
      -> (actual: [PayClock.Work], future: [PayClock.Work]) {
        guard pendingBreaks.isEmpty else { throw PayTrackingIssue.unfinishedBreaks(pendingBreaks) }
        var actual: [PayClock.Work] = []
        var future: [PayClock.Work] = []
        var identities = Set<UUID>()
        var linked = Set<String>()
        var planned = Set<String>()
        for fact in facts {
            try Task.checkCancellation()
            guard identities.insert(fact.id).inserted else { throw PayBook.Issue.duplicate }
            if let key = fact.link {
                guard !key.isEmpty, linked.insert(key).inserted else { throw PayBook.Issue.duplicate }
            }
            switch fact.stage {
            case .cancelled: continue
            case .closed(let work):
                guard work.interval.end <= now else { throw PayBook.Issue.invalidTime }
                try observe(.fact(fact.id), work, false)
                actual.append(work)
            case let .active(start, end, breaks):
                guard start <= now, end.map({ $0 > now }) ?? true else { throw PayBook.Issue.invalidTime }
                if let done = WorkInterval(start: start, end: now) {
                    let work = PayClock.Work(interval: done, breaks: breaks)
                    try observe(.fact(fact.id), work, false)
                    actual.append(work)
                } else if !breaks.isEmpty || start != now {
                    throw PayBook.Issue.invalidTime
                }
                if !historyOnly, let end, let remainder = WorkInterval(start: now, end: end) {
                    for part in availability.portions(of: remainder) {
                        let work = PayClock.Work(interval: part, breaks: [])
                        try observe(.fact(fact.id), work, true)
                        future.append(work)
                    }
                }
            }
        }
        for plan in plans where !historyOnly {
            try Task.checkCancellation()
            guard !plan.link.isEmpty, planned.insert(plan.link).inserted else { throw PayBook.Issue.duplicate }
            guard !linked.contains(plan.link) else { continue }
            for part in plan.intervals {
                guard let remainder = WorkInterval(start: max(now, part.start), end: part.end) else { continue }
                let work = PayClock.Work(interval: remainder, breaks: [])
                try observe(.plan(plan.link), work, true)
                future.append(work)
            }
        }
        return (actual, future)
    }
}

struct PayProjection: Sendable {
    struct Conflict: Equatable, Sendable {
        let version: UUID
        let error: PayError
        let labels: [String]
        let titles: [String]
        let forecast: Bool

        init(version: PayTimeline.Version, error: PayError, components: [UUID], forecast: Bool) {
            self.version = version.id
            self.error = error
            self.forecast = forecast
            let raw = Dictionary(uniqueKeysWithValues: version.labels.map { ($0.component, $0.text) })
            let names = version.componentTitles
            labels = components.compactMap { raw[$0] }
            titles = components.compactMap { names[$0] }
        }

        var negativeBasis: Bool {
            if case .negativeBasis = error { return true }
            return false
        }
    }

    struct Component: Sendable {
        let version: PayTimeline.Version
        let coverage: IntervalSet
        let paid: IntervalSet
        let estimate: PayEstimate
        var conflict: Conflict?
    }

    struct Totals: Sendable {
        let components: [Component]
        let milliseconds: Int64
        let uncovered: IntervalSet
        let missingEligibility: Set<PayMark>
        let estimate: PayEstimate
        let settlement: PaySettlement

        var hourlyAverage: Decimal? {
            guard milliseconds > 0, let earned = settlement.gross else { return nil }
            return earned.amount.decimal * 3_600_000 / Decimal(milliseconds)
        }
    }

    let bucket: PayBucket
    let period: PayPeriodCalendar.Period
    let actual: Totals
    let combined: Totals?
    enum ForecastIssue: Equatable, Sendable {
        case archived
        case clock(PayClock.Issue)
        case calculation(PayError)
        case calendar(WorkCalendar.ResolutionError)
        case schedule(PlanError)
    }

    let forecastIssue: ForecastIssue?
    let archiveHistoryIncomplete: Bool
    var forecastOverlap: Bool { forecastIssue == .clock(.overlappingInputs) }
    let remainingGross: PayMoney?

    var conflicts: [Conflict] {
        let actualConflicts = actual.components.compactMap(\.conflict)
        let forecastConflicts = combined?.components.compactMap(\.conflict) ?? []
        return actualConflicts + forecastConflicts.filter { next in
            !actualConflicts.contains { $0.version == next.version && $0.error == next.error }
        }
    }

    /// Rechecking an edited version must still allow independent repairs to
    /// other versions. Unresolved sums in the preview are always unknown.
    func checkInputs(for version: UUID) throws {
        if let conflict = conflicts.first(where: { $0.version == version }) {
            throw conflict.error
        }
        if case .calculation(let failure) = forecastIssue { throw failure }
    }

    /// Forecast equals the combined period estimate less the earned estimate,
    /// including their original rounding. A fixed line cannot be earned twice.
    init(book: PayBook, bucket: PayBucket, source: PayWorkSource, asOf now: Date,
         diagnoseOverlaps: Bool = false, reportingNegativeBasis: Bool = false) throws {
        guard source.profile == book.profile else { throw PayBook.Issue.wrongProfile }
        try Task.checkCancellation()
        guard now.timeIntervalSinceReferenceDate.isFinite,
              book.lastDate.map({ $0 <= now }) ?? true,
              let credit = book.credits[bucket.calendar] else { throw PayBook.Issue.invalidTime }
        let period = try book.period(for: bucket)
        if let known = book.registered(period, currency: bucket.currency), known != bucket {
            throw PayBook.Issue.unknownPeriod
        }
        if let stored = book.buckets[bucket.id], stored != bucket { throw PayBook.Issue.unknownPeriod }
        let work = try source.work(at: now)
        let scoped = try Self.scoped(work.actual, in: period.coverage)
        let paid = try PayClock.paidTime(scoped)
        self.bucket = bucket
        self.period = period
        archiveHistoryIncomplete = source.availability.incomplete(in: period.range)
        let due = credit == .beginning ? period.range.start : period.range.end
        let active = source.availability.active(at: due, fromLeft: credit == .end)
        let context = Evaluation(book: book, bucket: bucket, period: period, credit: credit,
                                 activeAtCredit: active, now: now, diagnoseOverlaps: diagnoseOverlaps,
                                 reportingNegativeBasis: reportingNegativeBasis || diagnoseOverlaps)
        actual = try context.calculate(paid: paid, forecast: false)
        if source.historyOnly {
            combined = nil
            forecastIssue = .archived
            remainingGross = nil
            return
        }
        if now >= period.range.end {
            combined = actual
            forecastIssue = nil
            remainingGross = actual.settlement.gross.map { PayMoney(amount: .zero, currency: $0.currency) }
            return
        }
        do {
            let all = try PayClock.paidTime(scoped + Self.scoped(work.future, in: period.coverage))
            let forecast = try context.calculate(paid: all, forecast: true)
            let remaining: PayMoney?
            if let end = forecast.settlement.gross, let earned = actual.settlement.gross {
                remaining = try PayMoney(amount: end.amount.reportingDifference(earned.amount), currency: bucket.currency)
            } else {
                remaining = nil
            }
            combined = forecast
            remainingGross = remaining
            forecastIssue = nil
        } catch let issue as PayClock.Issue {
            combined = nil
            forecastIssue = .clock(issue)
            remainingGross = nil
        } catch let issue as PayError {
            combined = nil
            forecastIssue = .calculation(issue)
            remainingGross = nil
        } catch let issue as WorkCalendar.ResolutionError {
            combined = nil
            forecastIssue = .calendar(issue)
            remainingGross = nil
        } catch let issue as PlanError {
            combined = nil
            forecastIssue = .schedule(issue)
            remainingGross = nil
        }
    }

    private static func scoped(_ source: [PayClock.Work], in period: IntervalSet) throws -> [PayClock.Work] {
        var result = [PayClock.Work]()
        for item in source {
            let spans = period.clipped(to: item.interval).spans
            guard !spans.isEmpty else { continue }
            // Validate the complete break record before clipping can hide an invalid endpoint.
            if !item.breaks.isEmpty { _ = try PayClock.paidTime([item]) }
            for span in spans {
                let clipped = item.breaks.compactMap { pause -> PayClock.Rest? in
                    guard let rest = pause.interval.intersection(span) else { return nil }
                    return .init(interval: rest, paid: pause.paid)
                }
                result.append(.init(interval: span, breaks: clipped))
            }
        }
        return result
    }

    private struct Evaluation {
        let book: PayBook
        let bucket: PayBucket
        let period: PayPeriodCalendar.Period
        let credit: PayCredit
        let activeAtCredit: Bool?
        let now: Date
        let diagnoseOverlaps: Bool
        let reportingNegativeBasis: Bool

        func calculate(paid: IntervalSet, forecast: Bool) throws -> Totals {
            let currency = bucket.currency
            let slices = period.coverage.spans.flatMap { book.timeline.slices(in: $0) }
            let owner = credit == .beginning ? slices.first?.version?.id : slices.last?.version?.id
            let due = credit == .beginning ? period.range.start : period.range.end
            var gaps = [WorkInterval]()
            var pieces = [UUID: [WorkInterval]]()
            for slice in slices {
                if let version = slice.version {
                    if version.rules.currency == currency {
                        pieces[version.id, default: []].append(slice.interval)
                    }
                } else {
                    gaps += paid.clipped(to: slice.interval).spans
                }
            }

            var components = [Component]()
            var paidTime: Int64 = 0
            var missing = Set<PayMark>()
            for version in book.timeline.active {
                try Task.checkCancellation()
                guard let windows = pieces[version.id] else { continue }
                guard forecast || windows.contains(where: { $0.start <= now }) else { continue }
                let bounds = IntervalSet(windows)
                let spans = IntervalSet(bounds.spans.flatMap { paid.clipped(to: $0).spans })
                let inputs = book.factors(for: bucket, version: version.id)?.value
                var eligibility = try inputs?.eligibility(paid: spans) ?? [:]
                let flags = Set(PayCheckField.fields(version.rules).compactMap { key -> PayMark? in
                    if case let .eligibility(mark) = key, eligibility[mark] == nil, !spans.spans.isEmpty { return mark }
                    return nil
                })
                missing.formUnion(flags)
                var facts = PayFacts()
                facts.unknownMarks = flags
                for mark in flags { eligibility[mark] = IntervalSet([]) }
                facts.segments = try PayClock.segments(spans, version: version, eligibility: eligibility)
                for span in spans.spans {
                    paidTime += try PayClock.instant(span.end) - PayClock.instant(span.start)
                }
                facts.creditFullPeriod = version.id == owner && (forecast || now >= due) ? activeAtCredit : false
                let hasFuture = bounds.spans.contains { $0.end > now }
                try inputs?.apply(to: &facts, forecast: forecast && hasFuture)
                do {
                    let estimate = try PayCalculator(snapshot: version)
                        .calculate(facts, reportingNegativeBasis: reportingNegativeBasis)
                    var part = Component(version: version, coverage: bounds, paid: spans, estimate: estimate)
                    if let row = estimate.lines.first(where: { $0.result == .incomplete(.negativeBasis) }) {
                        part.conflict = Conflict(version: version, error: .negativeBasis(row.id),
                                                 components: [row.id], forecast: forecast)
                    }
                    components.append(part)
                } catch PayError.overlappingPremiums(let ids) where diagnoseOverlaps {
                    // Keep the exact paid intervals and the posted payments.
                    // Never guess an order or substitute a zero for unknown pay.
                    let conflict = Conflict(version: version, error: .overlappingPremiums(ids),
                                            components: ids, forecast: forecast)
                    let unknown = PayEstimate(appliedVersion: version, lines: [], base: nil,
                                              gross: nil, deducted: nil, net: nil)
                    components.append(Component(version: version, coverage: bounds, paid: spans,
                                                estimate: unknown, conflict: conflict))
                }
            }
            func sum(_ field: KeyPath<PayEstimate, PayMoney?>) throws -> PayMoney? {
                // Before the first priced instant there is no earned base
                // yet. No rule at all is different from a future rule.
                guard (!components.isEmpty || (!forecast && !pieces.isEmpty)), gaps.isEmpty else { return nil }
                var total = PayNumber.zero
                for part in components {
                    guard let money = part.estimate[keyPath: field] else { return nil }
                    guard money.currency == currency else { throw PayBook.Issue.wrongCurrency }
                    total = try total.adding(money.amount)
                }
                return PayMoney(amount: total, currency: currency)
            }
            let estimate = try PayEstimate(appliedVersion: nil, lines: [], base: sum(\.base),
                                            gross: sum(\.gross), deducted: sum(\.deducted), net: sum(\.net))
            let settlement = try PaySettlement(period: bucket.id, currency: currency, actual: estimate,
                adjustments: book.adjustments.filter { $0.period == bucket.id },
                payments: book.receipts.map(\.payment).filter { $0.amount.currency == currency },
                otherUnallocated: book.omitted[currency.code] ?? .zero)
            return Totals(components: components, milliseconds: paidTime, uncovered: IntervalSet(gaps),
                          missingEligibility: missing, estimate: estimate, settlement: settlement)
        }
    }
}
