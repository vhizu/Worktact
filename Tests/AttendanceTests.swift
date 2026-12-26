import Foundation
import Testing
@testable import Worktact

struct AttendanceTests {
    private let profile = UUID()
    private let kind = UUID()
    private var policy: BreakPolicy {
        let rest = BreakKind(id: kind, name: "Example", paid: false, countsTowardLimit: true)
        return BreakPolicy(kinds: [rest], defaultKind: kind)
    }
    private func time(_ h: Double) -> Date {
        Date(timeIntervalSinceReferenceDate: h * 3600)
    }
    private func span(_ a: Double, _ b: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: time(a), end: time(b)))
    }
    private func row(_ a: Double, _ b: Double, key: UUID = UUID()) throws -> PlannedPeriod {
        PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(key)), title: "Sample",
                      colorRGB: 0, span: try span(a,b), zone: "UTC", typeVersion: nil, source: .extra,
                      repeatedStart: nil, repeatedEnd: nil)
    }
    private func ledger(_ rows: [PlannedPeriod], _ shifts: [ActualShift] = []) -> Attendance {
        Attendance(profile: profile, plan: PlanWindow(periods: rows, absences: [:], warnings: []),
                   existing: shifts, policy: policy)
    }
    private func consent(_ h: Double) -> TrackingConsent {
        TrackingConsent(profile: profile, decidedAt: time(h), firstStart: time(h))
    }

    @Test func optInAndRelaunchAreIndependentOfAnchor() throws {
        let rows = try [row(-12,4), row(8,12), row(16,20), row(24,60), row(70,78)]
        let off = try ledger(rows).changes(consent: nil, now: time(40))
        #expect(off.isEmpty)
        let first = try ledger(rows).changes(consent: consent(0), now: time(24))
        try #require(first.count == 3)
        #expect(first.map(\.planned) == [rows[1],rows[2],rows[3]])
        #expect(first[2].phase == .working(start: time(24), deadline: time(60)))
        let copy = try JSONDecoder().decode([ActualShift].self, from: JSONEncoder().encode(first))
        let retry = try ledger(rows, copy).changes(consent: consent(0), now: time(58))
        #expect(retry.isEmpty)
        let later = try ledger(rows, copy).changes(consent: nil, now: time(80))
        #expect(later.count == 1)
        #expect(later.first?.id == first[2].id)
        #expect(later.first?.phase == .finished(rows[3].span))
        let resumed = try ledger(rows, Array(copy.prefix(2)) + later).changes(consent: consent(80), now: time(90))
        #expect(resumed.isEmpty)
    }

    @Test func historyKeepsOnlyChosenOccurrencesAcrossYears() throws {
        let range = try span(1, 24 * 366 * 4)
        var review = HistorySelection(range: range)
        let first = try #require(review.page(from: time(1)))
        let second = try #require(review.page(from: first.end))
        #expect(review.previous(before: second.start) == first)
        #expect(review.previous(before: first.start) == nil)
        #expect(review.page(from: range.end) == nil)
        #expect(second.start == time(673))
        let rows = try [row(2,4), row(672,690), row(673,688)]
        let a = try ledger(rows).preview(starts: first, now: range.end)
        let b = try ledger(rows).preview(starts: second, now: range.end)
        #expect(a.candidates.count == 2 && b.candidates.count == 1)
        review.set(.asPlanned, for: rows[1], on: b)
        #expect(review.count == 0)
        review.set(.adjusted(try span(674,677)), for: rows[2], on: b)
        review.set(.asPlanned, for: rows[0], on: a)
        #expect(review.count == 2 && review.seconds == 5 * 3600)
        let pages = try review.pages(for: profile, now: range.end)
        #expect(pages.map { $0.preview.candidates } == [[rows[0]], [rows[2]]])
        #expect(throws: TrackingError.outdatedPreview) { try review.pages(for: UUID(), now: range.end) }
        #expect(throws: TrackingError.invalidWindow) { try review.pages(for: profile, now: time(680)) }
        review.set(nil, for: rows[0], on: a)
        let picked = try review.pages(for: profile, now: range.end)
        #expect(picked.count == 1 && review.seconds == 3 * 3600)
    }

    @Test func historyRequiresSelectionAndPreservesCorrections() throws {
        let rows = try [row(0,6), row(8,12), row(16,22), row(23,30)]
        let book = ledger(rows)
        let preview = try book.preview(starts: span(1,23), now: time(23))
        #expect(preview.candidates == [rows[1],rows[2]])
        let cancel = try book.confirm(preview, choices: [:], now: time(23))
        #expect(cancel.isEmpty)
        let corrected = try span(9,11)
        let choices = [rows[1].id: HistoryPreview.Choice.adjusted(corrected)]
        let insert = try book.confirm(preview, choices: choices, now: time(23))
        let item = try #require(insert.first)
        #expect(item.source == .confirmedHistory)
        #expect(item.phase == .finished(corrected))
        #expect(item.planned == rows[1])
        let replay = try ledger(rows, insert).confirm(preview, choices: choices, now: time(24))
        #expect(replay.isEmpty)
        let automatic = try ledger(rows, insert).changes(consent: consent(23), now: time(32))
        #expect(automatic.map(\.planned) == [rows[3]])
        #expect(throws: TrackingError.outdatedPreview) {
            try ledger([]).confirm(preview, choices: choices, now: time(24))
        }
    }

    @Test func stalePreviewDoesNotApproveNewTimesOrFutureCorrections() throws {
        let key = UUID()
        let plan = try row(0,8,key: key)
        let updated = try row(1,7,key: key)
        let preview = try ledger([plan]).preview(starts: span(0,6), now: time(6))
        #expect(throws: TrackingError.outdatedPreview) {
            try ledger([updated]).confirm(preview, choices: [plan.id: .asPlanned], now: time(6))
        }
        #expect(throws: RestError.invalidTime) {
            try ledger([plan]).confirm(preview, choices: [plan.id: .adjusted(try span(1,9))], now: time(6))
        }
        let created = try ledger([plan]).confirm(preview, choices: [plan.id: .asPlanned], now: time(6))
        #expect(created.first?.phase == .working(start: time(0), deadline: time(8)))
    }

    @Test func earlyFinishAndSkipPreventReopening() throws {
        let plans = try [row(0,8), row(1,9)]
        var shifts = try ledger(plans).changes(consent: consent(0), now: time(1))
        try #require(shifts.count == 2)
        try shifts[0].finish(at: time(2), revision: 1, now: time(2))
        try shifts[1].skip(revision: 1, now: time(2))
        let change = try ledger(plans, shifts).changes(consent: consent(0), now: time(3))
        #expect(change.isEmpty)
        let invalid = shifts[0]
        #expect(throws: TrackingError.stale) {
            try shifts[0].correct(to: span(0,3), revision: 1, now: time(4))
        }
        #expect(shifts[0] == invalid)
        try shifts[0].correct(to: span(0,3), revision: 2, now: time(4))
        #expect(shifts[0].source == .automatic && shifts[0].revision == 3)
        #expect(shifts[0].planned == plans[0])
        #expect(shifts[1].phase == .skipped)
        #expect(shifts[1].elapsed(at: time(5)) == nil)
    }

    @Test func extensionAndForgottenBreakSurviveRelaunch() throws {
        let plan = try row(0,8)
        let initial = try ledger([plan]).changes(consent: consent(0), now: time(1))
        var shift = try #require(initial.first)
        try shift.rescheduleEnd(time(10), revision: 1, now: time(4))
        try shift.editRest(revision: 2, now: time(7)) { rest, bounds in
            try rest.start(id: UUID(), kind: kind, in: bounds)
        }
        let book = ledger([plan],[shift])
        let during = try book.changes(consent: consent(0), now: time(9))
        #expect(during.isEmpty)
        let delta = try book.changes(consent: consent(0), now: time(50))
        var closed = try #require(delta.first)
        #expect(closed.elapsed(at: time(60))?.seconds == 36000)
        let summary = try closed.rest.summary(in: closed.bounds(at: time(60)))
        #expect(summary.needsCorrection != nil && summary.allSeconds == 0)
        let saved = closed
        #expect(throws: RestError.outsideShift) {
            try closed.correct(to: span(0,6), revision: 4, now: time(61))
        }
        #expect(closed == saved)
    }

    @Test func manualOvernightAndClockRollback() throws {
        var shift = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                                    phase: .working(start: time(20), deadline: nil), policy: policy, now: time(20))
        #expect(shift.elapsed(at: time(18)) == nil)
        try shift.correctStart(time(19), revision: 1, now: time(21))
        #expect(shift.elapsed(at: time(21))?.seconds == 7200)
        try shift.correctStart(time(20), revision: 2, now: time(22))
        #expect(shift.elapsed(at: time(50))?.seconds == 108000)
        try shift.finish(at: time(50), revision: 3, now: time(50))
        let changes = try ledger([], [shift]).changes(consent: nil, now: time(60))
        #expect(changes.isEmpty)
        #expect(throws: TrackingError.duplicate) {
            try ledger([], [shift, shift]).changes(consent: nil, now: time(60))
        }
    }

    @Test func consentCannotBackdateOrCrossProfiles() throws {
        let plan = try row(0,6)
        let earlier = TrackingConsent(profile: profile, decidedAt: time(10), firstStart: time(0))
        let wrong = TrackingConsent(profile: UUID(), decidedAt: time(0), firstStart: time(0))
        #expect(throws: TrackingError.invalidWindow) {
            try ledger([plan]).changes(consent: earlier, now: time(12))
        }
        #expect(throws: TrackingError.wrongProfile) {
            try ledger([plan]).changes(consent: wrong, now: time(12))
        }
        #expect(throws: TrackingError.duplicate) {
            try ledger([plan,plan]).changes(consent: consent(0), now: time(12))
        }
    }

    @Test func expiredShiftRequiresCorrectionEvenBeforeReplay() throws {
        let plan = try row(0,8)
        let first = try ledger([plan]).changes(consent: consent(0), now: time(1))
        var shift = try #require(first.first)
        for hour in [8.0,10.0] {
            #expect(throws: TrackingError.inactive) {
                try shift.finish(at: time(hour), revision: 1, now: time(hour))
            }
        }
        #expect(shift.elapsed(at: time(10)) == plan.span)
        try shift.reconcile(at: time(10))
        #expect(shift.phase == .finished(plan.span))
        #expect(throws: TrackingError.inactive) {
            try shift.finish(at: time(10), revision: 2, now: time(10))
        }
        try shift.correct(to: span(0,10), revision: 2, now: time(10))
        #expect(shift.elapsed(at: time(10))?.seconds == 36000)
        #expect(shift.change == .correction && shift.revision == 3)
    }

    @Test func skipRestoredShiftWithoutLosingBreaksOrReopening() throws {
        let plan = try row(0,8)
        let first = try ledger([plan]).changes(consent: consent(0), now: time(10))
        var shift = try #require(first.first)
        var withRest = shift
        try withRest.editRest(revision: 1, now: time(10)) { rest, bounds in
            try rest.add(id: UUID(), kind: kind, span: span(3,4), in: bounds)
        }
        #expect(throws: TrackingError.invalid) { try withRest.skip(revision: 2, now: time(10)) }
        #expect(withRest.rest.sessions.count == 1 && withRest.revision == 2)
        try shift.skip(revision: 1, now: time(10))
        #expect(shift.phase == .skipped && shift.source == .automatic)
        #expect(shift.planned == plan && shift.revision == 2)
        let replay = try ledger([plan], [shift]).changes(consent: consent(0), now: time(30))
        #expect(replay.isEmpty)
    }

    @Test func separatingRestSessionsRoundTripsAndRejectsForeignBounds() throws {
        let plan = try row(0,8)
        let initial = try ledger([plan]).changes(consent: consent(0), now: time(2))
        var shift = try #require(initial.first)
        try shift.editRest(revision: 1, now: time(5)) { rest, bounds in
            try rest.add(id: UUID(), kind: kind, span: span(1,2), in: bounds)
            try rest.start(id: UUID(), kind: kind, in: bounds)
        }
        try shift.reconcile(at: time(9))
        let header = try shift.header()
        #expect(header.rest.sessions.isEmpty)
        let bytes = try JSONEncoder().encode(header)
        let decoded = try JSONDecoder().decode(ActualShift.self, from: bytes)
        let restored = try decoded.attaching(shift.rest.sessions)
        #expect(restored == shift)
        let old = BreakSession(id: UUID(), kindID: kind, start: time(-1), end: time(0))
        #expect(throws: RestError.outsideShift) { try decoded.attaching([old]) }
        #expect(throws: TrackingError.duplicate) { try restored.attaching(shift.rest.sessions) }
    }
}
