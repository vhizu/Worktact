import Foundation
import Testing
@testable import Worktact

struct PayTrackingTests {
    private let owner = UUID()
    private let unpaid = UUID()
    private let paid = UUID()

    private var policy: BreakPolicy {
        BreakPolicy(kinds: [
            BreakKind(id: unpaid, name: "Meal", paid: false, countsTowardLimit: false, targetSeconds: 60),
            BreakKind(id: paid, name: "Rest", paid: true, countsTowardLimit: true)
        ], defaultKind: paid, limitSeconds: 300)
    }

    private func at(_ hour: Double) -> Date { Date(timeIntervalSinceReferenceDate: hour * 3600) }
    private func span(_ start: Double, _ end: Double) -> WorkInterval {
        WorkInterval(start: at(start), end: at(end))!
    }

    private func plan(_ start: Double, _ end: Double, title: String = "Shift",
                      id: OccurrenceKey? = nil) -> PlannedPeriod {
        PlannedPeriod(id: id ?? .init(profile: owner, origin: .extra(UUID())), title: title, colorRGB: 0,
                      span: span(start, end), zone: "UTC", typeVersion: nil, source: .extra,
                      repeatedStart: nil, repeatedEnd: nil)
    }

    private func page(_ hour: Double, shifts: [ActualShift], plans: [PlannedPeriod] = [],
                      absences: [OccurrenceKey: String] = [:], changes: [PlanChange] = []) -> TrackingPage {
        TrackingPage(range: span(0, 48), plan: .init(periods: plans, absences: absences, warnings: []),
                     shifts: shifts, exceptions: changes, conflicts: [], factConflicts: [], asOf: at(hour))
    }

    private func active(_ plan: PlannedPeriod) throws -> ActualShift {
        try ActualShift(id: UUID(), profile: owner, zone: "UTC", planned: plan, source: .automatic,
                        phase: .working(start: plan.span.start, deadline: plan.span.end),
                        policy: policy, now: plan.span.start)
    }

    private func closed(_ start: Double, _ end: Double, planned: PlannedPeriod? = nil) throws -> ActualShift {
        try ActualShift(id: UUID(), profile: planned?.id.profile ?? owner, zone: "UTC",
                        planned: planned, source: .manual, phase: .finished(span(start, end)),
                        policy: policy, now: at(end))
    }

