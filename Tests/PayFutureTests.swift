import Foundation
import Testing
@testable import Worktact

private let origin = LocalDay(year: 2001, month: 1, day: 1)!
private func hour(_ h: Int) -> Date { Date(timeIntervalSinceReferenceDate: Double(h * 3600)) }
private func span(_ a: Int, _ b: Int) -> WorkInterval { WorkInterval(start: hour(a), end: hour(b))! }
private func cash(_ amount: String, _ code: String = "RUB") throws -> PayMoney {
    try PayMoney(amount: PayNumber(amount), currency: PayCurrency(code))
}

private struct FutureFixture: Sendable {
    var profile = WorkProfile(name: "Synthetic", zone: "UTC")
    var book: PayBook
    let calendar: PayPeriodCalendar
    var now = hour(4)
    var revision: Int64 = 1
    var plans = [PayWorkSource.Plan]()
    var facts = [PayWorkSource.Fact]()

    init(periods: Bool = true, credit: PayCredit = .end) throws {
        profile.currency = nil
        book = PayBook(profile: profile.id)
        calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                         scheme: .repeatingDays(anchor: origin, length: 1), payments: [])
        if periods {
            try book.append(.init(id: calendar.id, profile: profile.id, recorded: hour(-2),
                                  entry: .calendar(calendar, credit: credit)))
        }
    }

    func page(_ request: PayRequest = PayRequest()) throws -> PayPage {
        try PayPage(profile: profile, book: book, workRevision: revision, request: request,
                    now: request.valuation ?? now) { _ in
            (PayWorkSource(profile: profile.id, plans: plans, facts: facts), [:])
        }
    }

    var reader: PayCorrectionRead {
        { owner, request in
            guard owner == self.profile.id else { throw PayBook.Issue.wrongProfile }
            return try self.page(request)
        }
    }

    func review(_ target: PayTimeline.Version, _ replacement: PayTimeline.Version? = nil) async throws -> PayFutureReview {
        try await PayFutureReview.prepare(page: page(), change: .init(target: target, replacement: replacement), read: reader)
    }

    func bucket(_ day: Int = 0) throws -> PayBucket {
        let request = PayRequest(day: origin.adding(days: day))
        return try #require(page(request).window.bucket)
    }

    @discardableResult
    mutating func rate(_ time: Int, _ amount: String, kind: PayDraftKind = .hourly,
                       code: String = "RUB") throws -> PayTimeline.Version {
        let price = try cash(amount, code)
        let base: PayBase
        switch kind {
        case .salary: base = .salary(price, basis: .full)
        case .fixed: base = .fixed(price, basis: .perUnit("Q"))
        case .piece: base = .piece(price, unit: "Q")
        default: base = .hourly(price)
        }
        let row = PayComponent(id: UUID(), formula: base)
        let rules = try PayRules(currency: price.currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [row], additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: hour(time), rules: rules, zone: "UTC",
            night: NightBand(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!), specialDays: [origin],
            labels: [.init(component: row.id, text: "Rate")])
        let time = max(book.history.last?.recorded ?? hour(-1), hour(-1))
        let change = PayTimeline.Change(id: UUID(), recorded: time, retiring: nil, replacement: version, historicalReason: nil)
        try book.append(.init(id: change.id, profile: profile.id, recorded: time, entry: .change(change)))
        return version
    }

    mutating func fields(_ input: PayInputs.Input, for version: PayTimeline.Version, day: Int = 0) throws {
        let value = PayInputs(version: version.id, fields: [input])
        let period = try bucket(day)
        try book.append(.init(id: UUID(), profile: profile.id, recorded: hour(3),
                              entry: .factors(value, destination: period, replacing: nil)))
    }

    mutating func postings() throws {
        let destination = try bucket()
        let payment = try PaySettlement.Payment(id: UUID(), amount: cash("50"), allocations: [destination.id: PayNumber("50")])
        let receipt = PayEvent.Receipt(payment: payment, received: hour(1), purpose: "Advance", destinations: [destination])
        try book.append(.init(id: payment.id, profile: profile.id, recorded: hour(2), entry: .receipt(receipt)))
        let delta = try PaySettlement.Adjustment(id: UUID(), period: destination.id, amount: cash("20"),
                                                  direction: .increaseGross, reason: "Bonus")
        try book.append(.init(id: delta.id, profile: profile.id, recorded: hour(2),
                              entry: .adjustment(delta, date: hour(1), destination: destination)))
    }
}

