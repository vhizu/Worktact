import Foundation
import Testing
@testable import Worktact

struct ShiftOverviewTests {
    private let a = UUID()
    private let b = UUID()
    private let kind = UUID()
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }

    private func manual(_ profile: UUID, paid: Bool = false, end: Date? = nil) throws -> ActualShift {
        let sample = BreakKind(id: kind, name: "Sample", paid: paid, countsTowardLimit: true, targetSeconds: 10)
        return try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                               phase: .working(start: at(0), deadline: end),
                               policy: BreakPolicy(kinds: [sample], defaultKind: kind), now: at(0))
    }

    @Test func literalNumberedNamesCannotImpersonateAnAutomaticallyNumberedShift() throws {
        let c = UUID()
        let shifts = try [manual(a), manual(a), manual(b), manual(c)]
        let names = [a: "Sample", b: "Sample · № 1", c: "№ 1 · Sample"]
        let first = try ShiftOverview(profile: a, selectedID: nil, shifts: shifts, periods: [], now: at(5))
        let second = try ShiftOverview(profile: b, selectedID: shifts[2].id,
                                       shifts: shifts.reversed(), periods: [], now: at(6))
        for (index, shift) in first.active.enumerated() {
            let name = try #require(names[shift.profile])
            let expected = "№ " + String(index + 1) + " · " + name
            #expect(first.actionOwner(for: shift.id, names: names) == expected)
            #expect(second.actionOwner(for: shift.id, names: names) == expected)
        }
    }

    @Test func simultaneousShiftsRequireAnExplicitTarget() throws {
        let first = try manual(a)
        var second = try manual(b)
        let all = [first,second]
        let empty = try ShiftOverview(profile: a, selectedID: nil, shifts: all, periods: [], now: at(20))
        #expect(empty.needsSelection && empty.target == nil)
        let choice = try ShiftOverview(profile: a, selectedID: second.id, shifts: all, periods: [], now: at(20))
        #expect(choice.active.count == 2 && choice.profile == b)
        let target = try #require(choice.target)
        try target.verify(second, now: at(20))
        #expect(throws: TrackingError.wrongProfile) { try target.verify(first, now: at(20)) }
        try second.finish(at: at(21), revision: 1, now: at(21))
        #expect(throws: TrackingError.stale) { try target.verify(second, now: at(21)) }
        let remaining = try ShiftOverview(profile: b, selectedID: second.id,
                                          shifts: [first, second], periods: [], now: at(22))
        #expect(remaining.selected == first && remaining.profile == a)
        #expect(remaining.target != target)
        let names = [a: "Sample", b: "sample"]
        let titles = [a: "Profile 1 · Sample", b: "Profile 2 · sample"]
        #expect(remaining.actionOwner(for: first.id, names: names, titles: titles) == titles[a])
        #expect(remaining.actionOwner(for: second.id, names: names, titles: titles) == nil)
        #expect(choice.actionOwner(for: second.id, names: names, titles: titles) ==
                choice.actionOwner(for: second.id, names: names))
    }

    @Test func actionCaptionsFollowTheSelectedShiftInsteadOfThePreferredProfile() throws {
        let first = try manual(a)
        let other = try manual(b)
        let names = [a: "Sample A", b: "Sample B"]
        let overview = try ShiftOverview(profile: b, selectedID: first.id, shifts: [first, other], periods: [], now: at(5))
        let selected = try #require(overview.selected)
        #expect(overview.actionOwner(for: selected.id, names: names) == "Sample A")
        #expect(overview.actionOwner(for: other.id, names: names) == "Sample B")
        #expect(overview.actionOwner(for: selected.id, names: [b: "Sample B"]) == nil)
        #expect(overview.actionOwner(for: UUID(), names: names) == nil)
    }

    @Test func overlappingNamesAndMatchingStartTimesHaveStableDistinctCaptions() throws {
        let first = try manual(a)
        let other = try manual(b)
        let third = try manual(a)
        let names = [a: "Sample", b: "sample"]
        let shifts = [first, other, third]
        let initial = try ShiftOverview(profile: a, selectedID: nil, shifts: shifts, periods: [], now: at(5))
        let next = try ShiftOverview(profile: a, selectedID: other.id, shifts: shifts.reversed(), periods: [], now: at(6))
        let labels = try shifts.map { try #require(initial.actionOwner(for: $0.id, names: names)) }
        #expect(Set(labels.map { $0.lowercased() }).count == 3)
        for (index, value) in shifts.enumerated() {
            #expect(next.actionOwner(for: value.id, names: names) == labels[index])
        }
    }

    @Test func activeRestOverridesShiftCountdownAndKeepsSignedOverrun() throws {
        for paid in [false, true] {
            var work = try manual(a, paid: paid, end: at(100))
            let before = try ShiftMeter(work, now: at(10))
            #expect(before.primary == .working(elapsed: 10, remaining: 90))
            let id = UUID()
            try work.editRest(revision: 1, now: at(20)) { ledger, bounds in
                try ledger.start(id: id, kind: kind, in: bounds)
            }
            let during = try ShiftMeter(work, now: at(50))
            #expect(during.primary == .resting(elapsed: 30, targetRemaining: -20))
            #expect(during.workSeconds == 20 && during.progress == 0.5)
            #expect(during.rest.remainingSeconds == nil)
            #expect(during.excludingUnpaidRest?.seconds == (paid ? 50 : 20))
            let ended = try ShiftMeter(work, now: at(110))
            #expect(ended.primary == .finished && ended.rest.needsCorrection?.id == id)
            #expect(ended.excludingUnpaidRest == nil && ended.workSeconds == nil)
        }
    }

    @Test func detailShowsSubsecondBoundariesWithoutChangingElapsedTime() throws {
        let span = try #require(WorkInterval(start: at(54.875), end: at(91.125)))
        let actual = ShiftDisplay.interval(span, zone: "UTC", exact: true, fractions: true)
        #expect(actual.contains("875") && actual.contains("125"))
        #expect(ShiftDisplay.duration(span.seconds) == "00:00:36")
        #expect(span.seconds == 36.25)
        #expect(ShiftDisplay.stamp(at(60), zone: "UTC", exact: true, fractions: true) ==
                ShiftDisplay.stamp(at(60), zone: "UTC", exact: true))
    }

    @Test func displaySecondsReconcileWithoutChangingTimeForCalculations() throws {
        var work = try manual(a)
        let session = UUID()
        try work.editRest(revision: 1, now: at(2.25)) { ledger, bounds in
            try ledger.start(id: session, kind: kind, in: bounds)
        }
        try work.editRest(revision: 2, now: at(43)) { ledger, bounds in
            try ledger.finish(session, in: bounds)
        }
        try work.finish(at: at(53.25), revision: 3, now: at(54))
        let meter = try ShiftMeter(work, now: at(60))
        #expect(meter.workSeconds == 12.5 && meter.excludingUnpaidRest?.seconds == 12.5)
        #expect(ShiftDisplay.duration(meter.elapsed) == "00:00:53")
        #expect(ShiftDisplay.duration(meter.rest.allSeconds) == "00:00:40")
        let shown = try #require(meter.displayedWorkSeconds)
        #expect(ShiftDisplay.duration(shown) == "00:00:13")
        let date = try #require(WorkCalendar(timeZone: .gmt).localDay(containing: at(0)))
        let range = try WorkCalendar(timeZone: .gmt).dayInterval(on: date)
        let page = TrackingPage(range: range, plan: PlanWindow(periods: [], absences: [:], warnings: []),
                                shifts: [work], exceptions: [], conflicts: [], factConflicts: [], asOf: at(60))
        let summary = try page.summary(profile: a, night: nil)
        let report = try PeriodReport.calculate(profile: a, zone: "UTC", first: date, last: date, night: nil) { _ in page }
        #expect(summary.displayedWorkSeconds == shown && report.displayedWorkSeconds == shown)
        #expect(report.displayedSubset(report.outsidePlan) == shown)
        #expect(report.worked == 12.5 && report.recordedBreaks == 40.75)
        #expect(ShiftDisplay.worked(elapsed: 53.2, rest: 40.9, exact: 12.3) == 13)
        #expect(ShiftDisplay.worked(elapsed: 53.2, rest: 40.9, exact: 45.9, concurrent: true) == 45)
        #expect(ShiftDisplay.worked(elapsed: 53.2, rest: 40.9, exact: nil) == nil)
    }

    @Test func manualUnknownEndAndBackwardsClock() throws {
        let work = try manual(a)
        let meter = try ShiftMeter(work, now: at(40))
        #expect(meter.primary == .working(elapsed: 40, remaining: nil))
        #expect(meter.progress == nil && meter.rest.limitSeconds == nil)
        let earlier = try ShiftOverview(profile: a, selectedID: nil, shifts: [work], periods: [], now: at(-1))
        #expect(earlier.clockIssues == [work.id] && earlier.target == nil)
        #expect(throws: RestError.invalidTime) { try ShiftMeter(work, now: at(-1)) }
    }

    @Test func closedOrSkippedPlanDoesNotBecomeUpcomingAgain() throws {
        let span = try #require(WorkInterval(start: at(10), end: at(20)))
        func planned(_ profile: UUID) -> PlannedPeriod {
            PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())),
                          title: "Example", colorRGB: 0, span: span, zone: "UTC",
                          typeVersion: nil, source: .extra, repeatedStart: nil, repeatedEnd: nil)
        }
        let skipped = planned(a)
        let available = planned(a)
        let fact = try ActualShift(id: UUID(), profile: a, zone: "UTC", planned: skipped, source: .manual,
                                   phase: .skipped, policy: BreakPolicy(kinds: []), now: at(0))
        let rows = [skipped, available, available, planned(b)]
        let upcoming = try ShiftOverview(profile: a, selectedID: nil, shifts: [fact], periods: rows, now: at(5))
        #expect(upcoming.upcoming == available && upcoming.last == nil)
        let closed = try manual(a, end: at(12))
        let after = try ShiftOverview(profile: a, selectedID: nil, shifts: [fact,closed], periods: rows, now: at(13))
        #expect(after.currentPlan == [available] && after.active.isEmpty)
        #expect(after.last?.id == closed.id && after.last?.change == .automaticEnd)
        #expect(closed.revision == 1)
    }

    @Test func oldTargetCannotCommitAfterClockRollbackOrExpiration() throws {
        var work = try manual(a)
        try work.rescheduleEnd(at(120), revision: 1, now: at(50))
        let view = try ShiftOverview(profile: a, selectedID: nil, shifts: [work], periods: [], now: at(60))
        let target = try #require(view.target)
        #expect(throws: TrackingError.invalid) { try target.verify(work, now: at(40)) }
        #expect(throws: TrackingError.inactive) { try target.verify(work, now: at(120)) }
        #expect(throws: RestError.invalidTime) { try ShiftMeter(work, now: at(40)) }
        #expect(throws: TrackingError.invalid) { try work.finish(at: at(40), revision: 2, now: at(40)) }
        #expect(work.modified == at(50) && work.revision == 2)
    }
}
