import Foundation

/// A before/after comparison uses the same work, periods, currency and instant.
/// No mutation escapes this preview. The store still compares PayRevision.
struct PayFutureReview: Sendable {
    struct PremiumConflict: Error, Equatable, Sendable {
        let issues: [PayProjection.Conflict]
    }

    struct Unresolved: Equatable, Sendable {
        let conflict: PayProjection.Conflict
        let effective: Date
        let zone: String
    }

    struct Impact: Identifiable, Equatable, Sendable {
        let id: PayBook.Window
        let calendarNumber: Int
        let zone: String
        let last: LocalDay
        let before: PaySettlement?
        let after: PaySettlement?
        let earnedBefore: PaySettlement
        let earnedAfter: PaySettlement
        let adjustments: Int
        let retiredInputs: [PayInputs.Input]
        let predecessorInputs: [PayInputs.Input]
        let ongoing: Bool
        let priorConflicts: [PayProjection.Conflict]
        let unresolved: [Unresolved]

        var incomplete: Bool { before?.net == nil || after?.net == nil }

        func matches(_ other: Self) -> Bool {
            if self == other { return true }
            // With no expected end, a running shift can move both projections.
            // Require the same financial effect and no newly unknown amount.
            func sameEffect(_ key: KeyPath<PaySettlement, PayMoney?>) -> Bool {
                let a = before?[keyPath: key], b = after?[keyPath: key]
                let c = other.before?[keyPath: key], d = other.after?[keyPath: key]
                if a == c && b == d { return true }
                guard let a, let b, let c, let d, let first = try? b.amount.reportingDifference(a.amount),
                      let second = try? d.amount.reportingDifference(c.amount) else { return false }
                return first == second
            }
            return ongoing && other.ongoing && id == other.id
                && priorConflicts == other.priorConflicts && unresolved == other.unresolved
                && sameEffect(\.gross) && sameEffect(\.deductions) && sameEffect(\.net)
                && adjustments == other.adjustments && retiredInputs == other.retiredInputs
                && predecessorInputs == other.predecessorInputs
                && earnedBefore == earnedAfter && other.earnedBefore == other.earnedAfter
                && earnedBefore.paid == other.earnedBefore.paid
                && (earnedBefore.net == nil) == (other.earnedBefore.net == nil)
        }
    }

    let id: UUID
    let change: PayFutureChange
    let revision: PayRevision
    let asOf: Date
    let previous: PayTimeline.Version?
    let next: PayTimeline.Version?
    let impacts: [Impact]
    private let proposed: PayEvent

    var hasInputs: Bool { impacts.contains { !$0.retiredInputs.isEmpty || !$0.predecessorInputs.isEmpty } }
    var incomplete: Bool { impacts.isEmpty || impacts.contains(where: \.incomplete) }
    var ongoing: Bool { impacts.contains(where: \.ongoing) }
    var availabilityChanged: Bool { impacts.contains { $0.earnedBefore != $0.earnedAfter } }

    private static func load(_ page: PayPage, read: PayCorrectionRead,
                             day: LocalDay?, period: PayPeriodCalendar.Period?, at time: Date?) async throws -> PayPage {
        try Task.checkCancellation()
        let query = PayRequest(calendar: period?.calendar, day: day, currency: page.window.currency?.code,
                               valuation: time, inventory: time == nil ? .future : .adjacent)
        let loaded = try await read(page.profile.id, query)
        guard loaded.profile == page.profile, !loaded.profile.archived, loaded.revision == page.revision,
              loaded.book.sameSource(as: page.book), loaded.window.period == period, loaded.work.profile == page.profile.id,
              loaded.now >= page.now, time.map({ $0 == loaded.now }) ?? true
        else { throw PayFutureIssue.stale }
        return loaded
    }

    @concurrent static func prepare(page: PayPage, change: PayFutureChange,
                                    read: PayCorrectionRead) async throws -> Self {
        try await evaluate(page: page, change: change, id: UUID(), read: read)
    }

    @concurrent private static func evaluate(page input: PayPage, change: PayFutureChange, id: UUID,
                                             read: PayCorrectionRead) async throws -> Self {
        let page = try await refreshed(input, read: read)
        let (event, _) = try change.candidate(page: page, id: id)
        let active = page.book.timeline.active
        let previous = active.last { $0.effective < change.target.effective }
        let next = active.first { $0.effective > change.target.effective }
        let scope = try PayCorrectionPeriods(page: page, future: change, end: next?.effective)
        let impacts = try await comparePeriods(page: page, event: event, retiring: change.target.id,
                                                previous: previous, scope: scope, read: read)
        return Self(id: id, change: change, revision: page.revision, asOf: page.now,
                    previous: previous, next: next, impacts: impacts, proposed: event)
    }

