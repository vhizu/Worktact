import Foundation

struct PayCorrectionReview: Sendable {
    struct Amounts: Equatable, Sendable {
        let actual: PaySettlement
        let forecast: PaySettlement?
        let milliseconds: Int64
        let estimates: [PayEstimate]
        let uncovered: Bool
        let conflicts: [PayProjection.Conflict]

        init(_ value: PayProjection, asOf date: Date) throws {
            guard value.forecastIssue == nil, let combined = value.combined else {
                throw PayBook.Issue.invalidInputs
            }
            actual = value.actual.settlement
            conflicts = value.conflicts
            forecast = value.period.range.end > date ? combined.settlement : nil
            milliseconds = value.actual.milliseconds
            estimates = value.actual.components.map(\.estimate)
            uncovered = !value.actual.uncovered.spans.isEmpty
        }

        var incomplete: Bool {
            actual.net == nil || (forecast.map { $0.net == nil } ?? false)
        }

        func sameAvailability(as other: Amounts) -> Bool {
            func mask(_ value: PaySettlement) -> [Bool] {
                [value.gross != nil, value.net != nil, value.deductions != nil, value.balance != nil]
            }
            return conflicts == other.conflicts && uncovered == other.uncovered && mask(actual) == mask(other.actual)
                && forecast.map(mask) == other.forecast.map(mask)
        }

        var hasAmounts: Bool {
            let totals = [actual.gross, actual.deductions, actual.paid, forecast?.gross, forecast?.deductions]
            if totals.contains(where: {
                if let money = $0 { return money.amount != .zero }
                return false
            }) { return true }
            return estimates.contains { estimate in
                estimate.lines.contains { line in
                    if case let .calculated(amount, _) = line.result { return amount.amount != .zero }
                    return false
                }
            }
        }
    }

    struct Impact: Identifiable, Equatable, Sendable {
        let id: PayBook.Window
        let calendarNumber: Int
        let zone: String
        let last: LocalDay
        let range: WorkInterval
        let before: Amounts
        let after: Amounts
        let previousInputs: [PayInputs.Input]
        let adjustments: Int
        let ongoing: Bool
    }

    let id = UUID()
    let draft: PayCorrectionDraft
    let asOf: Date
    let replacement: PayTimeline.Version
    let end: Date?
    let impacts: [Impact]
    let hasInputs: Bool
    let hasAmounts: Bool
    let incomplete: Bool
    var ongoing: Bool { impacts.contains(where: \.ongoing) }
    var hasConflicts: Bool { impacts.contains { !$0.before.conflicts.isEmpty } }

    private init(draft: PayCorrectionDraft, date: Date, replacement: PayTimeline.Version,
                 end: Date?, impacts: [Impact]) {
        self.draft = draft
        self.asOf = date
        self.replacement = replacement
        self.end = end
        self.impacts = impacts
        hasInputs = impacts.contains { !$0.previousInputs.isEmpty }
        hasAmounts = impacts.contains { $0.before.hasAmounts || $0.adjustments > 0 }
        incomplete = impacts.contains { $0.after.incomplete }
    }

    private static func candidate(_ draft: PayCorrectionDraft, replacement: PayTimeline.Version,
                                  page: PayPage, recorded: Date) throws -> (PayEvent, PayBook) {
        guard recorded >= page.now else { throw PayCorrectionIssue.stale }
        let change = PayTimeline.Change(id: draft.id, recorded: recorded, retiring: draft.target?.id,
                                        replacement: replacement, historicalReason: draft.reason)
        let event = PayEvent(id: draft.id, profile: page.profile.id, recorded: recorded, entry: .change(change))
        var after = page.book
        guard try after.append(event) else { throw PayCorrectionIssue.stale }
        return (event, after)
    }

    /// Every valuation uses the original screen's time and the same work
    /// snapshot for both recipes. No projection writes to either ledger.
    @concurrent static func prepare(page: PayPage, draft: PayCorrectionDraft,
                                    read: PayCorrectionRead? = nil) async throws -> Self {
        try await evaluate(page: page, draft: draft, read: read, at: page.now)
    }

