import Foundation
import Testing
@testable import Worktact

struct ModuleStoreTests {
    private struct Fixed: WorkClock {
        let hour: Int
        func now() -> Date { Date(timeIntervalSinceReferenceDate: Double(hour) * 3600) }
    }

    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let other = URL.temporaryDirectory.appending(path: UUID().uuidString)

    private func store() async throws -> (LocalRepository, WorkProfile, FoundationState) {
        let source = LocalRepository(root: root, clock: Fixed(hour: 0))
        let initial = try await source.open()
        var owner = WorkProfile(name: "Alpha", zone: "UTC")
        owner.currency = "RUB"
        let before = try await source.commit(.save(owner), revision: initial.revision)
        var options = before.preferences
        options.modules = [.workspace, .earnings]
        let ready = try await source.commit(.configure(options), revision: before.revision)
        return (source, try #require(ready.current), ready)
    }

    private func correction(_ text: String, _ direction: PaySettlement.Adjustment.Direction,
                            page: PayPage, destination: PayBucket) throws -> PayEvent {
        let money = try PayMoney(amount: PayNumber(text), currency: destination.currency)
        let value = PaySettlement.Adjustment(id: UUID(), period: destination.id, amount: money,
                                             direction: direction, reason: "Test")
        return try page.adjustment(value, date: page.now, recorded: page.now)
    }

    @Test func adjustmentOverflowRollsBackHistoryIndexesAndRevisionInItsDestination() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let writer = LocalRepository(root: root, clock: Fixed(hour: 20))
        _ = try await writer.open()
        let request = PayRequest(inventory: .destinations)
        let first = try await writer.payPage(owner.id, request: request)
        let window = try #require(first.window.bucket)
        let max = "999999999999999999.99"
        let original = try correction(max, .increaseGross, page: first, destination: window)
        _ = try await writer.savePay(original, expected: first.revision)
        let before = try await writer.payPage(owner.id, request: request)
        let settlement = try before.projection().actual.settlement
        #expect(settlement.gross?.amount.decimal.description == max)
        for kind: PaySettlement.Adjustment.Direction in [.increaseGross, .refundDeduction] {
            let excess = try correction("0.01", kind, page: before, destination: window)
            await #expect(throws: PayError.precisionLimit) {
                try await writer.savePay(excess, expected: before.revision)
            }
        }
        let opened = LocalRepository(root: root, clock: Fixed(hour: 20))
        _ = try await opened.open()
        let after = try await opened.payPage(owner.id, request: request)
        #expect(after.revision == before.revision && after.book.adjustments.count == 1)
        let verified = try after.projection().actual.settlement
        #expect(settlement == verified)
        let rows = try after.report().rows
        #expect(rows.first { $0.kind == .gross }?.amount?.decimal.description == max)
        let adjacent = try #require(after.window.choices.first { $0.first > window.first })
        let next = try correction(max, .reduceGross, page: after, destination: adjacent)
        _ = try await opened.savePay(next, expected: after.revision)
        let current = try await opened.payPage(owner.id, request: request)
        let excess = try correction("0.01", .reduceGross, page: current, destination: adjacent)
        await #expect(throws: PayError.precisionLimit) { try await opened.savePay(excess, expected: current.revision) }
        let later = try await opened.payPage(owner.id, request: .init(day: adjacent.first))
        #expect(later.revision == current.revision && later.book.adjustments.count == 1)
        let negative = try PayNumber("-" + max)
        #expect(try later.projection().actual.settlement.gross?.amount == negative)
        let balanced = try correction(max, .increaseGross, page: later, destination: adjacent)
        _ = try await opened.savePay(balanced, expected: later.revision)
    }

    @Test func deductionFromANegativeBalanceCanBeReviewedAndRepairedAfterRestart() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        let initial = try await source.payPage(owner.id, request: .init())
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                             scheme: .repeatingDays(anchor: day, length: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: owner.id, recorded: initial.now,
                             entry: .calendar(calendar, credit: .beginning))
        _ = try await source.savePay(start, expected: initial.revision)
        let page = try await source.payPage(owner.id, request: .init())
        let read: PayCorrectionRead = { try await source.payPage($0, request: $1) }
        var draft = PayVersionDraft(zone: "UTC", currencyCode: "RUB", source: nil, now: page.now)
        var rate = PayComponentDraft(.hourly)
        rate.name = "Rate"
        rate.amount = "350"
        var fixed = PayComponentDraft(.fixed)
        fixed.name = "Fixed"
        fixed.amount = "50"
        fixed.basis = .full
        var percent = PayComponentDraft(.percent)
        percent.name = "Percent"
        percent.amount = "10"
        percent.basis = .remaining
        draft.bases = [rate]
        draft.deductions = [fixed, percent]
        draft.rounding = .nearestEven
        draft.scale = 2
        draft.confirmed = true
        let version = try draft.version(forSaveAt: page.now)
        let preview = try PayCheckSample(start: version.effective).evaluate(version)
        #expect(preview.estimate.net?.amount.decimal == 3735)
        let proposed = try await PayFutureReview.adding(version, to: page, read: read)
        let event = try await proposed.checkedEvent(page: page, current: version, read: read)
        _ = try await source.savePay(event, expected: page.revision)

        let next = LocalRepository(root: root, clock: Fixed(hour: 25))
        _ = try await next.open()
        let later = try await next.payPage(owner.id, request: .init())
        let issue = PayError.negativeBasis(percent.id)
        let value = try later.projection()
        #expect(value.conflicts.map(\.error) == [issue])
        #expect(value.conflicts.first?.labels == ["Percent"])
        #expect(throws: issue) { try value.checkInputs(for: version.id) }
        #expect(value.actual.settlement.gross?.amount == .zero)
        #expect(value.actual.settlement.deductions == nil && value.actual.settlement.balance == nil)
        #expect(value.actual.settlement.net == nil && value.combined?.settlement.net == nil)
        let rows = try later.report().rows.filter { $0.stage == .actual }
        #expect(rows.contains { $0.kind == .deduction && $0.amount?.decimal == 50 && !$0.incomplete })
        #expect(rows.contains { $0.kind == .deduction && $0.amount == nil && $0.incomplete })
        #expect(rows.contains { $0.kind == .net && $0.amount == nil && $0.incomplete })
        let reader: PayCorrectionRead = { try await next.payPage($0, request: $1) }
        var repair = PayCorrectionDraft(page: later, target: version)
        repair.reason = "Replace invalid basis"
        repair.recipe.deductions[1].amount = "5"
        await #expect(throws: PayCorrectionIssue.invalidBefore) {
            try await PayCorrectionReview.prepare(page: later, draft: repair, read: reader)
        }
        repair.reviewConflicts = true
        await #expect(throws: PayCorrectionIssue.invalidAfter) {
            try await PayCorrectionReview.prepare(page: later, draft: repair, read: reader)
        }
        repair.recipe.deductions = []
        let review = try await PayCorrectionReview.prepare(page: later, draft: repair, read: reader)
        #expect(review.hasConflicts)
        var consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousAmounts: true)
        #expect(!consent.authorizes(review))
        consent.unavailableTotals = true
        let correction = try await review.event(page: later, current: repair, consent: consent,
                                                recorded: later.now, read: reader)
        _ = try await next.savePay(correction, expected: later.revision)
        let restored = LocalRepository(root: root, clock: Fixed(hour: 26))
        _ = try await restored.open()
        let final = try await restored.payPage(owner.id, request: .init())
        let corrected = try final.projection()
        #expect(corrected.conflicts.isEmpty)
        #expect(corrected.actual.settlement.net?.amount == .zero)
        #expect(final.book.decisionCount == later.book.decisionCount + 1)
        #expect(final.work.facts.isEmpty)
    }

    @Test func correctionLimitIncludesActualWorkAtCommit() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let writer = LocalRepository(root: root, clock: Fixed(hour: 20))
        _ = try await writer.open()
        let snapshot = try await writer.refreshTracking()
        let policy = try #require(snapshot.snapshot.policies[owner.id])
        let hour = try #require(WorkInterval(start: Fixed(hour: 10).now(), end: Fixed(hour: 11).now()))
        _ = try await writer.perform(.init(policy: policy, operation: .add(hour)), revision: snapshot.state.revision)
        let before = try await writer.payPage(owner.id, request: .init(inventory: .destinations))
        let window = try #require(before.window.bucket)
        #expect(try before.projection().actual.settlement.gross?.amount.decimal == 350)
        let over = try correction("999999999999999650", .increaseGross, page: before, destination: window)
        await #expect(throws: PayError.precisionLimit) { try await writer.savePay(over, expected: before.revision) }
        let fits = try correction("999999999999999649.99999999", .increaseGross, page: before, destination: window)
        _ = try await writer.savePay(fits, expected: before.revision)
        let checked = try await writer.payPage(owner.id, request: .init())
        #expect(try checked.projection().actual.settlement.gross?.amount.decimal.description == "999999999999999999.99999999")
    }

    @Test func activeNightShiftAcrossTwoStoredMonthsUsesOneValuationAndNoWrites() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let midnight = 31 * 24
        let clock = Fixed(hour: midnight + 6)
        let running = LocalRepository(root: root, clock: clock)
        _ = try await running.open()
        let initial = try await running.refreshTracking()
        let policy = try #require(initial.snapshot.policies[owner.id])
        let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: Fixed(hour: midnight - 6).now(), until: nil))
        let state = try await running.perform(command, revision: initial.state.revision)
        let id = try #require(state.snapshot.shifts.first?.id)
        let reopened = LocalRepository(root: root, clock: clock)
        _ = try await reopened.open()
        let page = try await reopened.payPage(owner.id, request: .init())
        let result = try await PayToday.prepare(page, shift: id) { owner, query in
            #expect(query.valuation == clock.now())
            return try await reopened.payPage(owner, request: query)
        }
        let entireShift = try PayMoney(amount: PayNumber("4760"), currency: PayCurrency("RUB"))
        #expect(result.shift == .time([entireShift], otherComponents: false))
        #expect(result.value?.actual.settlement.gross?.amount.decimal == 2520)
        let after = try await reopened.payPage(owner.id, request: .init())
        #expect(after.revision == page.revision && after.book.receipts.isEmpty)
    }

    @Test func receiptDraftCanBeConfirmedAfterNewWorkButNeverAfterAnotherPosting() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let editor = LocalRepository(root: root, clock: Fixed(hour: 20))
        _ = try await editor.open()
        let request = PayRequest(inventory: .destinations)
        let page = try await editor.payPage(owner.id, request: request)
        let bucket = try #require(page.window.bucket)
        let money = try PayMoney(amount: PayNumber("12.50"), currency: bucket.currency)
        let payment = PaySettlement.Payment(id: UUID(), amount: money, allocations: [bucket.id: money.amount])
        let event = try page.receipt(payment, received: page.now, purpose: "Test", recorded: Fixed(hour: 21).now())
        let writer = LocalRepository(root: root, clock: Fixed(hour: 21))
        let state = try await writer.open()
        let snapshot = try await writer.refreshTracking()
        let policy = try #require(snapshot.snapshot.policies[owner.id])
        let work = try #require(WorkInterval(start: Fixed(hour: 10).now(), end: Fixed(hour: 12).now()))
        let command = TrackingCommand(policy: policy, operation: .add(work))
        _ = try await writer.perform(command, revision: state.revision)
        let read: PayCorrectionRead = { try await writer.payPage($0, request: $1) }
        let retry = PayEditorRetry(original: page)
        await #expect(throws: StoreFailure.stale) { try await writer.savePay(event, expected: page.revision) }
        await #expect(throws: PayEditorRetry.Issue.confirm) {
            try await retry.independentRevision(for: event, confirmed: false, read: read)
        }
        let before = try await writer.payPage(owner.id, request: request)
        #expect(before.book.receipts.isEmpty && before.window.period == page.window.period)
        let revision = try await retry.independentRevision(for: event, confirmed: true, read: read)
        #expect(revision == before.revision)
        _ = try await writer.savePay(event, expected: revision)
        await #expect(throws: PayEditorRetry.Issue.stale) {
            try await retry.independentRevision(for: event, confirmed: true, read: read)
        }
        let result = try await writer.payPage(owner.id, request: request)
        #expect(result.book.receipts.count == 1)
        let actual = try result.projection().actual.settlement
        #expect(actual.paid == money && actual.gross?.amount.decimal == 700)
    }

    @Test func factorConsentCannotCrossAnOvertimeBoundaryInTheCommitQueue() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let first = try await source.payPage(owner.id, request: .init())
        let start = PayEvent(id: calendar.id, profile: owner.id, recorded: first.now, entry: .calendar(calendar, credit: .end))
        _ = try await source.savePay(start, expected: first.revision)
        let page = try await source.payPage(owner.id, request: .init())
        let currency = try PayCurrency("RUB")
        func cash(_ text: String) throws -> PayMoney { try PayMoney(amount: PayNumber(text), currency: currency) }
        let line = try PayComponent<PayBase>(id: UUID(), formula: .hourly(cash("100")))
        let extra = try PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.overtime], rate: .hourly(cash("60"))))
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [extra], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: first.now, rules: rules, zone: "UTC", night: nil, specialDays: [],
                                          labels: [.init(component: line.id, text: "Base"), .init(component: extra.id, text: "Extra")])
        let change = PayTimeline.Change(id: UUID(), recorded: page.now, retiring: nil, replacement: version, historicalReason: nil)
        let add = PayEvent(id: change.id, profile: owner.id, recorded: page.now, entry: .change(change))
        _ = try await source.savePay(add, expected: page.revision)
        let early = LocalRepository(root: root, clock: Fixed(hour: 4))
        _ = try await early.open()
        let ready = try await early.refreshTracking()
        let policy = try #require(ready.snapshot.policies[owner.id])
        let begin = TrackingOperation.start(plan: nil, at: Fixed(hour: 1).now(), until: nil)
        _ = try await early.perform(.init(policy: policy, operation: begin), revision: ready.state.revision)
        let initial = try await early.payPage(owner.id, request: .init())
        func input(_ hours: Int64) -> PayInputs {
            PayInputs(version: version.id, fields: [.afterPaidMilliseconds(hours * 3_600_000)])
        }
        func prepare(_ page: PayPage) throws -> (PayEvent, PayRevision) {
            let event = try page.factors(input(3))
            let before = try page.projection(diagnoseOverlaps: true)
            let after = try page.projection(adding: event, diagnoseOverlaps: true)
            var revision = page.revision
            revision.factorReview = try PayFactorReview(event: event, before: before, after: after, at: page.now, work: page.work)
            return (event, revision)
        }
        let late = LocalRepository(root: root, clock: Fixed(hour: 5))
        _ = try await late.open()
        let (firstThreshold, pending) = try prepare(initial)
        var approved = pending
        approved.factorReview?.allowAccrual = true
        await #expect(throws: PayCorrectionIssue.stale) { try await late.savePay(firstThreshold, expected: approved) }
        let unchanged = try await late.payPage(owner.id, request: .init())
        #expect(unchanged.revision == initial.revision && unchanged.book == initial.book)
        _ = try await early.savePay(initial.factors(input(9)), expected: initial.revision)
        let preview = try await early.payPage(owner.id, request: .init())
        let (event, original) = try prepare(preview)
        #expect(try preview.projection(adding: event).actual.settlement.gross == cash("300"))
        for accrual in [false, true] {
            var request = original
            request.factorReview?.allowAccrual = accrual
            await #expect(throws: PayCorrectionIssue.stale) { try await late.savePay(event, expected: request) }
        }
        let latest = try await late.payPage(owner.id, request: .init())
        #expect(latest.revision == preview.revision && latest.book == preview.book)
        let (updated, fresh) = try prepare(latest)
        #expect(try latest.projection().actual.settlement.gross == cash("400"))
        #expect(try latest.projection(adding: updated).actual.settlement.gross == cash("460"))
        let later = LocalRepository(root: root, clock: Fixed(hour: 6))
        _ = try await later.open()
        await #expect(throws: PayCorrectionIssue.stale) { try await later.savePay(updated, expected: fresh) }
        var confirmed = fresh
        confirmed.factorReview?.allowAccrual = true
        _ = try await later.savePay(updated, expected: confirmed)
        let saved = try await later.payPage(owner.id, request: .init())
        #expect(try saved.projection().actual.settlement.gross == cash("620"))
        #expect(saved.book.decisionCount == preview.book.decisionCount + 1)
    }

    @Test func skippedShiftStillFiltersOldEntriesButCannotBeAssignedToNewOnes() async throws {
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }
        let (source, owner, before) = try await store()
        let clock = Fixed(hour: 0)
        var prefs = before.preferences
        prefs.modules.insert(.schedule)
        let ready = try await source.commit(.configure(prefs), revision: before.revision)
        let editor = try await source.editor(for: owner.id)
        let interval = try #require(WorkInterval(start: clock.now(), end: Fixed(hour: 1).now()))
        let extra = PlanChange(id: OccurrenceKey(profile: owner.id, origin: .extra(UUID())),
                               reason: "Test", operation: .extra("Sample", 2, interval))
        let planned = try await source.perform(TrackingCommand(policy: editor.policy, operation: .exception(extra)),
                                               revision: ready.revision)
        let policy = try #require(planned.snapshot.policies[owner.id])
        let plan = try #require(planned.snapshot.periods.first)
        let start = TrackingCommand(policy: policy, operation: .start(plan: plan, at: nil, until: nil))
        let active = try await source.perform(start, revision: planned.state.revision)
        let fact = try #require(active.snapshot.shifts.first)
        let note = JournalDraft(occurred: clock.now(), zone: "UTC", shift: fact.id, title: "Sample")
        let saved = try await source.saveWorkspace(.record(id: UUID(), previous: nil, draft: note),
            owner: owner.id, generation: active.state.revision, staged: [:])
        let current = try #require(active.snapshot.policies[owner.id])
        let skip = TrackingCommand(policy: current, operation: .edit(ShiftTarget(fact), .skip))
        _ = try await source.perform(skip, revision: saved.state.revision)
        let target = LocalRepository(root: other, clock: clock)
        _ = try await target.open()
        let data = try await source.export()
        _ = try await target.restore(data, revision: 0)
        for store in [source, target] {
            let page = try await store.workspace(owner.id)
            let choices = try await store.shiftPage(owner.id, generation: page.generation, after: nil)
            #expect(page.shifts.isEmpty && choices.rows.isEmpty)
            let history = try await store.filterShiftPage(owner.id, generation: page.generation, after: nil)
            let row = try #require(history.rows.first)
            #expect(row.id == fact.id && row.skipped && history.rows.count == 1)
            var filter = WorkspaceFilters(today: clock.now())
            filter.shiftMode = .linked
            filter.shift = row.id
            let query = try filter.query(in: page.including(shift: row), locale: Locale(identifier: "en_US"))
            let result = try await store.journal(query, after: nil, generation: page.generation)
            #expect(result.records.count == 1 && result.records.first?.draft.shift == row.id)
            await #expect(throws: JournalIssue.missingLink) {
                try await store.saveWorkspace(.record(id: UUID(), previous: nil, draft: note),
                    owner: owner.id, generation: page.generation, staged: [:])
            }
        }
    }

    @Test func reusedCodesStayOnTheSelectedObjectRevisionThroughRestore() async throws {
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }
        let (db, owner, _) = try await store()
        let original = try JournalItem(id: UUID(), profile: owner.id, kind: .object,
                                       detail: .init(title: "Bin", assetCode: "Q-12"))
        let renamed = try original.updating(.init(title: "Bin", assetCode: "Q-13"), archived: false, expected: 1)
        let reused = try JournalItem(id: UUID(), profile: owner.id, kind: .object, detail: original.detail)
        let linked = UUID()
        let note = JournalDraft(occurred: Fixed(hour: 0).now(), zone: "UTC", object: .selected(original.reference),
                                text: "Value")
        var generation = try await db.workspace(owner.id).generation
        let changes: [WorkspaceChange] = [.catalog(previous: nil, value: original),
                                           .record(id: linked, previous: nil, draft: note),
                                           .catalog(previous: original, value: renamed),
                                           .catalog(previous: nil, value: reused)]
        for change in changes {
            generation = try await db.saveWorkspace(change, owner: owner.id, generation: generation,
                                                    staged: [:]).snapshot.generation
        }
        let archive = try await db.export()
        let imported = LocalRepository(root: other, clock: Fixed(hour: 1))
        let initial = try await imported.open()
        _ = try await imported.restore(archive, revision: initial.revision)
        let restarted = LocalRepository(root: other, clock: Fixed(hour: 2))
        _ = try await restarted.open()
        let view = try await restarted.workspace(owner.id)
        #expect(view.catalog.contains(renamed) && view.catalog.contains(reused))
        for (id, term, matches) in [(original.id, "q-12", true), (original.id, "Q-13", false),
                                    (reused.id, "q-12", false)] {
            let query = JournalQuery(profile: owner.id, object: .linked(id), text: term)
            let page = try await restarted.journal(query, after: nil, generation: view.generation)
            #expect(page.records.map(\.id) == (matches ? [linked] : []))
            if matches { #expect(page.records.first?.draft.object?.reference == original.reference) }
        }
    }

    private func price(_ source: LocalRepository, _ owner: WorkProfile) async throws -> FoundationState {
        let page = try await source.payPage(owner.id, request: PayRequest())
        let calendar = try PayPeriodCalendar(id: UUID(), zone: owner.zone, scheme: .monthly(startDay: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: owner.id, recorded: page.now, entry: .calendar(calendar, credit: .end))
        _ = try await source.savePay(start, expected: page.revision)
        await #expect(throws: StoreFailure.stale) { try await source.savePay(start, expected: page.revision) }
        let selected = try await source.payPage(owner.id, request: PayRequest())
        let currency = try PayCurrency("RUB")
        let line = PayComponent<PayBase>(id: UUID(), formula: .hourly(PayMoney(amount: try PayNumber("350"), currency: currency)))
        let premium = PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.night],
            rate: .percent(try PayNumber("20"), hourlyBase: line.id)))
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [premium], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: page.now, rules: rules, zone: owner.zone,
            night: try NightBand(start: #require(WallTime(hour: 22)), end: #require(WallTime(hour: 6))), specialDays: [],
            labels: [.init(component: line.id, text: "Rate"), .init(component: premium.id, text: "Night")])
        let change = PayTimeline.Change(id: UUID(), recorded: page.now, retiring: nil, replacement: version, historicalReason: nil)
        let event = PayEvent(id: change.id, profile: owner.id, recorded: page.now, entry: .change(change))
        return try await source.savePay(event, expected: selected.revision)
    }

    @Test(arguments: [false, true])
    func overtimeInputsRepriceAtCommitAndStayEditableWhenNightStarts(delayed: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        let page = try await source.payPage(owner.id, request: PayRequest())
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let event = PayEvent(id: calendar.id, profile: owner.id, recorded: page.now, entry: .calendar(calendar, credit: .end))
        _ = try await source.savePay(event, expected: page.revision)
        let selected = try await source.payPage(owner.id, request: PayRequest())
        let currency = try PayCurrency("RUB")
        func cash(_ text: String) throws -> PayMoney { try PayMoney(amount: PayNumber(text), currency: currency) }
        let base = try PayComponent<PayBase>(id: UUID(), formula: .hourly(cash("100")))
        let night = try PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.night], rate: .hourly(cash("20"))))
        let extra = try PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.overtime], rate: .hourly(cash("10"))))
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [base], additions: [night, extra], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: Fixed(hour: 1).now(), rules: rules, zone: "UTC",
            night: try NightBand(start: #require(WallTime(hour: 22)), end: #require(WallTime(hour: 6))), specialDays: [],
            labels: [.init(component: base.id, text: "Base"), .init(component: night.id, text: "Night"),
                     .init(component: extra.id, text: "Overtime")])
        let change = PayTimeline.Change(id: UUID(), recorded: page.now, retiring: nil, replacement: version, historicalReason: nil)
        let add = PayEvent(id: change.id, profile: owner.id, recorded: page.now, entry: .change(change))
        _ = try await source.savePay(add, expected: selected.revision)
        let early = LocalRepository(root: root, clock: Fixed(hour: 21))
        _ = try await early.open()
        let ready = try await early.refreshTracking()
        let policy = try #require(ready.snapshot.policies[owner.id])
        let start = TrackingOperation.start(plan: nil, at: Fixed(hour: 20).now(), until: nil)
        _ = try await early.perform(.init(policy: policy, operation: start), revision: ready.state.revision)
        let preview = try await early.payPage(owner.id, request: PayRequest())
        let input = PayInputs(version: version.id, fields: [.afterPaidMilliseconds(3_600_000)])
        let saved = try preview.factors(input)
        #expect(try preview.projection(adding: saved).actual.settlement.gross == cash("100"))
        if !delayed { _ = try await early.savePay(saved, expected: preview.revision) }
        let late = LocalRepository(root: root, clock: Fixed(hour: 23))
        _ = try await late.open()
        if delayed {
            let queued = PayEvent(id: saved.id, profile: saved.profile, recorded: Fixed(hour: 23).now(), entry: saved.entry)
            await #expect(throws: PayError.overlappingPremiums([night.id, extra.id])) {
                try await late.savePay(queued, expected: preview.revision)
            }
        }
        let active = try await late.payPage(owner.id, request: PayRequest())
        if delayed {
            #expect(active.revision == preview.revision)
            #expect(active.book == preview.book)
        } else {
            let diagnosis = try active.projection(diagnoseOverlaps: true)
            let part = try #require(diagnosis.actual.components.first)
            #expect(part.conflict?.labels == ["Night", "Overtime"])
            #expect(diagnosis.actual.settlement.gross == nil)
            let prior = try #require(active.book.factors(for: diagnosis.bucket, version: part.version.id))
            let draft = PayFactorsDraft(component: part, stored: prior.value)
            #expect(try draft.validated() == input)
        }
        let correction = try active.factors(.init(version: version.id, fields: [.afterPaidMilliseconds(14_400_000)]))
        _ = try await late.savePay(correction, expected: active.revision)
        let final = try await late.payPage(owner.id, request: PayRequest())
        #expect(try final.projection().actual.settlement.gross == cash("320"))
        #expect(final.work.facts.map(\.id) == active.work.facts.map(\.id))
        let fact = try #require(final.work.facts.first)
        guard case .active(let began, nil, let rests) = fact.stage else {
            Issue.record("The original open shift must be preserved")
            return
        }
        #expect(began == Fixed(hour: 20).now() && rests.isEmpty)
    }

    @Test func correctionUsesEachPeriodsOwnLedgerAndPreservesGlobalRemainder() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let days = try [1, 2, 3, 7].map { month in
            try #require(LocalDay(year: 2001, month: month, day: 1))
        }
        let currency = try PayCurrency("RUB")
        for (index, day) in days.enumerated() {
            let page = try await source.payPage(owner.id, request: .init(day: day))
            let bucket = try #require(page.window.bucket)
            let received = try PayNumber(String((index + 1) * 100))
            let money = try PayMoney(amount: received.adding(PayNumber("5")), currency: currency)
            let payment = PaySettlement.Payment(id: UUID(), amount: money, allocations: [bucket.id: received])
            let event = try page.receipt(payment, received: page.now, purpose: "Test", recorded: page.now)
            _ = try await source.savePay(event, expected: page.revision)
        }
        let later = LocalRepository(root: root, clock: Fixed(hour: 65 * 24))
        _ = try await later.open()
        let page = try await later.payPage(owner.id, request: .init())
        let target = try #require(page.book.timeline.active.first)
        let period = try #require(page.window.bucket)
        #expect(period.first == days[2] && page.book.receipts.count == 1)
        #expect(page.book.decisionCount == 6 && page.book.history.count == 3)
        let operations = try await later.payOperations(page.revision, bucket: period, before: nil)
        #expect(operations.events.count == 4 && operations.before == nil)
        let read: PayCorrectionRead = { try await later.payPage($0, request: $1) }
        var draft = PayCorrectionDraft(page: page, target: target)
        draft.recipe.bases[0].amount = "375"
        draft.reason = "Updated agreement"
        let review = try await PayCorrectionReview.prepare(page: page, draft: draft, read: read)
        #expect(review.impacts.map(\.id.first) == days)
        let paid = review.impacts.map { $0.before.actual.paid.amount.decimal }
        #expect(paid == [100, 200, 300, 400])
        for impact in review.impacts {
            #expect(impact.after.actual.paid == impact.before.actual.paid)
            #expect(impact.before.actual.unallocated.amount.decimal == 20)
            #expect(impact.after.actual.unallocated == impact.before.actual.unallocated)
        }
        let consent = PayCorrectionConsent(reviewID: review.id, changeHistory: true, previousAmounts: true)
        let correction = try await review.event(page: page, current: draft, consent: consent, recorded: page.now, read: read)
        _ = try await later.savePay(correction, expected: page.revision)
        await #expect(throws: StoreFailure.stale) {
            try await later.payOperations(page.revision, bucket: period, before: nil)
        }
        let result = try await later.payPage(owner.id, request: .init(day: days[3]))
        #expect(try result.projection().actual.settlement.paid.amount.decimal == 400)
        _ = try await later.export()
    }

    @Test func trackingDrivesSeparateChecklistRunsAndPreservesTheyAreUniqueAfterRestart() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, state) = try await store()
        let slot = ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 2)))
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let schedule = ChecklistSchedule(zone: owner.zone, first: day, rhythm: .every(days: 1), slots: [slot])
        let draft = ChecklistDraft(title: "A", items: [.init(id: UUID(), title: "B", required: true)],
                                   atShiftStart: true, schedule: schedule)
        let list = try ChecklistTemplate(profile: owner.id, schema: draft)
        let saved = try await source.saveWorkspace(.checklist(previous: nil, value: list),
                                                   owner: owner.id, generation: state.revision, staged: [:])
        let first = try await source.refreshTracking()
        #expect(first.state == saved.state && first.checklistDeadline == Fixed(hour: 2).now())
        let policy = try #require(first.snapshot.policies[owner.id])
        let start = TrackingCommand(policy: policy, operation: .start(plan: nil, at: nil, until: nil))
        let active = try await source.perform(start, revision: first.state.revision)
        let shift = try #require(active.snapshot.shifts.first)
        #expect(!active.checklistIssue && active.snapshot.reminders.isEmpty)
        let firstRun = try await source.workspace(owner.id)
        #expect(firstRun.runs.map(\.source) == [.shift(shift.id)])
        let later = LocalRepository(root: root, clock: Fixed(hour: 3))
        _ = try await later.open()
        let after = try await later.refreshTracking()
        #expect(after.state.revision == active.state.revision + 1)
        #expect(after.checklistDeadline == Fixed(hour: 26).now())
        let repeated = try await later.refreshTracking()
        #expect(repeated.state == after.state && repeated.checklistDeadline == after.checklistDeadline)
        let runs = try await later.workspace(owner.id)
        #expect(runs.runs.count == 2)
        #expect(Set(runs.runs.map(\.source)) == [.shift(shift.id), .scheduled(slot: slot.id, day: day)])
    }

    @Test func futureWithdrawalAtEffectiveInstantRollsBackDecisionAndRevision() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        _ = try await price(source, owner)
        let initial = try await source.payPage(owner.id, request: PayRequest())
        let live = try #require(initial.book.timeline.active.first)
        let later = PayTimeline.Version(id: UUID(), effective: Fixed(hour: 5).now(), rules: live.rules,
                                        zone: live.zone, night: live.night, specialDays: live.specialDays,
                                        labels: live.labels)
        let change = PayTimeline.Change(id: UUID(), recorded: initial.now, retiring: nil,
                                        replacement: later, historicalReason: nil)
        let insert = PayEvent(id: change.id, profile: owner.id, recorded: initial.now, entry: .change(change))
        let queued = LocalRepository(root: root, clock: Fixed(hour: 6))
        _ = try await queued.open()
        await #expect(throws: StoreFailure.stale) { try await queued.savePay(insert, expected: initial.revision) }
        let unchanged = try await queued.payPage(owner.id, request: PayRequest())
        #expect(unchanged.revision == initial.revision && unchanged.book.history == initial.book.history)
        let expected = try await source.savePay(insert, expected: initial.revision)
        let page = try await source.payPage(owner.id, request: PayRequest())
        let read: PayCorrectionRead = { try await source.payPage($0, request: $1) }
        let withdrawal = PayFutureChange(target: later, replacement: nil)
        let review = try await PayFutureReview.prepare(page: page, change: withdrawal, read: read)
        let consent = PayFutureConsent(reviewID: review.id, confirmed: true)
        let event = try await review.event(page: page, current: withdrawal, consent: consent, read: read)
        let late = LocalRepository(root: root, clock: Fixed(hour: 5))
        let reopened = try await late.open()
        #expect(reopened == expected)
        await #expect(throws: StoreFailure.stale) { try await late.savePay(event, expected: page.revision) }
        let after = try await late.payPage(owner.id, request: PayRequest())
        #expect(after.revision == page.revision && after.book == page.book)
        #expect(after.book.timeline.active == [live, later])
    }

    @Test func nightAndJournalSurviveModuleChangesRestartAndFullReplacement() async throws {
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }
        let (setup, owner, _) = try await store()
        let priced = try await price(setup, owner)
        let now = Fixed(hour: 32)
        let source = LocalRepository(root: root, clock: now)
        let initial = try await source.open()
        #expect(initial == priced)
        let fresh = try await source.refreshTracking()
        let before = try await source.workspace(owner.id)
        let policy = try #require(fresh.snapshot.policies[owner.id])
        let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: Fixed(hour: 20).now(), until: nil))
        let running = try await source.perform(command, revision: fresh.state.revision)
        let work = try await source.workspace(owner.id)
        let shift = try #require(work.suggestedShift)
        #expect(work.generation == running.state.revision)
        let draft = JournalDraft(occurred: now.now(), zone: "UTC", shift: shift, title: "Alpha")
        let commandID = UUID()
        let change = WorkspaceChange.record(id: commandID, previous: nil, draft: draft)
        await #expect(throws: JournalIssue.stale) {
            try await source.saveWorkspace(change, owner: owner.id, generation: before.generation, staged: [:])
        }
        let saved = try await source.saveWorkspace(change, owner: owner.id, generation: work.generation, staged: [:])
        let query = JournalQuery(profile: owner.id)
        let page = try await source.journal(query, after: nil, generation: saved.snapshot.generation)
        #expect(page.records.map(\.id) == [commandID])
        var options = saved.state.preferences
        options.hideTodayEarnings = true
        options.modules = []
        let off = try await source.commit(.configure(options), revision: saved.state.revision)
        await #expect(throws: TrackingIssue.disabled) { try await source.workspace(owner.id) }
        await #expect(throws: TrackingIssue.disabled) { try await source.payPage(owner.id, request: PayRequest()) }
        let data = try await source.export()
        #expect(data.starts(with: ArchiveFrames.extended))
        let target = LocalRepository(root: other, clock: now)
        _ = try await target.open()
        let preview = try await target.report(data)
        #expect(preview.state == off)
        #expect(preview.tracking.shifts == 1 && preview.tracking.payDecisions == 2 && preview.tracking.workspaceRevisions == 1)
        let restored = try await target.restore(data, revision: 0)
        let again = try await target.restore(data, revision: restored.revision)
        #expect(again == restored)
        #expect(again.preferences.hideTodayEarnings)
        var returning = again.preferences
        returning.modules = saved.state.preferences.modules
        returning.resetCardOrder()
        let enabled = try await target.commit(.configure(returning), revision: again.revision)
        let restart = LocalRepository(root: other, clock: now)
        let reopened = try await restart.open()
        #expect(reopened.preferences.hideTodayEarnings)
        #expect(!reopened.preferences.availableCards.contains { $0.id == .income && $0.visible })
        let earnings = try await restart.payPage(owner.id, request: PayRequest())
        #expect(earnings.book.history.count == 2)
        #expect(try earnings.projection().actual.settlement.gross?.amount.decimal == 4760)
        let entries = try await restart.journal(query, after: nil, generation: enabled.revision)
        #expect(entries == page)
        let retained = try await restart.workspace(owner.id)
        #expect(retained.suggestedShift == shift)
    }

    @Test func archivedRecordsAreReadableAndRemainImmutableUntilReactivation() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, _) = try await store()
        let priced = try await price(source, owner)
        let draft = JournalDraft(occurred: Fixed(hour: 0).now(), zone: owner.zone, title: "A")
        let note = WorkspaceChange.record(id: UUID(), previous: nil, draft: draft)
        let saved = try await source.saveWorkspace(note, owner: owner.id, generation: priced.revision, staged: [:])
        let archived = try await source.commit(.archive(owner.id, true), revision: saved.state.revision)
        #expect(archived.active.isEmpty)
        let snapshot = try await source.workspace(owner.id)
        let page = try await source.payPage(owner.id, request: PayRequest())
        let query = JournalQuery(profile: owner.id)
        let records = try await source.journal(query, after: nil, generation: snapshot.generation)
        #expect(snapshot.archived && page.profile.archived)
        #expect(records.records.first?.draft == draft)
        #expect(page.book.history.count == 2)
        #expect(try page.projection().actual.milliseconds == 0)
        let history = try page.projection()
        #expect(history.forecastIssue == .archived && history.combined == nil && history.remainingGross == nil)
        let report = try page.report()
        #expect(report.rows.allSatisfy { $0.stage == .actual })
        let first = try #require(page.book.history.first)
        await #expect(throws: TrackingIssue.inactiveProfile) {
            try await source.savePay(first, expected: page.revision)
        }
        await #expect(throws: TrackingIssue.inactiveProfile) {
            try await source.saveWorkspace(note, owner: owner.id, generation: archived.revision, staged: [:])
        }
        let restored = try await source.commit(.archive(owner.id, false), revision: archived.revision)
        let after = try await source.journal(query, after: nil, generation: restored.revision)
        let earnings = try await source.payPage(owner.id, request: PayRequest())
        #expect(after == records && earnings.book == page.book && !earnings.profile.archived)
    }

    @Test func payAndWorkspaceChangesInvalidateEachOtherAndOldRestoreConsent() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let (source, owner, state) = try await store()
        let initial = try await source.export()
        let pay = try await source.payPage(owner.id, request: PayRequest())
        let old = try await source.workspace(owner.id)
        let first = JournalDraft(occurred: pay.now, zone: owner.zone, title: "A")
        let changed = try await source.saveWorkspace(.record(id: UUID(), previous: nil, draft: first),
            owner: owner.id, generation: old.generation, staged: [:])
        let calendar = try PayPeriodCalendar(id: UUID(), zone: owner.zone, scheme: .monthly(startDay: 3), payments: [])
        let event = PayEvent(id: calendar.id, profile: owner.id, recorded: pay.now, entry: .calendar(calendar, credit: .end))
        await #expect(throws: StoreFailure.stale) { try await source.savePay(event, expected: pay.revision) }
        await #expect(throws: StoreFailure.stale) { try await source.restore(initial, revision: state.revision) }
        let priced = try await price(source, owner)
        await #expect(throws: JournalIssue.stale) {
            try await source.journal(JournalQuery(profile: owner.id), after: nil, generation: changed.snapshot.generation)
        }
        let clean = try await source.restore(initial, revision: priced.revision)
        let empty = try await source.payPage(owner.id, request: PayRequest())
        #expect(empty.book.history.isEmpty)
        let snapshots = try await source.snapshots()
        let safety = try #require(snapshots.first(where: { $0.kind == .safety }))
        let saved = try await source.data(for: safety)
        let report = try await source.report(saved)
        #expect(report.tracking.payDecisions == 2 && report.tracking.workspaceRevisions == 1)
        _ = try await source.restore(saved, revision: clean.revision)
        let restored = try await source.workspace(owner.id)
        let rows = try await source.journal(JournalQuery(profile: owner.id), after: nil, generation: restored.generation)
        #expect(rows.records.first?.draft == first)
    }
}
