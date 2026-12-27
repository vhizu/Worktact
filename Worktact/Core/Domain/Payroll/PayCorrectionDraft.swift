import Foundation

typealias PayCorrectionRead = @Sendable (UUID, PayRequest) async throws -> PayPage

enum PayCorrectionIssue: Error, Equatable, Sendable {
    case stale, reason, notPast, notEarlier, unchanged, changedScope
    case noPeriods, missingPage, invalidBefore, invalidAfter, unconfirmed
}

/// A replacement keeps the precise effective instant, currency and clock of the
/// selected historical version. A first rule can cover previously unpriced time.
struct PayCorrectionDraft: Equatable, Sendable {
    let id = UUID()
    let target: PayTimeline.Version?
    let revision: PayRevision
    var recipe: PayVersionDraft
    var start = PayPostingTime()
    var reason = ""
    var reviewConflicts = false

    init(page: PayPage, target: PayTimeline.Version?) {
        self.target = target
        revision = page.revision
        recipe = PayVersionDraft(zone: target?.zone ?? page.profile.zone,
                                 currencyCode: page.window.currency?.code ?? page.profile.currency,
                                 source: target, now: page.now)
        if let target { recipe.effective = target.effective }
    }

    func proposal(on page: PayPage) throws -> PayTimeline.Version {
        guard page.revision == revision, page.profile.id == revision.profile,
              page.book.profile == revision.profile, !page.profile.archived else { throw PayCorrectionIssue.stale }
        guard reason.hasPayReason else { throw PayCorrectionIssue.reason }
        var copy = recipe
        copy.combined = copy.bases.count > 1
        if let target {
            guard page.book.timeline.active.contains(target) else { throw PayCorrectionIssue.stale }
            guard target.effective < page.now else { throw PayCorrectionIssue.notPast }
            guard copy.effective == target.effective, copy.zone == target.zone,
                  copy.currency == target.rules.currency.code else { throw PayCorrectionIssue.changedScope }
        } else {
            guard copy.zone == page.profile.zone else { throw PayCorrectionIssue.changedScope }
            copy.effective = try start.instant(in: copy.zone, now: page.now)
            guard copy.effective < page.now else { throw PayCorrectionIssue.notPast }
            if let first = page.book.timeline.active.first, first.effective <= copy.effective {
                throw PayCorrectionIssue.notEarlier
            }
        }
        var next = try copy.version()
        if let target {
            // Rebuilding a draft omits an unused night band. Keep the original
            // metadata when the user only edits unrelated amounts.
            if !copy.requiresNight, target.night != nil {
                next = PayTimeline.Version(id: next.id, effective: next.effective, rules: next.rules, zone: next.zone,
                                           night: target.night, specialDays: next.specialDays, labels: next.labels)
            }
            let oldLabels = Dictionary(uniqueKeysWithValues: target.labels.map { ($0.component, $0.text) })
            guard next.rules != target.rules || next.night != target.night || next.specialDays != target.specialDays ||
                    next.labels.contains(where: { oldLabels[$0.component] != $0.text }) else {
                throw PayCorrectionIssue.unchanged
            }
        }
        try next.validate()
        return next
    }

    func end(in book: PayBook) -> Date? {
        guard let target else { return book.timeline.active.first?.effective }
        return book.timeline.active.first { $0.effective > target.effective }?.effective
    }
}

/// All confirmations apply only to one generated review, never to a later edit.
struct PayCorrectionConsent: Equatable, Sendable {
    let reviewID: UUID
    var changeHistory = false
    var previousInputs = false
    var previousAmounts = false
    var incomplete = false
    var ongoingWork = false
    var unavailableTotals = false

    func authorizes(_ review: PayCorrectionReview) -> Bool {
        reviewID == review.id && changeHistory
            && (!review.hasConflicts || unavailableTotals)
            && (!review.hasInputs || previousInputs)
            && (!review.hasAmounts || previousAmounts)
            && (!review.incomplete || incomplete)
            && (!review.ongoing || ongoingWork)
    }
}
