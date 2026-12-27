import Foundation
import Testing
@testable import Worktact

private struct TestInstant: WorkClock {
    let seconds: Double
    func now() -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
}

struct TrackingStoreTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let profile = WorkProfile(name: "Sample", zone: "UTC")

    private func store(_ seconds: Double) async throws -> LocalRepository {
        let db = LocalRepository(root: root, clock: TestInstant(seconds: seconds))
        _ = try await db.open()
        return db
    }

    @Test func manualBreakRestartDuplicateArchiveAndRestore() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(1000)
        _ = try await db.commit(.save(profile), revision: 0)
        let idle = try await db.refreshTracking()
        let policy = try #require(idle.snapshot.policies[profile.id])
        let start = TrackingCommand(policy: policy, operation: .start(plan: nil, at: nil, until: nil))
        let active = try await db.perform(start, revision: 1)
        let retried = try await db.perform(start, revision: 1)
        #expect(active.state == retried.state)
        let open = try #require(active.snapshot.shifts.first)
        #expect(retried.snapshot.shifts == [open])
        let rest = try #require(open.rest.policy.defaultKind)
        await #expect(throws: TrackingIssue.activeShift) {
            try await db.commit(.archive(profile.id, true), revision: active.state.revision)
        }
        let later = try await store(1100)
        let pause = TrackingCommand(policy: policy, operation: .edit(ShiftTarget(open), .startBreak(rest)))
        let paused = try await later.perform(pause, revision: active.state.revision)
        let data = try await later.export()
        let stats = try await db.report(data)
        #expect(stats.tracking.breaks == 1 && stats.tracking.shifts == 1 && stats.tracking.events == 2)
        let relaunched = try await store(1400)
        let read = try await relaunched.refreshTracking()
        let resumed = try #require(read.snapshot.shifts.first)
        let timer = try ShiftMeter(resumed, now: read.snapshot.asOf)
        #expect(timer.primary == .resting(elapsed: 300, targetRemaining: nil))
        let session = try #require(timer.rest.active)
        let stop = TrackingCommand(policy: policy, operation: .edit(ShiftTarget(resumed), .finishBreak(session.id)))
        let ended = try await relaunched.perform(stop, revision: paused.state.revision)
        let shift = try #require(ended.snapshot.shifts.first)
        let finish = TrackingCommand(policy: policy, operation: .edit(ShiftTarget(shift), .finish))
        let closed = try await relaunched.perform(finish, revision: ended.state.revision)
        let last = try #require(closed.snapshot.shifts.first)
        let total = try ShiftMeter(last, now: closed.snapshot.asOf)
        #expect(total.workSeconds == 100 && total.elapsed == 400)
        await #expect(throws: StoreFailure.stale) {
            try await relaunched.restore(data, revision: paused.state.revision)
        }
        let back = try await relaunched.restore(data, revision: closed.state.revision)
        let unchanged = try await relaunched.restore(data, revision: back.revision)
        #expect(back == unchanged)
        let restored = try await relaunched.refreshTracking()
        #expect(restored.snapshot.shifts == [resumed])
        let copies = try await relaunched.snapshots()
        try #require(copies.count == 1)
        let safety = try await relaunched.data(for: copies[0])
        _ = try await relaunched.restore(safety, revision: back.revision)
        let final = try await relaunched.refreshTracking()
        #expect(final.snapshot.shifts == [last])
        _ = try await relaunched.commit(.archive(profile.id, true), revision: final.state.revision)
        let span = try #require(WorkInterval(start: open.created, end: closed.snapshot.asOf))
        let page = try await relaunched.page(for: [profile.id], range: span)
        #expect(page.shifts == [last])
    }

    @Test func missedStartsOverThreePagesRestoreAndDisableWithoutImplicitBackfill() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        let enabled = try await db.commit(.configure(prefs), revision: 1)
        let source = try await db.editor(for: profile.id)
        let a = try #require(WallTime(hour: 20))
        let b = try #require(WallTime(hour: 8))
        let wall = WallPeriod(id: UUID(), start: a, end: b, endDayOffset: 1)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "N", colorRGB: 0, periods: [wall])
        let slot = DaySlot(id: UUID(), type: type)
        let rule = PlanVersion(id: UUID(), effective: source.today, pattern: .cycle(anchor: source.today, days: [[slot],[]]))
        let edit = ScheduleEdit.insert(rule)
        let proposal = try await db.preview(edit, policy: source.policy)
        #expect(proposal.window.periods.count == 7)
        let schedule = TrackingCommand(policy: source.policy, operation: .schedule(edit, types: [type]))
        let saved = try await db.perform(schedule, revision: enabled.revision)
        #expect(saved.snapshot.shifts.isEmpty)
        let policy = try #require(saved.snapshot.policies[profile.id])
        let command = TrackingCommand(policy: policy, operation: .enable(firstStart: nil, history: nil))
        _ = try await db.perform(command, revision: saved.state.revision)
        let past = try await store(60 * 86400)
        let refreshed = try await past.refreshTracking()
        let again = try await past.refreshTracking()
        #expect(refreshed.state == again.state)
        let range = try #require(WorkInterval(start: Date(timeIntervalSinceReferenceDate: 0), end: refreshed.snapshot.asOf))
        let page = try await past.page(for: [profile.id], range: range)
        #expect(page.shifts.count == 30)
        #expect(page.shifts.allSatisfy { $0.source == .automatic })
        let report = try page.summary(profile: profile.id)
        let expectedSeconds: TimeInterval = 30 * 12 * 3600
        let actualSeconds = try #require(report.worked)
        #expect(actualSeconds == expectedSeconds)
        let backup = try await past.export()
        let preview = try await past.report(backup)
        #expect(preview.tracking.shifts == 30 && preview.tracking.rules == 1 && preview.tracking.types == 1)
        let reset = try await past.commit(.configure(Preferences()), revision: refreshed.state.revision)
        let later = try await store(70 * 86400)
        _ = try await later.commit(.configure(prefs), revision: reset.revision)
        let resumed = try await later.refreshTracking()
        let current = try #require(resumed.snapshot.policies[profile.id])
        #expect(current.consent == nil)
        let gap = try #require(WorkInterval(start: refreshed.snapshot.asOf, end: resumed.snapshot.asOf))
        let missing = try await later.history(for: profile.id, range: gap)
        try #require(missing.candidates.count == 5)
        var choices = HistorySelection(range: gap)
        choices.set(.asPlanned, for: missing.candidates[0], on: missing)
        let select = TrackingCommand(policy: current, operation: .enable(firstStart: nil, history: choices))
        _ = try await later.perform(select, revision: resumed.state.revision)
        let confirmed = try await later.page(for: [profile.id], range: gap)
        #expect(confirmed.shifts.count == 1)
        #expect(confirmed.shifts.first?.source == .confirmedHistory)
    }

    @Test func confirmedHistorySpansPagesAndRollsBackAsOneTransaction() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        _ = try await db.commit(.configure(prefs), revision: 1)
        var state = try await db.refreshTracking()
        let source = try await db.editor(for: profile.id)
        for n in [1, 49] {
            let day = try #require(source.today.adding(days: n))
            let span = try WorkCalendar(timeZone: .gmt).dayInterval(on: day)
            let change = PlanChange(id: OccurrenceKey(profile: profile.id, origin: .extra(UUID())),
                                    reason: "Sample", operation: .extra("A", 1, span))
            let policy = try #require(state.snapshot.policies[profile.id])
            state = try await db.perform(TrackingCommand(policy: policy, operation: .exception(change)),
                                         revision: state.state.revision)
        }
        let later = try await store(60 * 86400)
        let current = try await later.refreshTracking()
        let policy = try #require(current.snapshot.policies[profile.id])
        let gap = try #require(WorkInterval(start: state.snapshot.asOf, end: current.snapshot.asOf))
        await #expect(throws: TrackingError.invalidWindow) { try await later.history(for: profile.id, range: gap) }
        var selection = HistorySelection(range: gap)
        let first = try #require(selection.page(from: gap.start))
        let second = try #require(selection.page(from: first.end))
        let a = try await later.history(for: profile.id, range: first)
        let b = try await later.history(for: profile.id, range: second)
        let one = try #require(a.candidates.first)
        let two = try #require(b.candidates.first)
        selection.set(.asPlanned, for: one, on: a)
        selection.set(.adjusted(one.span), for: two, on: b)
        let conflict = TrackingCommand(policy: policy, operation: .enable(firstStart: nil, history: selection))
        await #expect(throws: TrackingIssue.conflict) { try await later.perform(conflict, revision: current.state.revision) }
        let rolledBack = try await later.page(for: [profile.id], range: gap)
        #expect(rolledBack.shifts.isEmpty)
        selection.set(.asPlanned, for: two, on: b)
        let approved = TrackingCommand(policy: policy, operation: .enable(firstStart: nil, history: selection))
        _ = try await later.perform(approved, revision: current.state.revision)
        _ = try await later.perform(approved, revision: current.state.revision)
        let stored = try await later.page(for: [profile.id], range: gap)
        #expect(stored.shifts.count == 2)
        #expect(stored.shifts.allSatisfy { $0.source == .confirmedHistory })
    }

    @Test func distantOtherProfileBlocksAnOverlappingRecurringRuleUntilConfirmed() async throws {
        try await verifyDistantConflict(stopAtMidnight: false)
    }

    @Test func outgoingNightRequiresConsentEvenAfterAnotherVersionStarts() async throws {
        try await verifyDistantConflict(stopAtMidnight: true)
    }

    private func verifyDistantConflict(stopAtMidnight: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        let peer = WorkProfile(name: "B", zone: "UTC")
        _ = try await db.commit(.save(profile), revision: 0)
        _ = try await db.commit(.save(peer), revision: 1)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        let state = try await db.commit(.configure(prefs), revision: 2)
        let other = try await db.editor(for: peer.id)
        let future = try #require(other.today.adding(days: 1500))
        let range = try WorkCalendar(timeZone: .gmt).dayInterval(on: future)
        let extra = PlanChange(id: OccurrenceKey(profile: peer.id, origin: .extra(UUID())),
                               reason: "A", operation: .extra("Sample", 2, range))
        var saved = try await db.perform(TrackingCommand(policy: other.policy, operation: .exception(extra)),
                                         revision: state.revision)
        if stopAtMidnight {
            let off = PlanVersion(id: UUID(), effective: future, pattern: .manual([:]))
            let plan = TrackingOperation.schedule(.insert(off), types: [])
            let command = try await TrackingCommand(policy: db.editor(for: profile.id).policy, operation: plan)
            saved = try await db.perform(command, revision: saved.state.revision)
        }
        let owner = try await db.editor(for: profile.id)
        let period = try WallPeriod(id: UUID(), start: #require(WallTime(hour: stopAtMidnight ? 20 : 7)),
                                    end: #require(WallTime(hour: 8)), endDayOffset: stopAtMidnight ? 1 : 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "X", colorRGB: 4, periods: [period])
        let slot = DaySlot(id: UUID(), type: type)
        let day = try #require(owner.today.adding(days: stopAtMidnight ? 1 : 0))
        let rule = PlanVersion(id: UUID(), effective: day, pattern: .cycle(anchor: owner.today, days: [[slot]]))
        let review = try await db.preview(.insert(rule), policy: owner.policy)
        #expect(review.conflicts.contains(extra.id))
        let operation = TrackingOperation.schedule(.insert(rule), types: [type])
        let first = TrackingCommand(policy: owner.policy, operation: operation)
        await #expect(throws: TrackingIssue.conflict) { try await db.perform(first, revision: saved.state.revision) }
        let accepted = TrackingCommand(policy: owner.policy, operation: operation, conflictsAccepted: true)
        let approved = try await db.perform(accepted, revision: saved.state.revision)
        #expect(approved.snapshot.conflicts.contains(extra.id))
        let page = try await db.page(for: [profile.id,peer.id], range: range)
        #expect(page.plan.periods.count == 2 && page.conflicts == review.conflicts)
    }

    @Test func distantConflictNoticesMatchCalendarAcrossProfiles() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        let peer = WorkProfile(name: "B", zone: "UTC")
        _ = try await db.commit(.save(profile), revision: 0)
        _ = try await db.commit(.save(peer), revision: 1)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        var state = try await db.commit(.configure(prefs), revision: 2)
        let midnight = Date(timeIntervalSinceReferenceDate: 35 * 86400)
        let range = try #require(WorkInterval(start: midnight.addingTimeInterval(1800),
                                               end: midnight.addingTimeInterval(30600)))
        var ids = Set<OccurrenceKey>()
        for id in [profile.id, peer.id] {
            let editor = try await db.editor(for: id)
            let key = OccurrenceKey(profile: id, origin: .extra(UUID()))
            ids.insert(key)
            let item = PlanChange(id: key, reason: "A", operation: .extra("A", 1, range))
            let command = TrackingCommand(policy: editor.policy, operation: .exception(item),
                                          conflictsAccepted: id == peer.id)
            let saved = try await db.perform(command, revision: state.revision)
            state = saved.state
            #expect(saved.snapshot.conflicts == (ids.count == 1 ? [] : ids))
        }
        let page = try await db.page(for: [profile.id, peer.id], range: range)
        let result = try await db.refreshTracking()
        #expect(result.snapshot.conflicts == page.conflicts && page.conflicts == ids)
    }

    @Test func startsBeyondDashboardStillNotifyWithinHorizonAndRespectSkips() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        _ = try await db.commit(.configure(prefs), revision: 1)
        let source = try await db.editor(for: profile.id)
        let wall = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 0, minute: 30)),
                                  end: #require(WallTime(hour: 2)), endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "S", colorRGB: 1, periods: [wall])
        let slot = DaySlot(id: UUID(), type: type)
        let dates = try [35, 55, 70, 350].map { try #require(source.today.adding(days: $0)) }
        let rule = PlanVersion(id: UUID(), effective: source.today,
                               pattern: .manual(Dictionary(uniqueKeysWithValues: dates.map { ($0, [slot]) })))
        var result = try await db.perform(TrackingCommand(policy: source.policy,
                            operation: .schedule(.insert(rule), types: [type])), revision: 2)
        let longLead = 35 * 86400
        for (lead, expected) in [(Int.max, [Int]()), (3600, [longLead - 1800]),
                                 (350 * 86400, [1800]), (longLead, [1800, 20 * 86400 + 1800])] {
            let policy = try #require(result.snapshot.policies[profile.id])
            let options = ReminderOptions(beforeStart: lead)
            let command = TrackingCommand(policy: policy, operation: .settings(policy.breaks, options))
            result = try await db.perform(command, revision: result.state.revision)
            #expect(result.snapshot.reminders.map(\.fire.timeIntervalSinceReferenceDate) == expected.map { Double($0) })
            #expect(result.snapshot.periods.count == 1)
        }
        let policy = try #require(result.snapshot.policies[profile.id])
        let plan = try #require(result.snapshot.periods.first)
        let skip = TrackingCommand(policy: policy, operation: .skip(plan))
        let skipped = try await db.perform(skip, revision: result.state.revision)
        #expect(skipped.snapshot.reminders == Array(result.snapshot.reminders.dropFirst()))
        let reopened = try await store(0)
        let refreshed = try await reopened.refreshTracking()
        #expect(refreshed.snapshot.reminders == skipped.snapshot.reminders)
        prefs.modules = []
        _ = try await reopened.commit(.configure(prefs), revision: refreshed.state.revision)
        let disabled = try await reopened.refreshTracking()
        #expect(disabled.snapshot.reminders.isEmpty)
    }

    @Test func distantNextDayIncludesBothPartsOfASplitShift() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(100)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        _ = try await db.commit(.configure(prefs), revision: 1)
        let source = try await db.editor(for: profile.id)
        let date = try #require(source.today.adding(days: 100))
        let morning = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 8)),
                                     end: #require(WallTime(hour: 12)), endDayOffset: 0)
        let evening = try WallPeriod(id: UUID(), start: #require(WallTime(hour: 16)),
                                     end: #require(WallTime(hour: 20)), endDayOffset: 0)
        let type = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "AB",
                                     colorRGB: 10, periods: [morning,evening])
        let slot = DaySlot(id: UUID(), type: type)
        let version = PlanVersion(id: UUID(), effective: source.today, pattern: .manual([date:[slot]]))
        let command = TrackingCommand(policy: source.policy, operation: .schedule(.insert(version), types: [type]))
        let result = try await db.perform(command, revision: 2)
        #expect(result.snapshot.periods.count == 2)
        #expect(result.snapshot.periods.map(\.span.seconds) == [14400,14400])
    }

    @Test func oversizedExceptionRollsBackBeforeLosingExportOrSafetyCopies() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        let original = try await db.commit(.configure(prefs), revision: 1)
        let editor = try await db.editor(for: profile.id)
        let range = try WorkCalendar(timeZone: .gmt).dayInterval(on: editor.today)
        let change = PlanChange(id: OccurrenceKey(profile: profile.id, origin: .extra(UUID())),
                                reason: String(repeating: "x", count: ArchiveFrames.frameLimit),
                                operation: .extra("Sample", 2, range))
        let command = TrackingCommand(policy: editor.policy, operation: .exception(change))
        await #expect(throws: StoreFailure.tooLarge) { try await db.perform(command, revision: original.revision) }
        let bytes = try await db.export()
        let report = try await db.report(bytes)
        #expect(report.state == original && report.tracking == TrackingCounts())
        let copy = try await db.restore(bytes, revision: original.revision)
        #expect(copy == original)
    }

    @Test func longSparsePreviewFindsAnInteriorConflictBeyondItsFirstPage() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        var state = try await db.commit(.configure(prefs), revision: 1)
        let origin = Date(timeIntervalSinceReferenceDate: 0)
        let first = OccurrenceKey(profile: profile.id, origin: .extra(UUID()))
        for (start, end) in [(50,500), (500,510), (480,490)] {
            let editor = try await db.editor(for: profile.id)
            let span = try #require(WorkInterval(start: origin.addingTimeInterval(Double(start * 86400)),
                                                end: origin.addingTimeInterval(Double(end * 86400))))
            let key = start == 50 ? first : OccurrenceKey(profile: profile.id, origin: .extra(UUID()))
            let item = PlanChange(id: key, reason: "A", operation: .extra("X", 1, span))
            let command = TrackingCommand(policy: editor.policy, operation: .exception(item),
                                          conflictsAccepted: start == 480)
            let saved = try await db.perform(command, revision: state.revision)
            state = saved.state
            #expect(saved.snapshot.periods.map(\.id) == [first])
            #expect(saved.snapshot.conflicts.contains(first) == (start == 480))
        }
    }

    @Test func replacementChecksExceptionalDatesInTheOwnersZoneWithScheduleOff() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        let remote = WorkProfile(name: "B", zone: "Pacific/Kiritimati")
        let active = try await db.commit(.save(remote), revision: 0)
        let initial = try await db.commit(.archive(remote.id, true), revision: active.revision)
        let last = try #require(LocalDay(year: 9999, month: 12, day: 31))
        let end = try WorkCalendar(timeZone: .gmt).dayInterval(on: last).end
        let span = try #require(WorkInterval(start: end.addingTimeInterval(-3600), end: end))
        let key = OccurrenceKey(profile: remote.id, origin: .extra(UUID()))
        let item = PlanChange(id: key, reason: "N", operation: .extra("A", 0, span))
        let record = ExceptionRecord(change: item, modified: Date(timeIntervalSinceReferenceDate: 0),
                                     revision: 1, retired: false)
        try record.validate()
        let bytes = try WorkArchive.encode(initial) { try $0(.exception(record)) }
        await #expect(throws: PlanError.invalidChange) { try await db.report(bytes) }
        await #expect(throws: PlanError.invalidChange) { try await db.restore(bytes, revision: initial.revision) }
        let reopened = try await store(0)
        let read = try await reopened.refreshTracking()
        #expect(read.state == initial && read.snapshot.periods.isEmpty)
    }

    @Test func invalidExceptionCannotEnterPreviewOrReplaceTheDatabase() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        let initial = try await db.commit(.save(profile), revision: 0)
        let now = Date(timeIntervalSinceReferenceDate: 0)
        let span = try #require(WorkInterval(start: now, end: now.addingTimeInterval(253_000_000_000)))
        let key = OccurrenceKey(profile: profile.id, origin: .extra(UUID()))
        let item = PlanChange(id: key, reason: "A", operation: .extra("N", 1, span))
        let bytes = try WorkArchive.encode(initial) { emit in
            try emit(.exception(ExceptionRecord(change: item, modified: now, revision: 1, retired: false)))
        }
        await #expect(throws: PlanError.invalidChange) { try await db.report(bytes) }
        await #expect(throws: PlanError.invalidChange) { try await db.restore(bytes, revision: initial.revision) }
        let reopened = try await store(0)
        let read = try await reopened.refreshTracking()
        #expect(read.state == initial && read.snapshot.periods.isEmpty)
    }

    @Test func unreachableDateBeyondSnapshotFailsBothSaveAndRestore() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(0)
        _ = try await db.commit(.save(profile), revision: 0)
        var prefs = Preferences()
        prefs.modules = [.schedule]
        let original = try await db.commit(.configure(prefs), revision: 1)
        let source = try await db.editor(for: profile.id)
        let start = try #require(WallTime(hour: 7))
        let end = try #require(WallTime(hour: 8))
        func slot(_ offset: Int) -> DaySlot {
            let period = WallPeriod(id: UUID(), start: start, end: end, endDayOffset: offset)
            return DaySlot(id: UUID(), type: ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(),
                                                                name: "A", colorRGB: 1, periods: [period]))
        }
        let days = [[slot(0)]] + Array(repeating: [DaySlot](), count: 35) + [[slot(3_660_000)]]
        let version = PlanVersion(id: UUID(), effective: source.today, pattern: .cycle(anchor: source.today, days: days))
        let command = TrackingCommand(policy: source.policy, operation: .schedule(.insert(version), types: []))
        await #expect(throws: PlanError.invalidRange) { try await db.perform(command, revision: original.revision) }
        let stamp = Date(timeIntervalSinceReferenceDate: 0)
        var policy = source.policy
        policy.revision = 1
        let input = try WorkArchive.encode(original) { emit in
            try emit(.policy(policy))
            try emit(.rule(RuleRecord(profile: profile.id, version: version, created: stamp, cancelled: nil)))
            try emit(.event(TrackingEvent(id: UUID(), profile: profile.id, category: .rule,
                                          target: version.id.uuidString, reason: .insert, changed: stamp, revision: 1)))
        }
        await #expect(throws: PlanError.invalidRange) { try await db.report(input) }
        await #expect(throws: PlanError.invalidRange) { try await db.restore(input, revision: original.revision) }
        let reopened = try await store(2 * 86400)
        let read = try await reopened.refreshTracking()
        #expect(read.state == original && read.snapshot.periods.isEmpty)
    }

    @Test func fabricatedEventOwnerTargetReasonAndRevisionCannotPassPreview() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(500)
        let original = try await db.commit(.save(profile), revision: 0)
        for (target,reason,revision) in [("BAD",TrackingEvent.Reason.disable,42),
                                         (UUID().uuidString,.manual,1), (profile.id.uuidString,.enable,2)] {
            let bad = TrackingEvent(id: UUID(), profile: profile.id, category: .actual, target: target, reason: reason,
                                    changed: Date(timeIntervalSinceReferenceDate: 400), revision: revision)
            let input = try WorkArchive.encode(original) { try $0(.event(bad)) }
            await #expect(throws: (any Error).self) { try await db.report(input) }
        }
        let state = try await db.open()
        #expect(state == original)
    }

    @Test func middleAuditEventsMustRespectChronologyAndTerminalStates() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(500)
        let original = try await db.commit(.save(profile), revision: 0)
        func time(_ n: Double) -> Date { Date(timeIntervalSinceReferenceDate: n) }
        var item = try ActualShift(id: UUID(), profile: profile.id, zone: "UTC", planned: nil, source: .manual,
                                   phase: .working(start: time(0), deadline: nil),
                                   policy: BreakPolicy(kinds: []), now: time(0))
        try item.rescheduleEnd(time(100), revision: 1, now: time(10))
        try item.rescheduleEnd(time(200), revision: 2, now: time(20))
        try item.finish(at: time(30), revision: 3, now: time(30))
        func archive(_ reason: TrackingEvent.Reason, _ at: Double) throws -> Data {
            try WorkArchive.encode(original) { emit in
                try emit(.shift(item))
                let events: [(TrackingEvent.Reason,Double)] = [(.manual,0), (reason,at), (.adjustedEnd,20), (.manualEnd,30)]
                for (i, pair) in events.enumerated() {
                    try emit(.event(TrackingEvent(id: UUID(), profile: profile.id, category: .actual,
                                                 target: item.id.uuidString, reason: pair.0, changed: time(pair.1), revision: i+1)))
                }
            }
        }
        let valid = try await db.report(archive(.adjustedEnd,10))
        #expect(valid.tracking.events == 4)
        for (reason, stamp) in [(TrackingEvent.Reason.skipped,10.0), (.adjustedEnd,25), (.manualEnd,10), (.correction,10)] {
            let input = try archive(reason,stamp)
            await #expect(throws: (any Error).self) { try await db.report(input) }
            await #expect(throws: (any Error).self) { try await db.restore(input, revision: original.revision) }
        }
        let unchanged = try await db.open()
        #expect(unchanged == original)
    }

    @Test func previewAndInterruptedImportCannotReplaceValidRows() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try await store(20)
        let saved = try await db.commit(.save(profile), revision: 0)
        let invalid = TrackingPolicy(profile: UUID(), zone: "UTC", revision: 1)
        let bad = try WorkArchive.encode(saved) { try $0(.policy(invalid)) }
        await #expect(throws: (any Error).self) { try await db.report(bad) }
        await #expect(throws: (any Error).self) { try await db.restore(bad, revision: saved.revision) }
        let state = try await db.open()
        let copies = try await db.snapshots()
        #expect(state == saved && copies.isEmpty)
    }
}
