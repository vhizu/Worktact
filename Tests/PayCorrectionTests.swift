import Foundation
import Testing
@testable import Worktact

private let first = LocalDay(year: 2001, month: 1, day: 1)!
private func at(_ hour: Int) -> Date { Date(timeIntervalSinceReferenceDate: TimeInterval(hour * 3600)) }
private func money(_ text: String) throws -> PayMoney {
    try PayMoney(amount: PayNumber(text), currency: PayCurrency("RUB"))
}

private struct CorrectionFixture: Sendable {
    let profile: WorkProfile
    let calendar: PayPeriodCalendar
    var book: PayBook
    var now = at(60)
    var revision: Int64 = 1
    var facts = [PayWorkSource.Fact]()

    init(currency: String? = "RUB", zone: String = "UTC") throws {
        var profile = WorkProfile(name: "Example", zone: zone)
        profile.currency = currency
        profile.revision = 1
        self.profile = profile
        calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .repeatingDays(anchor: first, length: 1),
                                         payments: [])
        book = PayBook(profile: profile.id)
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: at(-2),
                              entry: .calendar(calendar, credit: .beginning)))
    }

    mutating func worked(_ a: Int, _ b: Int) {
        let work = PayClock.Work(interval: WorkInterval(start: at(a), end: at(b))!, breaks: [])
        facts.append(.init(id: UUID(), link: nil, stage: .closed(work)))
    }

    mutating func rate(_ text: String, from: Int = 0, piece: Bool = false, salary: Bool = false,
                       conflicting: Bool = false) throws -> PayTimeline.Version {
        var base: [PayComponent<PayBase>] = [try .init(id: UUID(), formula: .hourly(money(text)))]
        if piece { base.append(try .init(id: UUID(), formula: .piece(money("5"), unit: "Q"))) }
        if salary { base.append(try .init(id: UUID(), formula: .salary(money("500"), basis: .full))) }
        var additions = [PayComponent<PayAddition>]()
        if conflicting {
            for _ in 0..<2 {
                additions.append(try .init(id: UUID(), formula: .premium(requiring: [.night], rate: .hourly(money("1")))))
            }
        }
        let rules = try PayRules(currency: PayCurrency("RUB"), rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: base, additions: additions, deductions: [])
        let keys = base.map(\.id) + additions.map(\.id)
        let version = PayTimeline.Version(id: UUID(), effective: at(from), rules: rules, zone: "UTC",
            night: NightBand(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!), specialDays: [],
            labels: keys.map { .init(component: $0, text: "Rate") })
        let change = PayTimeline.Change(id: UUID(), recorded: at(-1), retiring: nil, replacement: version, historicalReason: nil)
        try book.append(.init(id: change.id, profile: profile.id, recorded: at(-1), entry: .change(change)))
        return version
    }

    func page(_ request: PayRequest = PayRequest(day: first)) throws -> PayPage {
        try PayPage(profile: profile, book: book, workRevision: revision, request: request, now: now) { _ in
            (PayWorkSource(profile: profile.id, plans: [], facts: facts), [:])
        }
    }

    var reader: PayCorrectionRead {
        { profile, request in
            guard profile == self.profile.id else { throw PayBook.Issue.wrongProfile }
            return try self.page(request)
        }
    }

    func draft(_ version: PayTimeline.Version?, _ amount: String) throws -> PayCorrectionDraft {
        var result = try PayCorrectionDraft(page: page(), target: version)
        result.reason = "Updated agreement"
        if version != nil {
            result.recipe.bases[0].amount = amount
        } else {
            result.start.day = first
            result.start.time = WallTime(hour: 0)
            var line = PayComponentDraft(.hourly)
            line.name = "Hourly"
            line.amount = amount
            result.recipe.bases = [line]
            result.recipe.currency = "RUB"
            result.recipe.scale = 2
            result.recipe.rounding = .nearestEven
        }
        return result
    }

    mutating func receipt(to bucket: PayBucket) throws {
        let payment = try PaySettlement.Payment(id: UUID(), amount: money("40"), allocations: [bucket.id: PayNumber("40")])
        let operation = PayEvent.Receipt(payment: payment, received: at(12), purpose: "Advance", destinations: [bucket])
        try book.append(.init(id: payment.id, profile: profile.id, recorded: at(12), entry: .receipt(operation)))
    }
}