private func edit(_ target: PayTimeline.Version, to amount: String? = nil, at h: Int? = nil) throws -> PayTimeline.Version {
    var draft = PayVersionDraft(zone: target.zone, currencyCode: nil, source: target, now: hour(4), replacingFuture: true)
    if let amount { draft.bases[0].amount = amount }
    if let h { draft.effective = hour(h) }
    draft.confirmed = true
    return try draft.version(forSaveAt: hour(4))
}

private extension PayFutureReview {
    var approval: PayFutureConsent {
        PayFutureConsent(reviewID: id, confirmed: true, inputs: true, incomplete: true, ongoing: true, availability: true)
    }
}

struct PayFutureTests {
    @Test func negativeRemainingPercentInForecastCannotBeAuthorizedByAnUnrelatedPaidSample() async throws {
        let fixture = try FutureFixture(credit: .end)
        let page = try fixture.page()
        var draft = PayVersionDraft(zone: "UTC", currencyCode: "RUB", source: nil, now: fixture.now)
        var base = PayComponentDraft(.hourly)
        base.name = "Time"
        base.amount = "350"
        var fixed = PayComponentDraft(.fixed)
        fixed.name = "Fixed"
        fixed.amount = "50"
        fixed.basis = .full
        var percent = PayComponentDraft(.percent)
        percent.name = "Percent"
        percent.amount = "10"
        percent.basis = .remaining
        draft.bases = [base]
        draft.deductions = [fixed, percent]
        draft.rounding = .nearestEven
        draft.scale = 2
        draft.confirmed = true
        let proposal = try draft.version(forSaveAt: fixture.now)
        let sample = try PayCheckSample(start: proposal.effective).evaluate(proposal)
        #expect(try sample.estimate.net == cash("3735"))
        do {
            _ = try await PayFutureReview.adding(proposal, to: page, read: fixture.reader)
            Issue.record("An unpriced percentage passed the forecast review")
        } catch let conflict as PayFutureReview.PremiumConflict {
            let issue = try #require(conflict.issues.first)
            #expect(issue.version == proposal.id && issue.forecast)
            #expect(issue.error == .negativeBasis(percent.id))
            #expect(issue.labels == ["Percent"])
        }
        #expect(page.book.timeline.active.isEmpty)
        draft.deductions[1].basis = .gross
        let corrected = try draft.version(forSaveAt: fixture.now)
        let accepted = try await PayFutureReview.adding(corrected, to: page, read: fixture.reader)
        _ = try await accepted.checkedEvent(page: page, current: corrected, read: fixture.reader)
    }

