import Foundation
import Testing
@testable import Worktact

struct TrackingReminderTests {
    private let profile = UUID()
    private func at(_ t: Double) -> Date { Date(timeIntervalSinceReferenceDate: t) }
    private func span(_ start: Double, _ end: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: at(start), end: at(end)))
    }
    private func planner(archived: Bool = false, enabled: Bool = true) -> TrackingReminders {
        TrackingReminders(profile: profile, options: ReminderOptions(beforeStart: 10, beforeEnd: 5,
                            breakTargets: true, restLimit: true), archived: archived, scheduleEnabled: enabled)
    }

    @Test func budgetAuthorizationAndModuleDisableAffectOnlyOwnedItems() throws {
        let planned = try PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())),
                                        title: "Sample", colorRGB: 0, span: span(100,200), zone: "UTC",
                                        typeVersion: nil, source: .extra, repeatedStart: nil, repeatedEnd: nil)
        let range = try span(20,250)
        let rows = try planner().desired(in: range, plan: [planned,planned], shifts: [])
        #expect(rows.map(\.fire) == [at(90),at(195)])
        let scoped = try planner().desired(in: span(90,195), plan: [planned], shifts: [])
        #expect(scoped.isEmpty)
        let off = try planner(enabled: false).desired(in: range, plan: [planned], shifts: [])
        let archived = try planner(archived: true).desired(in: range, plan: [planned], shifts: [])
        #expect(off.isEmpty && archived.isEmpty)
        let other = TrackingReminder(id: "sample.other", kind: .end, fire: at(50), sound: false)
        let first = try ReminderDelta(desired: rows.reversed(), pending: [other], capacity: 1, allowed: true)
        #expect(first.remove.isEmpty && first.replace == Array(rows.prefix(1)))
        let retry = try ReminderDelta(desired: rows, pending: rows + [other], capacity: 2, allowed: true)
        #expect(retry.replace.isEmpty && retry.remove.isEmpty)
        let denied = try ReminderDelta(desired: rows, pending: rows + [other], capacity: 2, allowed: false)
        #expect(denied.replace.isEmpty)
        #expect(denied.remove == Set(rows.map(\.id)))
    }

    @Test func extensionReplacesSameEndThenManualClosureCancelsPlan() throws {
        let planned = try PlannedPeriod(id: OccurrenceKey(profile: profile, origin: .extra(UUID())),
                                        title: "Sample", colorRGB: 0, span: span(0,100), zone: "UTC",
                                        typeVersion: nil, source: .extra, repeatedStart: nil, repeatedEnd: nil)
        let range = try span(30,200)
        let initial = try planner().desired(in: range, plan: [planned], shifts: [])
        var shift = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: planned,
                                    source: .automatic, phase: .working(start: at(0), deadline: at(100)),
                                    policy: BreakPolicy(kinds: []), now: at(0))
        try shift.rescheduleEnd(at(150), revision: 1, now: at(20))
        let later = try planner().desired(in: range, plan: [planned], shifts: [shift])
        let delta = try ReminderDelta(desired: later, pending: initial, capacity: 5, allowed: true)
        #expect(delta.remove.isEmpty && delta.replace == later)
        #expect(initial.first?.id == later.first?.id && later.first?.fire == at(145))
        try shift.finish(at: at(29), revision: 2, now: at(30))
        let closed = try planner().desired(in: range, plan: [planned], shifts: [shift])
        #expect(closed.isEmpty)
    }

    @Test func oneRestLimitAcrossSessionsAndNoDoubleAlertAtTarget() throws {
        let kind = BreakKind(id: UUID(), name: "Sample", paid: false, countsTowardLimit: true, targetSeconds: 40)
        let policy = BreakPolicy(kinds: [kind], limitSeconds: 60, warningBeforeLimit: 10)
        var shift = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                                    phase: .working(start: at(0), deadline: nil), policy: policy, now: at(0))
        let active = UUID()
        try shift.editRest(revision: 1, now: at(50)) { ledger, bounds in
            try ledger.add(id: UUID(), kind: kind.id, span: span(10,30), in: bounds)
            try ledger.start(id: active, kind: kind.id, in: bounds)
        }
        let planned = try planner(enabled: false).desired(in: span(60,120), plan: [], shifts: [shift])
        #expect(planned.map(\.fire) == [at(80),at(90)])
        #expect(planned.map(\.kind) == [.approachLimit,.limit])
        let again = try planner().desired(in: span(70,120), plan: [], shifts: [shift])
        #expect(planned == again)
        try shift.editRest(revision: 2, now: at(71)) { ledger, bounds in
            try ledger.finish(active, in: bounds)
        }
        let finished = try planner().desired(in: span(71,120), plan: [], shifts: [shift])
        #expect(finished.isEmpty)
    }

    @Test func fractionalRestDeadlineIsStableAfterManualCorrection() throws {
        let kind = BreakKind(id: UUID(), name: "Sample", paid: false, countsTowardLimit: true, targetSeconds: 10)
        let policy = BreakPolicy(kinds: [kind], limitSeconds: 11)
        var shift = try ActualShift(id: UUID(), profile: profile, zone: "UTC", planned: nil, source: .manual,
                                    phase: .working(start: at(0), deadline: nil), policy: policy, now: at(0))
        let prior = UUID()
        try shift.editRest(revision: 1, now: at(5.1)) { ledger, bounds in
            try ledger.add(id: prior, kind: kind.id, span: span(1,3), in: bounds)
            try ledger.start(id: UUID(), kind: kind.id, in: bounds)
        }
        try shift.editRest(revision: 2, now: at(5.15)) { ledger, bounds in
            try ledger.correct(prior, kind: kind.id, span: span(1,2), in: bounds)
        }
        for t in [5.2,5.3,5.4] {
            let desired = try planner().desired(in: span(t,21), plan: [], shifts: [shift])
            #expect(desired.map(\.kind) == [.limit])
            #expect(desired.map(\.fire) == [at(15.1)])
        }
    }
}