    @concurrent private static func evaluate(page: PayPage, draft: PayCorrectionDraft,
                                             read: PayCorrectionRead?, at valuation: Date) async throws -> Self {
        try Task.checkCancellation()
        let version = try draft.proposal(on: page)
        let end = draft.end(in: page.book)
        let source: PayPage
        if page.book.tail != nil, let read {
            let request = PayRequest(calendar: page.window.calendar?.id, day: page.window.period?.first,
                                     currency: page.window.currency?.code, valuation: page.now, inventory: .future)
            source = try await read(page.profile.id, request)
            guard source.revision == page.revision, source.profile == page.profile,
                  source.window.period == page.window.period, source.now == page.now,
                  source.book.sameSource(as: page.book) else { throw PayCorrectionIssue.stale }
        } else { source = page }
        let (event, _) = try candidate(draft, replacement: version, page: source, recorded: page.now)
        let scope = try PayCorrectionPeriods(page: source, start: version.effective, end: end)
        var impacts: [Impact] = []

        for item in scope.items {
            try Task.checkCancellation()
            let period = item.period
            let loaded: PayPage
            if let read {
                // A first rate has no registered currency yet. Ask for the
                // work in this period independently of the proposed currency.
                let request = PayRequest(calendar: period.calendar, day: item.day, currency: page.window.currency?.code,
                                         valuation: valuation)
                loaded = try await read(page.profile.id, request)
            } else {
                guard period == page.window.period else { throw PayCorrectionIssue.missingPage }
                loaded = page
            }
            guard loaded.profile == page.profile, loaded.revision == page.revision,
                  loaded.book.sameSource(as: page.book), loaded.window.period == period,
                  loaded.work.profile == page.profile.id else { throw PayCorrectionIssue.stale }

            let counts = Dictionary(grouping: loaded.book.adjustments, by: \.period).mapValues(\.count)
            var after = loaded.book
            guard try after.append(event) else { throw PayCorrectionIssue.stale }
            var codes = Set([version.rules.currency.code])
            if draft.target == nil {
                // Filling a previously unpriced gap can also make the other
                // currency's totals in a mixed period known for the first time.
                for span in period.coverage.spans {
                    for slice in page.book.timeline.slices(in: span) {
                        if let code = slice.version?.rules.currency.code { codes.insert(code) }
                    }
                }
            }
            for code in codes.sorted() {
                let currency = try PayCurrency(code)
                let bucket = loaded.book.registered(period, currency: currency)
                    ?? PayBucket(id: UUID(), calendar: period.calendar, first: period.first, currency: currency)
                func value(_ book: PayBook, failure: PayCorrectionIssue) throws -> Amounts {
                    do {
                        let priced = try PayProjection(book: book, bucket: bucket, source: loaded.work, asOf: valuation,
                                                       diagnoseOverlaps: draft.target != nil && draft.reviewConflicts)
                        return try Amounts(priced, asOf: valuation)
                    } catch is CancellationError { throw CancellationError() }
                    catch { throw failure }
                }
                let before = try value(loaded.book, failure: .invalidBefore)
                let proposed = try value(after, failure: .invalidAfter)
                // A repair may leave a separate, unchanged conflict in another
                // version. It must resolve the target and introduce no new one.
                guard proposed.conflicts.allSatisfy({ before.conflicts.contains($0) && $0.version != version.id })
                else { throw PayCorrectionIssue.invalidAfter }
                guard before.actual.paid == proposed.actual.paid else { throw PayCorrectionIssue.stale }
                let fields = draft.target.flatMap { loaded.book.factors(for: bucket, version: $0.id) }?.value.fields
                let key = PayBook.Window(calendar: period.calendar, first: period.first, currency: code)
                let running = period.coverage.contains(valuation) && loaded.work.facts.contains { fact in
                    if case .active = fact.stage { return true }
                    return false
                }
                impacts.append(Impact(id: key, calendarNumber: item.number, zone: item.zone, last: period.last,
                                      range: period.range,
                                      before: before, after: proposed, previousInputs: fields ?? [],
                                      adjustments: counts[bucket.id, default: 0], ongoing: running))
            }
        }
        try Task.checkCancellation()
        if impacts.contains(where: { !$0.before.conflicts.isEmpty }) {
            guard let target = draft.target,
                  impacts.contains(where: { $0.before.conflicts.contains { $0.version == target.id } })
            else { throw PayCorrectionIssue.invalidBefore }
        }
        return Self(draft: draft, date: page.now, replacement: version, end: end, impacts: impacts)
    }

    /// Re-read and reprice before handing a single append-only event to the
    /// host. The host still checks PayRevision in the write transaction.
    @concurrent func event(page: PayPage, current: PayCorrectionDraft, consent: PayCorrectionConsent,
                           recorded: Date, read: PayCorrectionRead? = nil) async throws -> PayEvent {
        guard consent.authorizes(self) else { throw PayCorrectionIssue.unconfirmed }
        guard current == draft, page.now == asOf, page.revision == draft.revision,
              recorded >= asOf else { throw PayCorrectionIssue.stale }
        // A newly earned salary or a new civil period needs a fresh review,
        // even when no one has written another ledger event in the meantime.
        if impacts.contains(where: {
            ($0.range.start > asOf && $0.range.start <= recorded) ||
            ($0.range.end > asOf && $0.range.end <= recorded)
        }) { throw PayCorrectionIssue.stale }
        if end.map({ $0 > asOf }) ?? true {
            for calendar in page.book.calendars {
                guard try calendar.period(containing: asOf) == calendar.period(containing: recorded) else {
                    throw PayCorrectionIssue.stale
                }
            }
        }
        let checked = try await Self.prepare(page: page, draft: current, read: read)
        guard checked.replacement == replacement, checked.end == end, checked.impacts == impacts else {
            throw PayCorrectionIssue.stale
        }
        if recorded > asOf {
            let fresh = try await Self.evaluate(page: page, draft: current, read: read, at: recorded)
            guard fresh.impacts.count == impacts.count else { throw PayCorrectionIssue.stale }
            for (old, next) in zip(impacts, fresh.impacts) where old != next {
                // An advancing timer is explicitly acknowledged. Never
                // extend consent to newly priced or newly unknown amounts,
                // a new source version, changed inputs or changed postings.
                guard consent.ongoingWork, old.ongoing, next.ongoing, old.id == next.id,
                      old.previousInputs == next.previousInputs, old.adjustments == next.adjustments,
                      old.before.hasAmounts == next.before.hasAmounts,
                      old.after.hasAmounts == next.after.hasAmounts,
                      old.before.sameAvailability(as: next.before),
                      old.after.sameAvailability(as: next.after),
                      old.before.actual.paid == next.before.actual.paid,
                      old.after.actual.paid == next.after.actual.paid,
                      old.before.estimates.map(\.appliedVersion) == next.before.estimates.map(\.appliedVersion),
                      old.after.estimates.map(\.appliedVersion) == next.after.estimates.map(\.appliedVersion)
                else { throw PayCorrectionIssue.stale }
            }
        }
        try Task.checkCancellation()
        return try Self.candidate(current, replacement: replacement, page: page, recorded: recorded).0
    }
}
