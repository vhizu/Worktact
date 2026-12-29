import Foundation
import Testing
@testable import Worktact

private func time(_ hour: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(hour * 3600)) }
private func cash(_ amount: String) throws -> PayMoney {
    try PayMoney(amount: PayNumber(amount), currency: PayCurrency("EUR"))
}

private struct EditorFixture: Sendable {
    let first = LocalDay(year: 2001, month: 1, day: 1)!
    var profile = WorkProfile(name: "Example", zone: "UTC")
    var book: PayBook
    var generation: Int64 = 12
    var now = time(4)
    var source: PayWorkSource

    init() throws {
        profile.currency = "EUR"
        book = PayBook(profile: profile.id)
        source = PayWorkSource(profile: profile.id, plans: [], facts: [])
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
            scheme: .repeatingDays(anchor: first, length: 1), payments: [])
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: time(-2),
                              entry: .calendar(calendar, credit: .beginning)))
    }

    func rate(_ amount: String, from hour: Int) throws -> PayTimeline.Version {
        let base = try PayComponent<PayBase>(id: UUID(), formula: .hourly(cash(amount)))
        let rules = try PayRules(currency: PayCurrency("EUR"), rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [base], additions: [], deductions: [])
        return .init(id: UUID(), effective: time(hour), rules: rules, zone: "UTC", night: nil,
                     specialDays: [], labels: [.init(component: base.id, text: "Rate")])
    }

    mutating func apply(_ version: PayTimeline.Version) throws {
        let change = PayTimeline.Change(id: UUID(), recorded: time(-1), retiring: nil,
                                        replacement: version, historicalReason: nil)
        try book.append(.init(id: change.id, profile: profile.id, recorded: change.recorded, entry: .change(change)))
    }

    func page(_ request: PayRequest = .init()) throws -> PayPage {
        try PayPage(profile: profile, book: book, workRevision: generation,
                    request: request, now: request.valuation ?? now) { _ in (source, [:]) }
    }

    var reader: PayCorrectionRead {
        { owner, request in
            guard owner == self.profile.id else { throw PayBook.Issue.wrongProfile }
            return try self.page(request)
        }
    }
}

struct PayEditorRetryTests {
    @Test func payExportMustStillBelongToTheVisibleReadIncludingArchiveAndReload() throws {
        var fixture = try EditorFixture()
        let original = try fixture.page()
        let reload = try fixture.page()
        let nextDay = try fixture.page(.init(day: LocalDay(year: 2001, month: 1, day: 2)))
        #expect(original.window.period != nextDay.window.period)
        fixture.profile.currency = "USD"
        let dollars = try fixture.page()
        #expect(original.window.currency != dollars.window.currency)
        fixture.profile.archived = true
        let archived = try fixture.page()
        let other = try EditorFixture().page()
        #expect(other.profile.id != original.profile.id)

        for page in [original, archived] {
            for format in [PayExportPreparation.Format.csv, .pdf] {
                var preparation = PayExportPreparation()
                for read in [nil, reload.readID, nextDay.readID, dollars.readID, other.readID] {
                    preparation.start(format, page: page)
                    let request = try #require(preparation.pending)
                    let result = preparation.finish(request, currentRead: read)
                    #expect(!result)
                    #expect(preparation.pending == nil)
                }
                preparation.start(format, page: page)
                let live = try #require(preparation.pending)
                let delivered = preparation.finish(live, currentRead: page.readID)
                let repeated = preparation.finish(live, currentRead: page.readID)
                #expect(delivered && !repeated)
            }
        }
    }

    @Test func canceledAndSupersededExportsCannotDismissTheNextReport() throws {
        let page = try EditorFixture().page()
        var preparation = PayExportPreparation()
        preparation.start(.pdf, page: page)
        let canceled = try #require(preparation.pending)
        preparation.cancel()
        let late = preparation.finish(canceled, currentRead: page.readID)
        #expect(!late)
        preparation.start(.pdf, page: page)
        let retry = try #require(preparation.pending)
        #expect(canceled.id != retry.id)
        let duplicate = preparation.finish(canceled, currentRead: page.readID)
        #expect(!duplicate)
        #expect(preparation.pending == retry)
        preparation.start(.csv, page: page)
        let csv = try #require(preparation.pending)
        let fromPDF = preparation.finish(retry, currentRead: page.readID)
        #expect(!fromPDF)
        #expect(preparation.pending == csv)
        #expect(csv.format == .csv)
        let delivered = preparation.finish(csv, currentRead: page.readID)
        #expect(delivered)
    }