    @Test func reusingComponentIDsCannotHideANewForecastConflict() async throws {
        var f = try FutureFixture()
        f.now = hour(8)
        let line = PayComponent<PayBase>(id: UUID(), formula: .hourly(try cash("100")))
        let night = PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.night], rate: .hourly(try cash("20"))))
        let day = PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.specialDay], rate: .hourly(try cash("10"))))
        let rules = try PayRules(currency: PayCurrency("RUB"), rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [night, day], deductions: [])
        let first = PayTimeline.Version(id: UUID(), effective: hour(1), rules: rules, zone: "UTC",
            night: NightBand(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!), specialDays: [origin],
            labels: [.init(component: line.id, text: "Base"), .init(component: night.id, text: "Night"),
                     .init(component: day.id, text: "Special")])
        let decision = PayTimeline.Change(id: UUID(), recorded: hour(0), retiring: nil,
                                          replacement: first, historicalReason: nil)
        try f.book.append(.init(id: decision.id, profile: f.profile.id, recorded: hour(0), entry: .change(decision)))
        f.facts = [.init(id: UUID(), link: nil, stage: .active(start: hour(7), expectedEnd: hour(23), breaks: []))]
        let page = try f.page()
        let old = try page.projection(diagnoseOverlaps: true)
        #expect(old.conflicts.map(\.version) == [first.id])
        var draft = PayVersionDraft(zone: "UTC", currencyCode: "RUB", source: first, now: f.now)
        draft.bases[0].amount = "200"
        draft.confirmed = true
        let proposed = try draft.version(forSaveAt: f.now)
        #expect(try PayCheckSample(start: proposed.effective).evaluate(proposed).estimate.net == cash("2520"))
        do {
            _ = try await PayFutureReview.adding(proposed, to: page, read: f.reader)
            Issue.record("A new version inherited a hidden forecast conflict")
        } catch let failure as PayFutureReview.PremiumConflict {
            #expect(failure.issues.map(\.version) == [proposed.id])
            #expect(failure.issues.first?.labels == ["Night", "Special"])
        }
        // The old version still conflicts for half an hour. Its first
        // error must not mask a second conflict in the next version.
        var late = draft
        late.effective = hour(22).addingTimeInterval(1800)
        #expect(!late.confirmed && draft.confirmed)
        #expect(throws: PayDraftIssue.effective) { try late.version(forSaveAt: f.now) }
        late.confirmed = true
        let delayed = try late.version(forSaveAt: f.now)
        do {
            _ = try await PayFutureReview.adding(delayed, to: page, read: f.reader)
            Issue.record("The previous version masked a second collision")
        } catch let failure as PayFutureReview.PremiumConflict {
            #expect(failure.issues.map(\.version) == [delayed.id])
            #expect(failure.issues.first?.labels == ["Night", "Special"])
        }
        draft.overlap = .stack
        let corrected = try draft.version(forSaveAt: f.now)
        // A separate branch includes a conflict that already happened.
        // Neither future rules nor an unpriced total may erase the receipt.
        var earned = f
        earned.facts.append(.init(id: UUID(), link: nil, stage: .closed(.init(interval: span(2, 3), breaks: []))))
        try earned.postings()
        let recorded = try earned.page()
        let original = earned.book
        let safe = try await PayFutureReview.adding(corrected, to: recorded, read: earned.reader)
        let impact = try #require(safe.impacts.first)
        #expect(impact.incomplete && impact.before?.net == nil && impact.after?.net == nil)
        let unresolved = try #require(impact.unresolved.first)
        #expect(unresolved.conflict.version == first.id && unresolved.effective == first.effective)
        #expect(!unresolved.conflict.forecast && unresolved.conflict.labels == ["Night", "Special"])
        #expect(impact.earnedBefore == impact.earnedAfter && impact.earnedAfter.gross == nil)
        #expect(try impact.earnedAfter.paid == cash("50"))
        #expect(earned.book == original)
        do {
            _ = try await PayFutureReview.adding(proposed, to: recorded, read: earned.reader)
            Issue.record("Actual conflict masked a new forecast conflict")
        } catch let failure as PayFutureReview.PremiumConflict {
            #expect(failure.issues.map(\.version) == [proposed.id])
        }
        let safeChange = try await safe.checkedEvent(page: recorded, current: corrected, read: earned.reader)
        try earned.book.append(safeChange)
        #expect(earned.book.receipts == original.receipts && earned.book.adjustments == original.adjustments)
        let still = try earned.page().projection(diagnoseOverlaps: true)
        #expect(still.actual.settlement == impact.earnedBefore && still.conflicts.map(\.version) == [first.id])
        let preview = try await PayFutureReview.adding(corrected, to: page, read: f.reader)
        let event = try await preview.checkedEvent(page: page, current: corrected, read: f.reader)
        try f.book.append(event)
        let priced = try f.page().projection()
        #expect(try priced.actual.settlement.gross == cash("110"))
        #expect(try priced.combined?.settlement.gross == cash("3180"))
    }

    @Test func newRateSplitsFutureWorkWithoutChangingPriorAllocations() async throws {
        var f = try FutureFixture()
        let first = try f.rate(0, "100")
        f.facts = [.init(id: UUID(), link: nil, stage: .closed(.init(interval: span(1, 3), breaks: [])))]
        f.plans = [.init(link: "A", interval: span(8, 20))]
        try f.postings()
        let initial = f.book
        let addition = try edit(first, to: "300", at: 12)
        let page = try f.page()
        let review = try await PayFutureReview.adding(addition, to: page, read: f.reader)
        let part = try #require(review.impacts.first)
        #expect(review.impacts.count == 1)
        #expect(try part.before?.net == cash("1420"))
        #expect(try part.after?.net == cash("3020"))
        #expect(try part.earnedAfter.balance == cash("170"))
        #expect(part.earnedBefore == part.earnedAfter && part.adjustments == 1)
        let event = try await review.checkedEvent(page: page, current: addition, read: f.reader)
        #expect(initial == f.book)
        try f.book.append(event)
        #expect(try !f.book.append(event))
        #expect(f.book.timeline.active == [first, addition])
        #expect(try f.page().projection().combined?.settlement == part.after)
        #expect(f.book.receipts == initial.receipts && f.book.adjustments == initial.adjustments)
    }

    @Test func firstRatePreviewWorksBeforeCurrencyAndCalendarConfiguration() async throws {
        for configured in [true, false] {
            let f = try FutureFixture(periods: configured)
            var source = f
            let version = try source.rate(8, "3000", kind: .salary)
            let page = try f.page()
            let review = try await PayFutureReview.adding(version, to: page, read: f.reader)
            #expect(review.impacts.count == (configured ? 1 : 0))
            if configured {
                let impact = try #require(review.impacts.first)
                #expect(impact.before?.net == nil)
                #expect(try impact.after?.net == cash("3000"))
            }
            let event = try await review.checkedEvent(page: page, current: version, read: f.reader)
            var copy = f.book
            try copy.append(event)
            #expect(f.book.timeline.active.isEmpty && copy.timeline.active == [version])
        }
    }

    @Test func newVersionCannotUseStaleOrUnrelatedForecast() async throws {
        var f = try FutureFixture()
        let first = try f.rate(0, "100")
        let version = try edit(first, to: "200", at: 32)
        f.plans = [.init(link: "B", interval: span(30, 36))]
        let page = try f.page()
        let review = try await PayFutureReview.adding(version, to: page, read: f.reader)
        let part = try #require(review.impacts.first)
        #expect(try part.before?.gross == cash("600"))
        #expect(try part.after?.gross == cash("1000"))
        await #expect(throws: PayFutureIssue.stale) {
            try await review.checkedEvent(page: page, current: edit(first, to: "400", at: 32), read: f.reader)
        }
        var changed = f
        changed.plans = []
        await #expect(throws: PayFutureIssue.stale) {
            try await review.checkedEvent(page: page, current: version, read: changed.reader)
        }
        changed = f
        changed.revision += 1
        await #expect(throws: PayFutureIssue.stale) {
            try await review.checkedEvent(page: page, current: version, read: changed.reader)
        }
        changed = f
        changed.now = hour(32)
        await #expect(throws: PayFutureIssue.elapsed) {
            try await review.checkedEvent(page: page, current: version, read: changed.reader)
        }
        #expect(f.book.timeline.active == [first])
    }

    @Test func editThenWithdrawOneVersionWithoutRewritingFactsOrLaterRules() async throws {
        var f = try FutureFixture()
        let first = try f.rate(0, "100")
        let target = try f.rate(10, "200")
        let last = try f.rate(16, "400")
        f.facts = [.init(id: UUID(), link: nil, stage: .closed(.init(interval: span(1, 3), breaks: [])))]
        f.plans = [.init(link: "next", interval: span(8, 20))]
        try f.postings()
        let original = f.book
        let page = try f.page()
        let review = try await f.review(target, edit(target, to: "300", at: 12))
        #expect(f.book == original && review.previous == first && review.next == last)
        let replacement = try #require(review.change.replacement)
        #expect(replacement.night == target.night && replacement.specialDays == target.specialDays)
        let changes = try #require(review.impacts.first)
        #expect(try changes.before?.gross == cash("3220"))
        #expect(try changes.after?.gross == cash("3420"))
        #expect(changes.earnedBefore == changes.earnedAfter && changes.adjustments == 1)
        #expect(try changes.earnedAfter.balance == cash("170"))
        let event = try await review.event(page: page, current: review.change, consent: review.approval, read: f.reader)
        #expect(f.book == original)
        try f.book.append(event)
        #expect(f.book.timeline.active == [first, replacement, last])
        #expect(f.book.timeline.history.last?.retiring == target.id && f.book.timeline.history.last?.historicalReason == nil)
        #expect(try f.page().projection().actual.components.first?.estimate.appliedVersion == first)
        let cancel = try await f.review(replacement)
        #expect(try cancel.impacts.first?.after?.gross == cash("2620"))
        let withdrawal = try await cancel.event(page: f.page(), current: cancel.change, consent: cancel.approval, read: f.reader)
        try f.book.append(withdrawal)
        #expect(try !f.book.append(withdrawal))
        let decoded = try JSONDecoder().decode([PayEvent].self, from: JSONEncoder().encode(f.book.history))
        let restored = try PayBook(profile: f.profile.id, replay: decoded)
        #expect(restored == f.book && restored.timeline.active == [first, last])
        #expect(Array(restored.history.prefix(original.history.count)) == original.history)
        #expect(restored.receipts == original.receipts && restored.adjustments == original.adjustments)
        #expect(restored.timeline.slices(in: span(8, 20)).map(\.version) == [first, last])
        #expect(throws: PayTimeline.Issue.duplicate) {
            var timeline = restored.timeline
            try timeline.apply(.init(id: UUID(), recorded: hour(5), retiring: nil,
                                     replacement: target, historicalReason: nil))
        }
    }

    @Test func firstMiddleLastAndOnlyCanBeEditedAtTheExactExistingInstant() async throws {
        for count in [1, 3] {
            var f = try FutureFixture(periods: false)
            for n in 1...count { try f.rate(n * 6, String(n)) }
            for target in f.book.timeline.active {
                let append = PayVersionDraft(zone: target.zone, currencyCode: nil, source: target, now: f.now)
                #expect(append.effective > target.effective && append.earliest == target.effective)
                let review = try await f.review(target, edit(target, to: "500"))
                #expect(review.change.replacement?.effective == target.effective)
                #expect(review.incomplete && review.impacts.isEmpty)
                #expect(!PayFutureConsent(reviewID: review.id, confirmed: true).authorizes(review))
                let cancel = try await f.review(target)
                let event = try await cancel.event(page: f.page(), current: cancel.change,
                                                   consent: cancel.approval, read: f.reader)
                var copy = f.book
                try copy.append(event)
                #expect(copy.timeline.active == f.book.timeline.active.filter { $0 != target })
                if count == 1 {
                    let window = try PayWindow(profile: f.profile, book: copy, request: PayRequest(), now: f.now)
                    #expect(window.currency == nil && copy.timeline.active.isEmpty)
                }
            }
        }
    }

    @Test func expiredTargetsCrossingNeighboursAndNoOpsAreRejected() async throws {
        var f = try FutureFixture()
        let live = try f.rate(0, "1")
        try f.rate(8, "2")
        let target = try f.rate(12, "3")
        try f.rate(20, "4")
        await #expect(throws: PayFutureIssue.elapsed) { try await f.review(live) }
        await #expect(throws: PayFutureIssue.unchanged) { try await f.review(target, edit(target)) }
        for time in [7, 8, 20, 21] {
            await #expect(throws: PayFutureIssue.order) { try await f.review(target, edit(target, at: time)) }
        }
        let page = try f.page()
        let change = PayFutureChange(target: target, replacement: try edit(target, at: 9))
        let review = try await f.review(target, change.replacement)
        let event = try await review.event(page: page, current: change, consent: review.approval, read: f.reader)
        guard case .change(let value) = event.entry else { Issue.record("Expected change"); return }
        #expect(throws: PayFutureIssue.elapsed) { try f.book.timeline.checkFutureRetirement(value, at: hour(9)) }
        f.now = hour(9)
        await #expect(throws: PayFutureIssue.elapsed) {
            try await review.event(page: page, current: change, consent: review.approval, read: f.reader)
        }
        f.now = hour(12)
        await #expect(throws: PayFutureIssue.elapsed) { try await f.review(target) }
    }

    @Test func approvalIsScopedToReviewActionProfileRevisionAndWork() async throws {
        var f = try FutureFixture()
        try f.rate(0, "5")
        let target = try f.rate(9, "10")
        let page = try f.page()
        let review = try await f.review(target)
        let another = try await f.review(target)
        await #expect(throws: PayFutureIssue.unconfirmed) {
            try await review.event(page: page, current: review.change, consent: another.approval, read: f.reader)
        }
        let other = PayFutureChange(target: target, replacement: try edit(target, to: "2"))
        await #expect(throws: PayFutureIssue.stale) {
            try await review.event(page: page, current: other, consent: review.approval, read: f.reader)
        }
        f.plans = [.init(link: "more", interval: span(11, 15))]
        await #expect(throws: PayFutureIssue.stale) {
            try await review.event(page: page, current: review.change, consent: review.approval, read: f.reader)
        }
        f.plans = []
        f.revision += 1
        await #expect(throws: PayFutureIssue.stale) {
            try await review.event(page: page, current: review.change, consent: review.approval, read: f.reader)
        }
        f.profile.archived = true
        await #expect(throws: PayFutureIssue.stale) { try await f.review(target) }
        let stranger = try FutureFixture()
        await #expect(throws: PayFutureIssue.stale) {
            try await PayFutureReview.prepare(page: page, change: review.change, read: { _, _ in try stranger.page() })
        }
    }

    @Test func retiredInputsAndChangedPredecessorCoverageRequireReview() async throws {
        var f = try FutureFixture()
        let first = try f.rate(0, "10", kind: .piece)
        let target = try f.rate(12, "5", kind: .piece)
        try f.fields(.quantity("Q", earned: PayNumber("2"), remaining: PayNumber("3")), for: first)
        try f.fields(.quantity("Q", earned: .zero, remaining: PayNumber("7")), for: target)
        let old = f.book
        let edited = try await f.review(target, edit(target, to: "6"))
        #expect(edited.hasInputs && edited.incomplete && edited.impacts.first?.after?.gross == nil)
        let review = try await f.review(target)
        let impact = try #require(review.impacts.first)
        #expect(impact.retiredInputs.count == 1 && impact.predecessorInputs.count == 1)
        #expect(try impact.before?.gross == cash("85"))
        #expect(try impact.after?.gross == cash("50"))
        #expect(try impact.earnedAfter.gross == cash("20"))
        var consent = review.approval
        consent.inputs = false
        await #expect(throws: PayFutureIssue.unconfirmed) {
            try await review.event(page: f.page(), current: review.change, consent: consent, read: f.reader)
        }
        let event = try await review.event(page: f.page(), current: review.change, consent: review.approval, read: f.reader)
        try f.book.append(event)
        let bucket = try f.bucket()
        #expect(f.book.factors(for: bucket, version: target.id)?.value == old.factors(for: bucket, version: target.id)?.value)
    }

    @Test func revivingAnAssignedUnitInAnotherPeriodFailsAtomically() async throws {
        var f = try FutureFixture()
        let first = try f.rate(0, "10", kind: .fixed)
        let unit = PayInputs.Input.units("Q", earned: [], remaining: [UUID()])
        try f.fields(unit, for: first, day: 1)
        let target = try f.rate(20, "5")
        let last = try f.rate(48, "10", kind: .fixed)
        try f.fields(unit, for: last, day: 2)
        let original = f.book
        await #expect(throws: PayFutureIssue.conflictingInputs) { try await f.review(target) }
        #expect(f.book == original)
    }

    @Test func unpostedBoundariesAndDistantPostingsArePricedInSeparateCurrencies() async throws {
        var f = try FutureFixture()
        try f.rate(0, "10", code: "USD")
        let target = try f.rate(48, "20", code: "EUR")
        f.plans = [.init(link: "day2", interval: span(29, 31))]
        let distant = try #require(f.page(PayRequest(day: origin.adding(days: 16), currency: "EUR")).window.bucket)
        let delta = try PaySettlement.Adjustment(id: UUID(), period: distant.id, amount: cash("3", "EUR"),
                                                  direction: .increaseGross, reason: "Bonus")
        try f.book.append(.init(id: delta.id, profile: f.profile.id, recorded: hour(2),
                                entry: .adjustment(delta, date: hour(1), destination: distant)))
        let review = try await f.review(target, edit(target, at: 30))
        let affected = review.impacts.filter { $0.id.first == origin.adding(days: 1) }
        #expect(affected.map(\.id.currency) == ["EUR", "USD"])
        #expect(try affected.first?.after?.gross == cash("20", "EUR"))
        #expect(try affected.last?.after?.gross == cash("10", "USD"))
        #expect(review.impacts.contains { $0.id.first == origin.adding(days: 2) })
        #expect(review.impacts.last?.id.first == distant.first && review.impacts.last?.adjustments == 1)
    }

    @Test func withdrawingOnlyRateShowsLossOfAvailabilityInsteadOfInventingZero() async throws {
        var f = try FutureFixture()
        let target = try f.rate(12, "3000", kind: .salary)
        try f.postings()
        let review = try await f.review(target)
        let impact = try #require(review.impacts.first)
        #expect(try impact.before?.gross == cash("3020"))
        #expect(impact.after?.gross == nil && impact.earnedAfter.balance == nil)
        #expect(try impact.earnedAfter.paid == cash("50"))
        #expect(review.availabilityChanged && review.incomplete)
        var consent = review.approval
        consent.availability = false
        #expect(!consent.authorizes(review))
    }

    @Test func advancingOpenShiftNeedsExplicitAcknowledgement() async throws {
        var f = try FutureFixture()
        try f.rate(0, "10")
        let target = try f.rate(12, "20")
        f.facts = [.init(id: UUID(), link: nil, stage: .active(start: hour(2), expectedEnd: nil, breaks: []))]
        let review = try await f.review(target)
        #expect(review.ongoing)
        var consent = review.approval
        consent.ongoing = false
        #expect(!consent.authorizes(review))
        let page = try f.page()
        f.now = hour(5)
        let event = try await review.event(page: page, current: review.change, consent: review.approval, read: f.reader)
        #expect(event.recorded == hour(5))
    }
}