    private func estimate(_ page: TrackingPage) throws -> PayProjection {
        let (source, _) = try page.earnings(profile: owner)
        let currency = try PayCurrency("RUB")
        let first = LocalDay(year: 2001, month: 1, day: 1)!
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                             scheme: .repeatingDays(anchor: first, length: 2), payments: [])
        var book = PayBook(profile: owner)
        try book.append(.init(id: calendar.id, profile: owner, recorded: at(-1),
                              entry: .calendar(calendar, credit: .beginning)))
        let rate = try PayMoney(amount: PayNumber("350"), currency: currency)
        let base = UUID(), premium = UUID()
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven), overlap: .reject,
            bases: [.init(id: base, formula: .hourly(rate))],
            additions: [.init(id: premium, formula: .premium(requiring: [.night],
                rate: .percent(PayNumber("20"), hourlyBase: base)))], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: at(0), rules: rules, zone: "UTC",
            night: NightBand(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!), specialDays: [],
            labels: [.init(component: base, text: "Rate"), .init(component: premium, text: "Night")])
        let change = PayTimeline.Change(id: UUID(), recorded: at(0), retiring: nil, replacement: version,
                                        historicalReason: nil)
        try book.append(.init(id: change.id, profile: owner, recorded: at(0), entry: .change(change)))
        let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency)
        return try PayProjection(book: book, bucket: bucket, source: source, asOf: page.asOf)
    }

    @Test func twelveHoursAcrossMidnightUseTheShiftPolicyAndDeductOnlyUnpaidRest() throws {
        var shift = try closed(20, 32)
        let full = try estimate(page(32, shifts: [shift]))
        #expect(full.actual.estimate.base?.amount.decimal == 4200)
        #expect(full.actual.settlement.gross?.amount.decimal == 4760)
        try shift.editRest(revision: shift.revision, now: at(33)) { ledger, bounds in
            try ledger.add(id: UUID(), kind: paid, span: span(23.5, 24), in: bounds)
            try ledger.add(id: UUID(), kind: unpaid, span: span(24, 24.5), in: bounds)
        }
        let source = page(33, shifts: [shift])
        let (work, labels) = try source.earnings(profile: owner)
        #expect(labels[.fact(shift.id)] == nil)
        #expect(try work.work(at: source.asOf).actual.first?.breaks.map(\.paid) == [true, false])
        let adjusted = try estimate(source)
        #expect(adjusted.actual.milliseconds == 41_400_000)
        #expect(adjusted.actual.estimate.base?.amount.decimal == 4025)
        #expect(adjusted.actual.settlement.gross?.amount.decimal == 4550)
        #expect(adjusted.remainingGross?.amount.decimal == 0)
    }

    @Test func activeRestStopsAtSnapshotAndOnlyTheActualDeadlineSuppliesTheRemainder() throws {
        let prior = plan(20, 32, title: "Original")
        let moved = plan(21, 36, title: "Updated", id: prior.id)
        let skipped = plan(33, 35), later = plan(36, 40), absent = plan(38, 41)
        var shift = try active(prior)
        try shift.editRest(revision: shift.revision, now: at(25.5)) { ledger, bounds in
            try ledger.start(id: UUID(), kind: unpaid, in: bounds)
        }
        let skip = try ActualShift(id: UUID(), profile: owner, zone: "UTC", planned: skipped,
                                   source: .manual, phase: .skipped, policy: policy, now: at(25))
        let read = page(26, shifts: [shift, skip], plans: [moved, skipped, later, absent], absences: [absent.id: "Off"])
        let (source, labels) = try read.earnings(profile: owner)
        let work = try source.work(at: read.asOf)
        #expect(source.pendingBreaks.isEmpty)
        #expect(work.actual.map(\.interval) == [span(20, 26)])
        #expect(work.actual.first?.breaks.first?.interval == span(25.5, 26))
        #expect(work.future.map(\.interval) == [span(26, 32), span(36, 40)])
        #expect(labels[.plan(moved.id.storageKey)] == "Updated")
        #expect(labels[.fact(shift.id)] == "Original")
        let value = try estimate(read)
        #expect(value.actual.settlement.gross?.amount.decimal == 2170)
        #expect(value.remainingGross?.amount.decimal == 3780)
        #expect(value.combined?.settlement.gross?.amount.decimal == 5950)
    }

    @Test func automaticEndWithAnOpenBreakRequiresCorrectionBeforeValuation() throws {
        let planned = plan(20, 32)
        var shift = try active(planned)
        let pause = UUID()
        try shift.editRest(revision: shift.revision, now: at(24)) { ledger, bounds in
            try ledger.start(id: pause, kind: unpaid, in: bounds)
        }
        for hour in [32.0, 40] {
            let read = page(hour, shifts: [shift], plans: [planned])
            let (source, _) = try read.earnings(profile: owner)
            #expect(source.pendingBreaks == [shift.id])
            #expect(throws: PayTrackingIssue.unfinishedBreaks([shift.id])) { try estimate(read) }
            let earlier = try read.earnings(profile: owner, coverage: IntervalSet([span(20, 24)])).0
            #expect(earlier.pendingBreaks.isEmpty)
            let disjoint = try read.earnings(profile: owner, coverage: IntervalSet([span(20, 23), span(27, 28)])).0
            #expect(disjoint.pendingBreaks == [shift.id])
            try shift.reconcile(at: at(hour))
        }
        try shift.editRest(revision: shift.revision, now: at(40)) { ledger, bounds in
            try ledger.correct(pause, kind: unpaid, span: span(24, 24.5), in: bounds)
        }
        let corrected = try estimate(page(40, shifts: [shift], plans: [planned]))
        #expect(corrected.actual.settlement.gross?.amount.decimal == 4550)
        #expect(corrected.remainingGross?.amount.decimal == 0)
    }

    @Test func reachedDeadlineIsClosedWithoutMutatingTheStoredShift() throws {
        let planned = plan(20, 32)
        let shift = try active(planned)
        let read = page(42, shifts: [shift], plans: [planned])
        let closed = try estimate(read)
        #expect(closed.actual.settlement.gross?.amount.decimal == 4760)
        #expect(closed.remainingGross?.amount.decimal == 0)
        #expect(read.shifts.first?.phase == .working(start: at(20), deadline: at(32)))
        let started = try estimate(page(20, shifts: [shift], plans: [planned]))
        #expect(started.actual.milliseconds == 0)
        #expect(started.remainingGross?.amount.decimal == 4760)
    }

    @Test func movedOutOfPeriodAndSkippedOccurrencesDoNotReappearAsFuturePlans() throws {
        let planned = plan(24, 30)
        var corrected = try closed(1, 5, planned: planned)
        try corrected.correct(to: span(-5, -2), revision: corrected.revision, now: at(15))
        let outside = try estimate(page(16, shifts: [corrected], plans: [planned]))
        #expect(outside.actual.milliseconds == 0)
        #expect(outside.remainingGross?.amount.decimal == 0)
        try corrected.skip(revision: corrected.revision, now: at(17))
        let absent = try estimate(page(18, shifts: [corrected], plans: [planned]))
        #expect(absent.actual.milliseconds == 0 && absent.remainingGross?.amount.decimal == 0)
    }

    @Test func absenceEditsNeverEraseActualsAndForeignProfilesStaySeparate() throws {
        let foreign = plan(12, 18, id: .init(profile: UUID(), origin: .extra(UUID())))
        let absent = plan(12, 15), worked = plan(16, 20)
        let facts = try [closed(8, 10, planned: foreign), closed(8, 10, planned: worked)]
        let changes = [absent, worked].map { PlanChange(id: $0.id, reason: "Off", operation: .absence) }
        let read = page(11, shifts: facts, plans: [foreign, absent, worked], changes: changes)
        let (source, labels) = try read.earnings(profile: owner)
        #expect(source.facts.map(\.id) == [facts[1].id])
        #expect(labels[.fact(facts[0].id)] == nil)
        let projected = try estimate(read)
        #expect(projected.actual.settlement.gross?.amount.decimal == 700)
        #expect(projected.remainingGross?.amount.decimal == 0)
    }

    @Test func manualWorkWithoutADeadlineHasNoInventedRemainingHours() throws {
        let shift = try ActualShift(id: UUID(), profile: owner, zone: "UTC", planned: nil, source: .manual,
                                    phase: .working(start: at(9), deadline: nil), policy: policy, now: at(9))
        let value = try estimate(page(11, shifts: [shift]))
        #expect(value.actual.settlement.gross?.amount.decimal == 700)
        #expect(value.remainingGross?.amount.decimal == 0)
    }

    @Test func automaticFactDisplacesItsReplacedRuleWhileAnExtraRemainsForecast() throws {
        let first = LocalDay(year: 2001, month: 1, day: 1)!
        let range = span(0, 48)
        let parts = [(8, 10), (12, 16)].map { start, end in
            WallPeriod(id: UUID(), start: WallTime(hour: start)!, end: WallTime(hour: end)!, endDayOffset: 0)
        }
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "Original", colorRGB: 0, periods: parts)
        let rule = PlanVersion(id: UUID(), effective: first,
                               pattern: .manual([first: [DaySlot(id: UUID(), type: type)]]))
        let original = try PlanResolver(profile: owner, zone: "UTC", versions: [rule], changes: []).resolve(in: range)
        try #require(original.periods.count == 2)
        let consent = TrackingConsent(profile: owner, decidedAt: at(0), firstStart: at(0))
        let shifts = try Attendance(profile: owner, plan: original, existing: [], policy: policy)
            .changes(consent: consent, now: at(11))
        let completed = try #require(shifts.first)
        let key = original.periods[0].id
        let updates = [
            PlanChange(id: key, reason: "Changed", operation: .replace("New", 0, span(18, 21))),
            PlanChange(id: original.periods[1].id, reason: "Leave", operation: .absence),
            PlanChange(id: .init(profile: owner, origin: .extra(UUID())), reason: "Add",
                       operation: .extra("Extra", 0, span(13, 15)))
        ]
        let revised = try PlanResolver(profile: owner, zone: "UTC", versions: [rule], changes: updates).resolve(in: range)
        let read = TrackingPage(range: range, plan: revised, shifts: shifts, exceptions: updates,
                                conflicts: [], factConflicts: [], asOf: at(11))
        let (work, names) = try read.earnings(profile: owner)
        #expect(names[.fact(completed.id)] == "Original")
        #expect(names[.plan(key.storageKey)] == "New")
        #expect(try work.work(at: read.asOf).future.map(\.interval) == [span(13, 15)])
        let value = try estimate(read)
        #expect(value.actual.settlement.gross?.amount.decimal == 700)
        #expect(value.remainingGross?.amount.decimal == 700)
        #expect(value.combined?.settlement.gross?.amount.decimal == 1400)
    }

    @Test func invalidReadTimesDuplicateFactsAndConflictingWorkFailClosed() throws {
        let row = plan(8, 10)
        let shift = try closed(8, 10, planned: row)
        let second = try closed(8, 9, planned: row)
        let read = page(11, shifts: [shift])
        #expect(throws: TrackingError.invalidWindow) {
            try read.earnings(profile: owner, coverage: IntervalSet([span(-1, 20)]))
        }
        #expect(throws: RestError.invalidTime) { try estimate(page(9, shifts: [shift])) }
        #expect(throws: TrackingError.duplicate) { try estimate(page(11, shifts: [shift, shift])) }
        #expect(throws: TrackingError.duplicate) { try estimate(page(11, shifts: [shift, second])) }
        #expect(throws: TrackingError.duplicate) { try estimate(page(11, shifts: [], plans: [row, row])) }
        #expect(throws: PayClock.Issue.overlappingInputs) { try estimate(page(11, shifts: [shift, closed(9, 10)])) }
        let conflict = try estimate(page(11, shifts: [shift], plans: [plan(12, 15), plan(14, 18)]))
        #expect(conflict.actual.settlement.gross?.amount.decimal == 700)
        #expect(conflict.forecastOverlap && conflict.combined == nil)
    }
}