    private static func refreshed(_ input: PayPage, read: PayCorrectionRead) async throws -> PayPage {
        let shown = input.window.period
        var day: LocalDay?
        if let shown, let calendar = input.window.calendar {
            let clock = try PayPostingTime.clock(calendar.zone)
            day = clock.localDay(containing: shown.range.start)
            guard day != nil else { throw PayFutureIssue.stale }
        }
        return try await load(input, read: read, day: day, period: shown, at: nil)
    }

    private static func comparePeriods(page: PayPage, event: PayEvent, retiring: UUID?,
                                       previous: PayTimeline.Version?, scope: PayCorrectionPeriods,
                                       read: PayCorrectionRead) async throws -> [Impact] {
        let shown = page.window.period
        var impacts = [Impact]()
        for item in scope.items {
            try Task.checkCancellation()
            let loaded: PayPage
            if item.period == shown {
                loaded = page
            } else {
                loaded = try await load(page, read: read, day: item.day, period: item.period, at: page.now)
            }
            var after = loaded.book
            guard try after.append(event) else { throw PayFutureIssue.stale }
            let counts = Dictionary(grouping: loaded.book.adjustments, by: \.period).mapValues(\.count)
            // A new gap in coverage may invalidate even a different currency's
            // estimate in a mixed period. Always price each currency separately.
            func codes(_ book: PayBook) -> Set<String> {
                Set(item.period.coverage.spans.flatMap { span in
                    book.timeline.slices(in: span).compactMap { $0.version?.rules.currency.code }
                })
            }
            for code in codes(page.book).union(codes(after)).sorted() {
                let currency = try PayCurrency(code)
                let bucket = loaded.book.registered(item.period, currency: currency)
                    ?? PayBucket(id: UUID(), calendar: item.period.calendar, first: item.period.first, currency: currency)
                let impact = try compare(page: loaded, item: item, retiring: retiring, previous: previous, after: after,
                                         bucket: bucket, adjustments: counts[bucket.id, default: 0])
                impacts.append(impact)
            }
        }
        try Task.checkCancellation()
        return impacts
    }

    private static func compare(page: PayPage, item: PayCorrectionPeriods.Item, retiring: UUID?,
                                previous: PayTimeline.Version?, after: PayBook, bucket: PayBucket,
                                adjustments: Int) throws -> Impact {
        func project(_ book: PayBook) throws -> PayProjection {
            try PayProjection(book: book, bucket: bucket, source: page.work, asOf: page.now,
                              diagnoseOverlaps: true)
        }
        let old = try project(page.book)
        let new = try project(after)
        let a = old.actual, b = new.actual
        // Before the first applicable version, empty actuals can switch
        // between "not priced" and zero. Never allow a priced fact to change.
        guard a.components.map(\.estimate) == b.components.map(\.estimate),
              a.components.map(\.conflict) == b.components.map(\.conflict),
              a.components.map(\.paid) == b.components.map(\.paid),
              a.milliseconds == b.milliseconds, a.uncovered == b.uncovered,
              a.settlement.paid == b.settlement.paid,
              a.components.isEmpty || a.settlement == b.settlement else { throw PayFutureIssue.actualChanged }
        let proposed = new.combined?.components.filter { $0.conflict != nil } ?? []
        if !proposed.isEmpty {
            // Component IDs survive copying a rule into a new version. The
            // first strict error can also hide a second, unrelated overlap.
            // Exempt only an unchanged conflict on a subset of the same hours.
            let prior = old.combined?.components.filter { $0.conflict != nil } ?? []
            let introduced = proposed.filter { part in
                !prior.contains { earlier in
                    earlier.version == part.version && earlier.conflict == part.conflict
                        && part.paid.excluding(earlier.paid).spans.isEmpty
                }
            }.compactMap(\.conflict)
            if !introduced.isEmpty { throw PremiumConflict(issues: introduced) }
        }
        if let failure = new.forecastIssue, failure != old.forecastIssue { throw PayCorrectionIssue.invalidAfter }

        func coverage(_ book: PayBook, _ version: UUID) -> [WorkInterval] {
            item.period.coverage.spans.flatMap { span in
                book.timeline.slices(in: span).filter { $0.version?.id == version }.map(\.interval)
            }
        }
        var retired = [PayInputs.Input]()
        if let retiring, !coverage(page.book, retiring).isEmpty {
            retired = page.book.factors(for: bucket, version: retiring)?.value.fields ?? []
        }
        var inherited = [PayInputs.Input]()
        if let previous, coverage(page.book, previous.id) != coverage(after, previous.id) {
            inherited = page.book.factors(for: bucket, version: previous.id)?.value.fields ?? []
        }
        let running = item.period.coverage.contains(page.now) && page.work.facts.contains { fact in
            if case .active = fact.stage { return true }
            return false
        }
        let unresolved = try new.conflicts.map { conflict in
            guard let rate = after.timeline.active.first(where: { $0.id == conflict.version })
            else { throw PayCorrectionIssue.invalidAfter }
            return Unresolved(conflict: conflict, effective: rate.effective, zone: rate.zone)
        }
        return Impact(id: PayBook.Window(calendar: bucket.calendar, first: bucket.first, currency: bucket.currency.code),
                      calendarNumber: item.number, zone: item.zone, last: item.period.last,
                      before: old.combined?.settlement, after: new.combined?.settlement,
                      earnedBefore: a.settlement, earnedAfter: b.settlement, adjustments: adjustments,
                      retiredInputs: retired, predecessorInputs: inherited, ongoing: running,
                      priorConflicts: old.conflicts, unresolved: unresolved)
    }

