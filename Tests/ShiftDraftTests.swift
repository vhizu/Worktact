import Foundation
import Testing
@testable import Worktact

struct ShiftDraftTests {
    private let owner = UUID()
    private let kind = BreakKind(id: UUID(), name: "Sample", paid: false, countsTowardLimit: true)

    private func t(_ second: Double) -> Date { Date(timeIntervalSinceReferenceDate: second) }

    private var policy: TrackingPolicy {
        var result = TrackingPolicy(profile: owner, zone: "UTC")
        result.breaks = BreakPolicy(kinds: [kind], defaultKind: kind.id)
        return result
    }

    private func active() throws -> ActualShift {
        try ActualShift(id: UUID(), profile: owner, zone: "UTC", planned: nil, source: .manual,
                        phase: .working(start: t(0), deadline: t(600)), policy: policy.breaks, now: t(0))
    }

    @Test func manualDraftAcceptsOpenOrKnownDeadlineAndRejectsFutureStart() throws {
        var input = ShiftDraft(.start, policy: policy, now: t(0))
        guard case .start(nil, let first, nil) = try input.operation(now: t(1)) else {
            Issue.record("Manual start should be open")
            return
        }
        #expect(first == t(0))
        input.hasEnd = true
        input.end = t(90000)
        guard case .start(nil, _, let end) = try input.operation(now: t(2)) else {
            Issue.record("Manual start should carry the chosen deadline")
            return
        }
        #expect(end == t(90000))
        #expect(throws: TrackingError.invalidWindow) { try input.operation(now: t(90000)) }
        input.start = t(100)
        #expect(throws: TrackingError.invalidWindow) { try input.operation(now: t(50)) }
    }

    @Test func sameBoundaryOrFutureWorkIsNotAddedToHistory() throws {
        var input = ShiftDraft(.add, policy: policy, now: t(50))
        input.start = t(50)
        #expect(throws: TrackingError.invalidWindow) { try input.operation(now: t(50)) }
        input.end = t(55)
        #expect(throws: TrackingError.invalidWindow) { try input.operation(now: t(50)) }
        guard case .add(let span) = try input.operation(now: t(60)) else {
            Issue.record("Expected a completed interval")
            return
        }
        #expect(span.seconds == 5)
    }

    @Test func previewDoesNotMutateShiftAndCannotBeRedirected() throws {
        let original = try active()
        var input = ShiftDraft(.deadline, policy: policy, source: original, now: t(100))
        input.end = t(90000)
        guard case let .edit(target, edit) = try input.operation(now: t(101)) else {
            Issue.record("Missing deadline operation")
            return
        }
        #expect(input.source == original)
        #expect(target == ShiftTarget(original))
        var other = try active()
        #expect(throws: TrackingError.stale) { try edit.apply(to: &other, target: target, now: t(101)) }
        var copy = original
        try edit.apply(to: &copy, target: target, now: t(101))
        #expect(copy.phase == .working(start: t(0), deadline: t(90000)))
        #expect(throws: TrackingError.stale) { try edit.apply(to: &copy, target: target, now: t(102)) }
    }

    @Test func interruptedBreakRequiresCorrectionAndBlocksInvalidShiftEdits() throws {
        var shift = try active()
        try ShiftEdit.startBreak(kind.id).apply(to: &shift, target: ShiftTarget(shift), now: t(30))
        var early = ShiftDraft(.finish, policy: policy, source: shift, now: t(200))
        early.end = t(25)
        #expect(throws: RestError.outsideShift) { try early.operation(now: t(200)) }
        early.end = t(100)
        guard case let .edit(target, end) = try early.operation(now: t(200)) else {
            Issue.record("Missing early finish")
            return
        }
        try end.apply(to: &shift, target: target, now: t(200))
        let meter = try ShiftMeter(shift, now: t(220))
        let pending = try #require(meter.rest.needsCorrection)
        #expect(meter.workSeconds == nil)
        var correction = ShiftDraft(.rest(pending), policy: policy, source: shift, now: t(220))
        correction.end = t(105)
        #expect(throws: RestError.outsideShift) { try correction.operation(now: t(220)) }
        correction.end = t(80)
        guard case let .edit(key, edit) = try correction.operation(now: t(220)) else {
            Issue.record("Missing interrupted break edit")
            return
        }
        try edit.apply(to: &shift, target: key, now: t(220))
        let complete = try ShiftMeter(shift, now: t(230))
        #expect(complete.workSeconds == 50)
        var boundaries = ShiftDraft(.correct, policy: policy, source: shift, now: t(230))
        boundaries.start = t(40)
        #expect(throws: RestError.outsideShift) { try boundaries.operation(now: t(230)) }
    }

    @Test func overlappingBreakDraftAndStartAreRejectedBeforeWrite() throws {
        var shift = try active()
        let rest = try #require(WorkInterval(start: t(50), end: t(80)))
        try ShiftEdit.addBreak(kind.id, rest).apply(to: &shift, target: ShiftTarget(shift), now: t(100))
        var next = ShiftDraft(.rest(nil), policy: policy, source: shift, now: t(160))
        next.start = t(79)
        #expect(throws: RestError.overlap) { try next.operation(now: t(160)) }
        next.start = t(80)
        _ = try next.operation(now: t(160))
        var move = ShiftDraft(.adjustStart, policy: policy, source: shift, now: t(160))
        move.start = t(51)
        #expect(throws: RestError.outsideShift) { try move.operation(now: t(160)) }
        #expect(shift.rest.sessions.count == 1)
    }

    @Test func readoutUsesAbsoluteTimeAndDistinguishesRepeatedLocalHours() throws {
        #expect(ShiftDisplay.duration(90061.3) == "25:01:01")
        #expect(ShiftDisplay.duration(0.3, countdown: true) == "00:00:01")
        #expect(ShiftDisplay.duration(-1) == "–")
        #expect(ShiftDisplay.duration(.infinity) == "–")
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let calendar = WorkCalendar(timeZone: zone)
        let day = try #require(LocalDay(year: 2024, month: 11, day: 3))
        let time = try #require(WallTime(hour: 1, minute: 30))
        let first = try calendar.resolve(time, on: day)
        let next = try #require(first.secondOccurrence)
        let earlier = ShiftDisplay.stamp(first.date, zone: zone.identifier)
        let later = ShiftDisplay.stamp(next, zone: zone.identifier)
        #expect(earlier != later)
    }
}
