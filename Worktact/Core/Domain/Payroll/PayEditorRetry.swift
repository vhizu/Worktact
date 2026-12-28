import Foundation

/// A draft may outlive an unrelated write. Never reuse its authorization
/// for recalculated work or for a different financial history.
struct PayEditorRetry: Sendable {
    enum Issue: Error, Equatable { case confirm, stale }
    let original: PayPage

    @concurrent private func refreshed(read: PayCorrectionRead, inventory: PayRequest.Inventory,
                                       valuation: Date?) async throws -> PayPage {
        try Task.checkCancellation()
        let window = original.window
        var day: LocalDay?
        if let period = window.period, let calendar = window.calendar {
            let clock = try PayPostingTime.clock(calendar.zone)
            guard let first = clock.localDay(containing: period.range.start) else { throw Issue.stale }
            day = first
        }
        let query = PayRequest(calendar: window.calendar?.id, day: day, currency: window.currency?.code,
                               valuation: valuation, inventory: inventory)
        let next = try await read(original.profile.id, query)
        try Task.checkCancellation()
        guard !original.profile.archived, next.profile == original.profile,
              next.revision.profile == original.revision.profile,
              next.revision.profileRevision == original.revision.profileRevision,
              next.revision.lastEvent == original.revision.lastEvent,
              next.revision.workRevision >= original.revision.workRevision,
              next.work.profile == original.profile.id, next.book == original.book,
              next.now >= original.now, valuation.map({ $0 == next.now }) ?? true,
              next.window.calendar == window.calendar, next.window.period == window.period,
              next.window.currency == window.currency, next.window.currencies == window.currencies,
              next.window.choices.count == window.choices.count else { throw Issue.stale }

        // A destination has a permanent ID only after its first posting.
        // Keep the ID visible in the form for still-unregistered periods.
        for (old, new) in zip(window.choices, next.window.choices) {
            try Task.checkCancellation()
            guard old.calendar == new.calendar, old.first == new.first, old.currency == new.currency,
                  original.book.buckets[old.id] == next.book.buckets[new.id] else { throw Issue.stale }
        }
        return next
    }

    /// Only independent postings and calendar definitions may proceed after
    /// the explicit retry. The caller must still write against this revision.
    @concurrent func independentRevision(for event: PayEvent, confirmed: Bool,
                                         read: PayCorrectionRead) async throws -> PayRevision {
        guard event.profile == original.profile.id else { throw Issue.stale }
        let inventory: PayRequest.Inventory
        switch event.entry {
        case .receipt, .adjustment: inventory = .destinations
        case .calendar: inventory = .adjacent
        case .change, .factors: throw Issue.stale
        }
        let next = try await refreshed(read: read, inventory: inventory, valuation: original.now)
        guard next.revision == original.revision || confirmed else { throw Issue.confirm }
        return next.revision
    }

    /// This page starts a new comparison. It cannot validate a prior consent.
    func forReview(read: PayCorrectionRead) async throws -> PayPage {
        try await refreshed(read: read, inventory: .adjacent, valuation: nil)
    }

    struct Correction: Sendable {
        let input: PayCorrectionDraft
        let page: PayPage
        let review: PayCorrectionReview

        func event(current: PayCorrectionDraft, consent: PayCorrectionConsent, recorded: Date,
                   read: @escaping PayCorrectionRead) async throws -> PayEvent {
            guard input == current else { throw PayCorrectionIssue.stale }
            return try await review.event(page: page, current: review.draft, consent: consent,
                                          recorded: recorded, read: read)
        }
    }

    func compare(_ draft: PayCorrectionDraft, read: @escaping PayCorrectionRead) async throws -> Correction {
        guard draft.revision == original.revision else { throw Issue.stale }
        let page = try await forReview(read: read)
        var checked = PayCorrectionDraft(page: page, target: draft.target)
        checked.recipe = draft.recipe
        checked.start = draft.start
        checked.reason = draft.reason
        checked.reviewConflicts = draft.reviewConflicts
        let review = try await PayCorrectionReview.prepare(page: page, draft: checked, read: read)
        return Correction(input: draft, page: page, review: review)
    }
}