    @concurrent func event(page: PayPage, current: PayFutureChange, consent: PayFutureConsent,
                           read: PayCorrectionRead) async throws -> PayEvent {
        guard consent.authorizes(self) else { throw PayFutureIssue.unconfirmed }
        guard current == change, page.revision == revision else { throw PayFutureIssue.stale }
        let fresh = try await Self.evaluate(page: page, change: current, id: id, read: read)
        guard fresh.asOf >= asOf, fresh.previous == previous, fresh.next == next,
              fresh.impacts.count == impacts.count, zip(impacts, fresh.impacts).allSatisfy({ $0.matches($1) }),
              !page.book.timeline.active.contains(where: { $0.effective > asOf && $0.effective <= fresh.asOf })
        else { throw PayFutureIssue.stale }
        for calendar in page.book.calendars {
            guard try calendar.period(containing: asOf) == calendar.period(containing: fresh.asOf)
            else { throw PayFutureIssue.stale }
        }
        try Task.checkCancellation()
        return fresh.proposed
    }
}

extension PayFutureReview {
    /// Add a version after the timeline's current tail without retiring it.
    /// The editor compares actual work against the same forecast twice,
    /// first before confirmation, then immediately before posting.
    struct Addition: Sendable {
        let version: PayTimeline.Version
        let revision: PayRevision
        let asOf: Date
        let impacts: [Impact]
        fileprivate let event: PayEvent

        @concurrent func checkedEvent(page: PayPage, current: PayTimeline.Version,
                                      read: PayCorrectionRead) async throws -> PayEvent {
            guard version == current, page.revision == revision else { throw PayFutureIssue.stale }
            let fresh = try await PayFutureReview.adding(current, to: page, read: read, eventID: event.id)
            guard fresh.asOf >= asOf, fresh.impacts.count == impacts.count,
                  zip(impacts, fresh.impacts).allSatisfy({ $0.matches($1) }),
                  !page.book.timeline.active.contains(where: { $0.effective > asOf && $0.effective <= fresh.asOf })
            else { throw PayFutureIssue.stale }
            for calendar in page.book.calendars {
                guard try calendar.period(containing: asOf) == calendar.period(containing: fresh.asOf)
                else { throw PayFutureIssue.stale }
            }
            try Task.checkCancellation()
            return fresh.event
        }
    }

    @concurrent static func adding(_ version: PayTimeline.Version, to input: PayPage,
                                   read: PayCorrectionRead, eventID: UUID = UUID()) async throws -> Addition {
        let page = try await refreshed(input, read: read)
        guard version.effective > page.now else { throw PayFutureIssue.elapsed }
        let previous = page.book.timeline.active.last
        guard previous.map({ $0.effective < version.effective }) ?? true else { throw PayFutureIssue.order }
        guard page.profile.zone == version.zone else { throw PayFutureIssue.stale }
        let decision = PayTimeline.Change(id: eventID, recorded: page.now, retiring: nil,
                                          replacement: version, historicalReason: nil)
        let event = PayEvent(id: eventID, profile: page.profile.id, recorded: page.now, entry: .change(decision))
        var after = page.book
        guard try after.append(event) else { throw PayFutureIssue.stale }
        let scope = try PayCorrectionPeriods(page: page, addition: version.effective)
        let impacts = try await comparePeriods(page: page, event: event, retiring: nil,
                                               previous: previous, scope: scope, read: read)
        return Addition(version: version, revision: page.revision, asOf: page.now, impacts: impacts, event: event)
    }
}