    @Test func aNewPremiumInvalidatesFirstRemovedAndUnchangedThresholdReviews() throws {
        let hourly = try PayComponent<PayBase>(id: UUID(), formula: .hourly(cash("100")))
        let units = try PayComponent<PayBase>(id: UUID(), formula: .piece(cash("5"), unit: "Q"))
        let extra = try PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.overtime], rate: .hourly(cash("60"))))
        let rules = try PayRules(currency: PayCurrency("EUR"), rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [hourly, units], additions: [extra], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: time(0), rules: rules, zone: "UTC", night: nil,
                                          specialDays: [], labels: [.init(component: hourly.id, text: "Rate"),
                                                                    .init(component: units.id, text: "Units"),
                                                                    .init(component: extra.id, text: "Overtime")])
        func input(_ quantity: String, threshold: Bool) throws -> PayInputs {
            let count = try PayNumber(quantity)
            var fields: [PayInputs.Input] = [.quantity("Q", earned: count, remaining: try PayNumber("0"))]
            if threshold { fields.append(.afterPaidMilliseconds(10_800_000)) }
            return PayInputs(version: version.id, fields: fields)
        }
        for scenario in ["first", "removed", "unchanged"] {
            var f = try EditorFixture()
            try f.apply(version)
            f.source = PayWorkSource(profile: f.profile.id, plans: [], facts: [
                .init(id: UUID(), link: nil, stage: .active(start: time(1), expectedEnd: nil, breaks: []))
            ])
            if scenario != "first" {
                let stored = try f.page().factors(input("1", threshold: true))
                try f.book.append(stored)
            }
            let page = try f.page()
            let event = try page.factors(input("3", threshold: scenario != "removed"))
            let before = try page.projection()
            let after = try page.projection(adding: event)
            var consent = try PayFactorReview(event: event, before: before, after: after, at: page.now, work: page.work)
            f.now = time(5)
            let late = try f.page()
            let stamped = PayEvent(id: event.id, profile: event.profile, recorded: late.now, entry: event.entry)
            // The unsaved first input owns the provisional bucket. A new
            // page could otherwise assign a different ID to the same dates.
            let freshBefore = try PayProjection(book: f.book, bucket: after.bucket, source: late.work, asOf: late.now)
            var revised = f.book
            try revised.append(stamped)
            let freshAfter = try PayProjection(book: revised, bucket: after.bucket, source: late.work, asOf: late.now)
            if scenario != "first" {
                #expect(try before.actual.settlement.gross == cash("305"))
                #expect(try freshBefore.actual.settlement.gross == cash("465"))
            }
            if scenario != "removed" {
                #expect(try after.actual.settlement.gross == cash("315"))
                #expect(try freshAfter.actual.settlement.gross == cash("475"))
            }
            for permission in [false, true] {
                consent.allowAccrual = permission
                try consent.verify(event: event, before: before, after: after, at: page.now, work: page.work)
                #expect(throws: PayCorrectionIssue.stale) {
                    try consent.verify(event: stamped, before: freshBefore, after: freshAfter, at: late.now, work: late.work)
                }
            }
        }
    }

    @Test func onlyExplicitRetryMayPostAcrossUnrelatedWrites() async throws {
        var f = try EditorFixture()
        let page = try f.page()
        let bucket = try #require(page.window.bucket)
        let payment = try PaySettlement.Payment(id: UUID(), amount: cash("20"), allocations: [bucket.id: PayNumber("15")])
        let receipt = try page.receipt(payment, received: time(2), purpose: "Advance", recorded: f.now)
        let adjustment = try PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: cash("2"),
                                                      direction: .increaseGross, reason: "Bonus")
        let delta = try page.adjustment(adjustment, date: time(2), recorded: f.now)
        let retry = PayEditorRetry(original: page)
        f.generation += 1
        f.now = time(26)
        for event in [receipt, delta] {
            await #expect(throws: PayEditorRetry.Issue.confirm) {
                try await retry.independentRevision(for: event, confirmed: false, read: f.reader)
            }
            let revision = try await retry.independentRevision(for: event, confirmed: true, read: f.reader)
            #expect(revision.workRevision == 13 && revision.lastEvent == page.revision.lastEvent)
            var saved = f.book
            try saved.append(event)
            #expect(saved.buckets[bucket.id] == bucket)
        }
        #expect(f.book == page.book)
        try f.book.append(receipt)
        await #expect(throws: PayEditorRetry.Issue.stale) {
            try await retry.independentRevision(for: delta, confirmed: true, read: f.reader)
        }
    }

    @Test func rejectOwnerArchivePeriodRevisionAndFinancialDrift() async throws {
        let f = try EditorFixture()
        let retry = try PayEditorRetry(original: f.page())
        var modified = f
        modified.profile.revision += 1
        var archived = f
        archived.profile.archived = true
        var rolledBack = f
        rolledBack.generation -= 1
        for snapshot in [modified, archived, rolledBack, try EditorFixture()] {
            await #expect(throws: PayEditorRetry.Issue.stale) {
                try await retry.forReview { _, _ in try snapshot.page() }
            }
        }
        await #expect(throws: PayEditorRetry.Issue.stale) {
            try await retry.forReview { _, _ in try f.page(.init(day: f.first.adding(days: 1))) }
        }
    }

    @Test func futureComparisonRepricesNewWorkAndRejectsPreviousAuthorization() async throws {
        var f = try EditorFixture()
        try f.apply(f.rate("100", from: 0))
        f.source.plans = [.init(link: "A", interval: WorkInterval(start: time(30), end: time(36))!)]
        let page = try f.page()
        let retry = PayEditorRetry(original: page)
        let proposed = try f.rate("200", from: 32)
        let prior = try await PayFutureReview.adding(proposed, to: page, read: f.reader)
        #expect(try prior.impacts.first?.after?.gross == cash("1000"))
        f.generation += 1
        f.source.plans = [.init(link: "A", interval: WorkInterval(start: time(30), end: time(37))!)]
        let next = try await retry.forReview(read: f.reader)
        await #expect(throws: PayFutureIssue.stale) {
            try await prior.checkedEvent(page: next, current: proposed, read: f.reader)
        }
        let checked = try await PayFutureReview.adding(proposed, to: next, read: f.reader)
        #expect(try checked.impacts.first?.after?.gross == cash("1200"))
        let event = try await checked.checkedEvent(page: next, current: proposed, read: f.reader)
        await #expect(throws: PayEditorRetry.Issue.stale) {
            try await retry.independentRevision(for: event, confirmed: true, read: f.reader)
        }
    }

    @Test func reviewReadsNewWorkAndFactorsCannotUsePostingRetry() async throws {
        var f = try EditorFixture()
        let rule = try f.rate("100", from: 0)
        try f.apply(rule)
        let page = try f.page()
        let retry = PayEditorRetry(original: page)
        let work = PayClock.Work(interval: WorkInterval(start: time(1), end: time(3))!, breaks: [])
        f.source = PayWorkSource(profile: f.profile.id, plans: [], facts: [
            .init(id: UUID(), link: nil, stage: .closed(work))
        ])
        f.generation += 1
        let next = try await retry.forReview(read: f.reader)
        let event = try next.factors(PayInputs(version: rule.id, fields: []))
        #expect(try next.projection(adding: event).actual.settlement.gross == cash("200"))
        #expect(try page.projection().actual.milliseconds == 0)
        await #expect(throws: PayEditorRetry.Issue.stale) {
            try await retry.independentRevision(for: event, confirmed: true, read: f.reader)
        }
    }

    @Test func correctionPreservesDraftButNeverConsent() async throws {
        var f = try EditorFixture()
        let version = try f.rate("100", from: 0)
        try f.apply(version)
        let page = try f.page()
        let retry = PayEditorRetry(original: page)
        var draft = PayCorrectionDraft(page: page, target: version)
        draft.recipe.bases[0].amount = "120"
        draft.reason = "Rate change"
        let prior = try await retry.compare(draft, read: f.reader)
        f.generation += 1
        let next = try await retry.compare(draft, read: f.reader)
        #expect(next.input == draft && next.review.draft.recipe == draft.recipe)
        #expect(next.review.draft.reason == draft.reason && next.page.revision.workRevision == 13)
        var consent = PayCorrectionConsent(reviewID: prior.review.id, changeHistory: true,
                                           previousAmounts: true, incomplete: true)
        await #expect(throws: PayCorrectionIssue.unconfirmed) {
            try await next.event(current: draft, consent: consent, recorded: f.now, read: f.reader)
        }
        consent = PayCorrectionConsent(reviewID: next.review.id, changeHistory: true,
                                       previousAmounts: true, incomplete: true)
        let event = try await next.event(current: draft, consent: consent, recorded: f.now, read: f.reader)
        #expect(event.profile == page.profile.id && page.book == f.book)
        draft.reason = "Changed"
        await #expect(throws: PayCorrectionIssue.stale) {
            try await next.event(current: draft, consent: consent, recorded: f.now, read: f.reader)
        }
    }
}