struct PayCorrectionTests {
    @Test func missingForecastCannotAuthorizeLossOfKnownActualEarnings() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100", salary: true)
        f.now = at(5)
        f.facts.append(.init(id: UUID(), link: nil,
                            stage: .active(start: at(5), expectedEnd: at(9), breaks: [])))
        let page = try f.page()
        var draft = try f.draft(old, "100")
        var premium = PayComponentDraft(.premiumRate)
        premium.name = "Additional"
        premium.amount = "50"
        premium.overtime = true
        draft.recipe.additions.append(premium)
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        #expect(try review.impacts.first?.after.actual.gross == money("500"))
        #expect(review.impacts.first?.after.forecast?.gross == nil && review.incomplete)
        let consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousInputs: true,
                                           previousAmounts: true, incomplete: true, ongoingWork: true)
        f.now = at(6)
        let fresh = try await PayCorrectionReview.prepare(page: f.page(), draft: draft, read: f.reader)
        #expect(fresh.impacts.first?.after.actual.gross == nil && fresh.incomplete)
        await #expect(throws: PayCorrectionIssue.stale) {
            try await review.event(page: page, current: draft, consent: consent, recorded: at(6), read: f.reader)
        }
    }

    @Test func elapsedWorkAfterPreviewCannotBypassApprovalOrDeadline() async throws {
        for ended in [false, true] {
            var f = try CorrectionFixture()
            let old = try f.rate("100")
            f.now = at(5)
            f.facts.append(.init(id: UUID(), link: nil,
                                 stage: .active(start: at(ended ? 4 : 5),
                                                expectedEnd: ended ? at(7) : nil, breaks: [])))
            let page = try f.page()
            let draft = try f.draft(old, "250")
            let review = try await PayCorrectionReview.prepare(page: page, draft: draft)
            var consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousAmounts: ended)
            #expect(review.ongoing && !consent.authorizes(review))
            consent.ongoingWork = true
            #expect(consent.authorizes(review))
            f.now = at(9)
            let issue: PayCorrectionIssue = ended ? .invalidBefore : .stale
            await #expect(throws: issue) {
                try await review.event(page: page, current: draft, consent: consent, recorded: at(9), read: f.reader)
            }
        }
    }

    @Test func explicitlyConfirmedRunningShiftUsesTheSameTermsAtSaveTime() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100")
        f.now = at(5)
        f.facts.append(.init(id: UUID(), link: nil, stage: .active(start: at(4), expectedEnd: nil, breaks: [])))
        let page = try f.page()
        let draft = try f.draft(old, "250")
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft)
        let consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousAmounts: true,
                                           ongoingWork: true)
        f.now = at(6)
        let event = try await review.event(page: page, current: draft, consent: consent, recorded: at(6), read: f.reader)
        try f.book.append(event)
        #expect(try f.page().projection().actual.settlement.gross == money("500"))
    }

    @Test func firstHistoricalRateWithoutACurrencyUsesRealWork() async throws {
        var f = try CorrectionFixture(currency: nil)
        f.now = at(26)
        f.worked(1, 4)
        f.worked(24, 26)
        let page = try f.page()
        #expect(page.window.currency == nil && page.window.bucket == nil)
        let draft = try f.draft(nil, "80")
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        #expect(try review.impacts.map(\.after.actual.gross) == [money("240"), money("160")])
        let consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true)
        let event = try await review.event(page: page, current: draft, consent: consent, recorded: at(27), read: f.reader)
        try f.book.append(event)
        f.now = at(27)
        #expect(try f.page().projection().actual.settlement.gross == money("240"))
    }

    @Test func closingAGapCanRestoreOtherCurrencyTotalsWithoutConvertingThem() async throws {
        var f = try CorrectionFixture()
        _ = try f.rate("90", from: 12)
        f.worked(8, 16)
        let page = try f.page()
        var draft = try f.draft(nil, "60")
        draft.recipe.currency = "EUR"
        let result = try await PayCorrectionReview.prepare(page: page, draft: draft)
        #expect(result.impacts.map(\.id.currency) == ["EUR", "RUB"])
        #expect(result.impacts.allSatisfy { $0.before.actual.gross == nil && $0.before.uncovered })
        let euro = try PayMoney(amount: PayNumber("240"), currency: PayCurrency("EUR"))
        #expect(try result.impacts.map(\.after.actual.gross) == [euro, money("360")])
        #expect(result.hasAmounts)
        #expect(result.impacts.allSatisfy { $0.after.milliseconds == 14_400_000 })
        let consent = PayCorrectionConsent(reviewID: result.id, changeHistory: true, previousAmounts: true)
        let event = try await result.event(page: page, current: draft, consent: consent, recorded: at(62))
        try f.book.append(event)
        f.now = at(62)
        for item in result.impacts {
            let request = PayRequest(day: first, currency: item.id.currency)
            #expect(try f.page(request).projection().actual.settlement == item.after.actual)
        }
    }

    @Test func anInvalidForecastBlocksReviewEvenWhenTheActualAmountIsKnown() async throws {
        var f = try CorrectionFixture()
        f.now = at(14)
        let old = try f.rate("40", conflicting: true)
        f.worked(10, 12)
        let page = try PayPage(profile: f.profile, book: f.book, workRevision: f.revision,
                               request: .init(day: first), now: f.now) { _ in
            let plan = PayWorkSource.Plan(link: "Shift", interval: WorkInterval(start: at(22), end: at(23))!)
            return (PayWorkSource(profile: f.profile.id, plans: [plan], facts: f.facts), [:])
        }
        let projection = try page.projection()
        #expect(try projection.actual.settlement.gross == money("80"))
        #expect(projection.forecastIssue != nil)
        let draft = try f.draft(old, "60")
        await #expect(throws: PayCorrectionIssue.invalidBefore) {
            try await PayCorrectionReview.prepare(page: page, draft: draft)
        }
    }

    @Test func reviewedReplacementStopsExactlyAtNextRuleAndHistoryReplays() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100")
        let next = try f.rate("200", from: 36)
        f.worked(1, 3)
        f.worked(34, 38)
        f.worked(49, 50)
        let original = f.book
        let draft = try f.draft(old, "120")
        let page = try f.page()
        let result = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        #expect(result.end == at(36))
        #expect(result.impacts.map(\.id.first) == [first, first.adding(days: 1)!])
        #expect(try result.impacts.map(\.before.actual.gross) == [money("200"), money("600")])
        #expect(try result.impacts.map(\.after.actual.gross) == [money("240"), money("640")])
        #expect(result.hasAmounts && !result.incomplete && !result.hasInputs)
        var consent = PayCorrectionConsent(reviewID: result.id, changeHistory: true)
        #expect(!consent.authorizes(result))
        consent.previousAmounts = true
        let event = try await result.event(page: page, current: draft, consent: consent, recorded: at(61), read: f.reader)
        #expect(f.book == original)
        try f.book.append(event)
        #expect(try !f.book.append(event))
        #expect(Array(f.book.history.dropLast()) == original.history)
        #expect(f.book.timeline.active == [result.replacement, next])
        let last = try #require(f.book.timeline.history.last)
        #expect(last.retiring == old.id && last.historicalReason == draft.reason && last.recorded == at(61))
        #expect(try PayBook(profile: f.profile.id, replay: f.book.history) == f.book)
        f.now = at(61)
        #expect(try f.page(PayRequest(day: first.adding(days: 2))).projection().actual.settlement.gross == money("200"))
    }

    @Test func existingInputsAreAuditableAndNeverSilentlyReassigned() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100", piece: true)
        f.worked(1, 3)
        let bucket = try #require(f.page().window.bucket)
        let fields = try PayInputs(version: old.id, fields: [.quantity("Q", earned: PayNumber("4"), remaining: nil)])
        try f.book.append(.init(id: UUID(), profile: f.profile.id, recorded: at(5),
                                entry: .factors(fields, destination: bucket, replacing: nil)))
        try f.receipt(to: bucket)
        let delta = try PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: money("10"),
                                                 direction: .increaseGross, reason: "Correction")
        try f.book.append(.init(id: delta.id, profile: f.profile.id, recorded: at(13),
                                entry: .adjustment(delta, date: at(13), destination: bucket)))
        let page = try f.page()
        let draft = try f.draft(old, "110")
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        let impact = try #require(review.impacts.first)
        #expect(try impact.before.actual.gross == money("230"))
        #expect(try impact.before.actual.balance == money("190"))
        #expect(try impact.after.actual.paid == money("40"))
        #expect(impact.after.actual.gross == nil && impact.after.actual.balance == nil)
        #expect(impact.previousInputs == fields.fields && impact.adjustments == 1)
        #expect(review.hasInputs && review.hasAmounts && review.incomplete)
        var consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousAmounts: true)
        #expect(!consent.authorizes(review))
        consent.previousInputs = true
        #expect(!consent.authorizes(review))
        consent.incomplete = true
        let event = try await review.event(page: page, current: draft, consent: consent, recorded: at(60), read: f.reader)
        try f.book.append(event)
        #expect(f.book.factors(for: bucket, version: old.id)?.value == fields)
        #expect(f.book.factors(for: bucket, version: review.replacement.id) == nil)
        #expect(f.book.receipts == page.book.receipts && f.book.adjustments == page.book.adjustments)
        #expect(try PayBook(profile: f.profile.id, replay: f.book.history) == f.book)
    }

    @Test func firstHistoricalRateValuesPreviouslyUnpricedWorkInItsOwnCurrency() async throws {
        var f = try CorrectionFixture(currency: "EUR")
        f.now = at(10)
        f.worked(1, 4)
        let page = try f.page()
        var draft = try f.draft(nil, "80")
        draft.start.time = WallTime(hour: 1)
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft)
        let impact = try #require(review.impacts.first)
        #expect(impact.before.actual.gross == nil && impact.before.uncovered)
        #expect(try impact.after.actual.gross == money("240"))
        #expect(impact.id.currency == "RUB")
        let consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true)
        let event = try await review.event(page: page, current: draft, consent: consent, recorded: at(11))
        try f.book.append(event)
        #expect(f.book.timeline.active == [review.replacement])
        #expect(f.book.timeline.history.first?.retiring == nil)
        #expect(f.book.timeline.history.first?.historicalReason == draft.reason)
    }

    @Test func initialCoverageCannotSilentlySplitExistingRules() async throws {
        var f = try CorrectionFixture()
        _ = try f.rate("90", from: 12)
        f.worked(8, 16)
        let page = try f.page()
        var draft = try f.draft(nil, "60")
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft)
        #expect(review.end == at(12))
        #expect(try review.impacts.first?.after.actual.gross == money("600"))
        draft.start.time = WallTime(hour: 12)
        #expect(throws: PayCorrectionIssue.notEarlier) { try draft.proposal(on: page) }
        draft.start.day = first.adding(days: 2)
        #expect(throws: PayCorrectionIssue.notPast) { try draft.proposal(on: page) }
    }

    @Test func incompleteReasonsUnchangedAndOutOfScopeRulesAreRejected() throws {
        var f = try CorrectionFixture()
        let version = try f.rate("50")
        let future = try f.rate("60", from: 72)
        let page = try f.page()
        var draft = try f.draft(version, "50")
        #expect(throws: PayCorrectionIssue.unchanged) { try draft.proposal(on: page) }
        draft.recipe.bases[0].amount = "60"
        for invalid in ["", "   ", "\u{200b}", "\u{0}"] {
            draft.reason = invalid
            #expect(throws: PayCorrectionIssue.reason) { try draft.proposal(on: page) }
        }
        draft.reason = "Corrected amount"
        draft.recipe.effective = at(1)
        #expect(throws: PayCorrectionIssue.changedScope) { try draft.proposal(on: page) }
        draft.recipe.effective = version.effective
        draft.recipe.currency = "EUR"
        #expect(throws: PayCorrectionIssue.changedScope) { try draft.proposal(on: page) }
        #expect(throws: PayCorrectionIssue.notPast) { try f.draft(future, "30").proposal(on: page) }
    }

    @Test func aReviewCannotAuthorizeAnotherDraftOrChangedWork() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100")
        f.worked(1, 3)
        let page = try f.page()
        let draft = try f.draft(old, "110")
        let result = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        let consent = PayCorrectionConsent(reviewID: result.id, changeHistory: true, previousAmounts: true)
        var changed = draft
        changed.reason = "Another edit"
        await #expect(throws: PayCorrectionIssue.stale) {
            try await result.event(page: page, current: changed, consent: consent, recorded: at(61), read: f.reader)
        }
        let unrelated = PayCorrectionConsent(reviewID: UUID(), changeHistory: true, previousAmounts: true)
        await #expect(throws: PayCorrectionIssue.unconfirmed) {
            try await result.event(page: page, current: draft, consent: unrelated, recorded: at(61), read: f.reader)
        }
        await #expect(throws: PayCorrectionIssue.stale) {
            try await result.event(page: page, current: draft, consent: consent, recorded: at(72), read: f.reader)
        }
        await #expect(throws: PayCorrectionIssue.missingPage) {
            try await PayCorrectionReview.prepare(page: page, draft: draft)
        }
        f.worked(5, 6)
        await #expect(throws: PayCorrectionIssue.stale) {
            try await result.event(page: page, current: draft, consent: consent, recorded: at(61), read: f.reader)
        }
        f.revision += 1
        await #expect(throws: PayCorrectionIssue.stale) {
            try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        }
    }

    @Test func repairingAnOverlapPreservesPaymentsAndNeedsExplicitConsent() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100", conflicting: true)
        f.worked(22, 23)
        let bucket = try #require(f.page().window.bucket)
        try f.receipt(to: bucket)
        let page = try f.page()
        let strict = PayError.overlappingPremiums(old.rules.additions.map(\.id))
        #expect(throws: strict) { try page.projection() }
        let diagnosis = try page.projection(diagnoseOverlaps: true)
        #expect(diagnosis.actual.settlement.gross == nil)
        #expect(diagnosis.actual.milliseconds == 3_600_000)
        #expect(diagnosis.conflicts.first?.labels == ["Rate", "Rate"])
        #expect(throws: strict) { try diagnosis.checkInputs(for: old.id) }
        var draft = try f.draft(old, "100")
        draft.recipe.overlap = .stack
        await #expect(throws: PayCorrectionIssue.invalidBefore) {
            try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        }
        draft.reviewConflicts = true
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        let firstDay = try #require(review.impacts.first)
        #expect(review.hasConflicts)
        #expect(firstDay.before.actual.gross == nil)
        #expect(try firstDay.before.actual.paid == money("40"))
        #expect(try firstDay.after.actual.gross == money("102"))
        #expect(try firstDay.after.actual.balance == money("62"))
        var consent = PayCorrectionConsent(reviewID: review.id)
        consent.changeHistory = true
        consent.previousAmounts = true
        #expect(!consent.authorizes(review))
        consent.unavailableTotals = true
        let replacement = try await review.event(page: page, current: draft, consent: consent,
                                                  recorded: f.now, read: f.reader)
        try f.book.append(replacement)
        #expect(try f.page().projection().actual.settlement.gross == money("102"))
        #expect(try f.page().projection().actual.settlement.paid == money("40"))
    }

    @Test func repairToleratesOnlyTheExistingConflictAndRetainsKnownActuals() async throws {
        var f = try CorrectionFixture()
        f.now = at(21)
        let old = try f.rate("100", conflicting: true)
        f.facts.append(.init(id: UUID(), link: nil,
                            stage: .active(start: at(20), expectedEnd: at(23), breaks: [])))
        let page = try f.page()
        let value = try page.projection(diagnoseOverlaps: true)
        #expect(try value.actual.settlement.gross == money("100"))
        #expect(value.conflicts.first?.forecast == true)
        #expect(value.combined?.settlement.gross == nil)
        var draft = try f.draft(old, "101")
        draft.reviewConflicts = true
        await #expect(throws: PayCorrectionIssue.invalidAfter) {
            try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        }
        draft.recipe.overlap = .stack
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
        let item = try #require(review.impacts.first)
        #expect(try item.before.actual.gross == money("100"))
        #expect(item.before.forecast?.gross == nil)
        #expect(try item.after.forecast?.gross == money("305"))
    }

    @Test func calculationFailuresOnEitherSideBlockTheReview() async throws {
        for broken in [false, true] {
            var f = try CorrectionFixture()
            let old = try f.rate("100", conflicting: broken)
            f.worked(22, 23)
            let page = try f.page()
            var draft = try f.draft(old, "105")
            if !broken {
                draft.recipe.nightStart = "22:00"
                draft.recipe.nightEnd = "06:00"
                for _ in 0..<2 {
                    var row = PayComponentDraft(.premiumRate)
                    row.name = "Night"
                    row.amount = "5"
                    row.night = true
                    draft.recipe.additions.append(row)
                }
            }
            let expected: PayCorrectionIssue = broken ? .invalidBefore : .invalidAfter
            await #expect(throws: expected) {
                try await PayCorrectionReview.prepare(page: page, draft: draft, read: f.reader)
            }
            #expect(f.book == page.book)
        }
    }

    @Test func futurePostingsAndOtherCalendarsAreVisibleWithoutSummingAcrossCalendars() async throws {
        var f = try CorrectionFixture()
        let old = try f.rate("100")
        let later = PayBucket(id: UUID(), calendar: f.calendar.id, first: first.adding(days: 6)!, currency: try PayCurrency("RUB"))
        try f.receipt(to: later)
        let another = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                            scheme: .custom(first: first, last: first.adding(days: 1)!), payments: [])
        try f.book.append(.init(id: another.id, profile: f.profile.id, recorded: at(13),
                                entry: .calendar(another, credit: .end)))
        f.worked(1, 3)
        let draft = try f.draft(old, "125")
        let result = try await PayCorrectionReview.prepare(page: f.page(), draft: draft, read: f.reader)
        #expect(result.impacts.count == 5)
        #expect(Set(result.impacts.map(\.id)).count == 5)
        #expect(result.impacts.filter { $0.id.first == first }.count == 2)
        #expect(try result.impacts.last?.after.actual.paid == money("40"))
    }

    @Test func repeatedHourRequiresAnExplicitOccurrenceAndSkippedHourIsInvalid() throws {
        var f = try CorrectionFixture(zone: "Europe/Berlin")
        f.now = Date(timeIntervalSince1970: 1_735_689_600)
        let page = try f.page()
        var draft = try f.draft(nil, "75")
        draft.start.day = LocalDay(year: 2024, month: 10, day: 27)
        draft.start.time = WallTime(hour: 2, minute: 30)
        #expect(throws: PayPostingIssue.fold) { try draft.proposal(on: page) }
        draft.start.occurrence = .earlier
        let first = try draft.proposal(on: page)
        draft.start.occurrence = .later
        #expect(try draft.proposal(on: page).effective.timeIntervalSince(first.effective) == 3600)
        draft.start.day = LocalDay(year: 2024, month: 3, day: 31)
        #expect(throws: WorkCalendar.ResolutionError.self) { try draft.proposal(on: page) }
    }

    @Test func aFutureOnlyCalendarCannotStandInForHistoricalReview() async throws {
        let profile = WorkProfile(name: "Test", zone: "UTC")
        var book = PayBook(profile: profile.id)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
            scheme: .custom(first: first.adding(days: 5)!, last: first.adding(days: 6)!), payments: [])
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: at(0),
                              entry: .calendar(calendar, credit: .beginning)))
        let page = try PayPage(profile: profile, book: book, workRevision: 1, request: .init(), now: at(24)) { _ in
            (PayWorkSource(profile: profile.id, plans: [], facts: []), [:])
        }
        #expect(throws: PayCorrectionIssue.noPeriods) {
            try PayCorrectionPeriods(page: page, start: at(0), end: nil)
        }
    }
}
