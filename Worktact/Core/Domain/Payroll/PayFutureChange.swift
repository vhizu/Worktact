import Foundation

enum PayFutureIssue: Error, Equatable, Sendable {
    case elapsed, order, unchanged, stale, unconfirmed, conflictingInputs, actualChanged
}

/// Missing replacement is an explicit withdrawal of this one version.
struct PayFutureChange: Equatable, Sendable {
    let target: PayTimeline.Version
    let replacement: PayTimeline.Version?

    init(target: PayTimeline.Version, replacement: PayTimeline.Version?) {
        self.target = target
        // Editing unrelated terms must not discard a dormant night band.
        if let value = replacement, value.night == nil, target.night != nil {
            self.replacement = PayTimeline.Version(id: value.id, effective: value.effective,
                rules: value.rules, zone: value.zone, night: target.night,
                specialDays: value.specialDays, labels: value.labels)
        } else {
            self.replacement = replacement
        }
    }

    var start: Date { min(target.effective, replacement?.effective ?? target.effective) }

    func candidate(page: PayPage, id: UUID) throws -> (event: PayEvent, book: PayBook) {
        let timeline = page.book.timeline
        guard !page.profile.archived, page.profile.id == page.book.profile,
              timeline.active.contains(target) else { throw PayFutureIssue.stale }
        if let value = replacement {
            guard value.zone == target.zone else { throw PayFutureIssue.stale }
            let labels = Dictionary(uniqueKeysWithValues: target.labels.map { ($0.component, $0.text) })
            guard value.effective != target.effective || value.rules != target.rules ||
                    value.night != target.night || value.specialDays != target.specialDays ||
                    value.labels.contains(where: { labels[$0.component] != $0.text })
            else { throw PayFutureIssue.unchanged }
        }
        let change = PayTimeline.Change(id: id, recorded: page.now, retiring: target.id,
                                        replacement: replacement, historicalReason: nil)
        try timeline.checkFutureRetirement(change, at: page.now)
        let event = PayEvent(id: id, profile: page.profile.id, recorded: page.now, entry: .change(change))
        var next = page.book
        do {
            guard try next.append(event) else { throw PayFutureIssue.stale }
        } catch PayBook.Issue.duplicate {
            // Restoring the predecessor's coverage can revive a unit already assigned elsewhere.
            throw PayFutureIssue.conflictingInputs
        }
        return (event, next)
    }
}

extension PayTimeline {
    /// For live writes only. Archive replay must validate against the recorded instant.
    func checkFutureRetirement(_ change: Change, at now: Date) throws {
        guard change.historicalReason == nil else { return }
        guard let id = change.retiring else {
            if let start = change.replacement?.effective, start > change.recorded, start <= now {
                throw PayFutureIssue.elapsed
            }
            return
        }
        guard let target = active.first(where: { $0.id == id }), change.recorded <= now
        else { throw PayFutureIssue.stale }
        guard target.effective > now else { throw PayFutureIssue.elapsed }
        guard let replacement = change.replacement else { return }
        guard replacement.effective > now else { throw PayFutureIssue.elapsed }
        for other in active where other.id != id {
            if other.effective < target.effective ? other.effective >= replacement.effective
                                                   : other.effective <= replacement.effective {
                throw PayFutureIssue.order
            }
        }
    }
}

/// Invalidated by a different worksheet, time, review, or change of action.
struct PayFutureConsent: Sendable, Equatable {
    let reviewID: UUID
    var confirmed = false
    var inputs = false
    var incomplete = false
    var ongoing = false
    var availability = false

    func authorizes(_ review: PayFutureReview) -> Bool {
        reviewID == review.id && confirmed && (!review.hasInputs || inputs)
            && (!review.incomplete || incomplete) && (!review.ongoing || ongoing)
            && (!review.availabilityChanged || availability)
    }
}
