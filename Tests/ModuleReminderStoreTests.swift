import Foundation
import Testing
@testable import Worktact

struct ModuleReminderStoreTests {
    private struct Fixed: WorkClock {
        let seconds: Double
        func now() -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    }

    @Test func publishingDuringRecoveryFinishesAllEarlierRunsWithTheirOriginalVersion() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: copy)
        }
        let store = LocalRepository(root: root, clock: Fixed(seconds: 0))
        let user = WorkProfile(name: "A", zone: "UTC")
        _ = try await store.open()
        let before = try await store.commit(.save(user), revision: 0)
        var settings = before.preferences
        settings.modules = [.workspace]
        let state = try await store.commit(.configure(settings), revision: before.revision)
        let daily = ChecklistSchedule(zone: "UTC", first: try #require(LocalDay(year: 2001, month: 1, day: 1)),
                                     rhythm: .every(days: 1),
                                     slots: [.init(id: UUID(), time: try #require(WallTime(hour: 1)))])
        var draft = ChecklistDraft(title: "First", items: [.init(id: UUID(), title: "Step", required: false)],
                                   schedule: daily)
        let original = try ChecklistTemplate(profile: user.id, schema: draft)
        _ = try await store.saveWorkspace(.checklist(previous: nil, value: original),
            owner: user.id, generation: state.revision, staged: [:])
        let later = LocalRepository(root: root, clock: Fixed(seconds: 25 * 86_400 + 3600))
        _ = try await later.open()
        let firstBatch = try await later.refreshTracking()
        let partial = try await later.workspace(user.id)
        #expect(partial.runs.count == 12)
        draft.title = "Second"
        var updated = original
        try updated.publish(draft, basedOn: original.current.id)
        let changed = try await later.saveWorkspace(.checklist(previous: original, value: updated),
            owner: user.id, generation: firstBatch.state.revision, staged: [:])
        #expect(changed.snapshot.runs.count == 26)
        #expect(changed.snapshot.runs.allSatisfy { $0.version.id == original.current.id })
        let data = try await later.export()
        let next = LocalRepository(root: copy, clock: Fixed(seconds: 26 * 86_400 + 3600))
        _ = try await next.open()
        _ = try await next.restore(data, revision: 0)
        _ = try await next.refreshTracking()
        let final = try await next.workspace(user.id)
        #expect(Set(final.runs.map(\.id)).count == 27)
        #expect(final.runs.filter { $0.version.id == updated.current.id }.count == 1)
    }

    @Test func movingAStartLaterDoesNotReactivateACompletedListOrItsTap() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root, clock: Fixed(seconds: 0))
        let user = WorkProfile(name: "A", zone: "UTC")
        _ = try await store.open()
        let initial = try await store.commit(.save(user), revision: 0)
        let enabled = try await store.commit(.configure(Preferences(modules: [.workspace])), revision: initial.revision)
        let list = try ChecklistTemplate(profile: user.id, schema: ChecklistDraft(
            title: "List", items: [.init(id: UUID(), title: "Step", required: false)], atShiftStart: true))
        let saved = try await store.saveWorkspace(.checklist(previous: nil, value: list),
            owner: user.id, generation: enabled.revision, staged: [:])
        let rule = WorkspaceReminder.Rule(id: UUID(), profile: user.id, enabled: true,
                                          destination: .checklist(list.id), timing: .beforeEnd(seconds: 0))
        _ = try await store.saveWorkspace(.reminder(previous: nil, value: rule),
            owner: user.id, generation: saved.state.revision, staged: [:])
        let ready = try await store.refreshTracking()
        let policy = try #require(ready.snapshot.policies[user.id])
        var settings = policy.reminders
        settings.modules = .init(checklists: true)
        let configured = try await store.perform(.init(policy: policy, operation: .settings(policy.breaks, settings)),
                                                 revision: ready.state.revision)
        let updated = try #require(configured.snapshot.policies[user.id])
        let start = TrackingOperation.start(plan: nil, at: nil, until: Fixed(seconds: 600).now())
        let live = try await store.perform(.init(policy: updated, operation: start), revision: configured.state.revision)
        let projected = try await store.reminderPlan(live, respondingTo: nil)
        let notice = try #require(projected.batch.requests.first { $0.kind == .checklist })
        let running = LocalRepository(root: root, clock: Fixed(seconds: 300))
        _ = try await running.open()
        let snapshot = try await running.workspace(user.id)
        let original = try #require(snapshot.runs.first)
        var completed = original
        try completed.apply(.complete, to: original.id, revision: 0, at: Fixed(seconds: 300).now())
        _ = try await running.saveWorkspace(.run(previous: original, value: completed),
            owner: user.id, generation: snapshot.generation, staged: [:])
        let before = try await running.refreshTracking()
        let prior = try await running.reminderPlan(before, respondingTo: nil)
        #expect(prior.batch.requests.isEmpty)
        let fact = try #require(before.snapshot.shifts.first)
        let edit = TrackingOperation.edit(ShiftTarget(fact), .startAt(Fixed(seconds: 100).now()))
        let corrected = try await running.perform(.init(policy: updated, operation: edit), revision: before.state.revision)
        let plan = try await running.reminderPlan(corrected, respondingTo: nil)
        #expect(plan.batch.requests.isEmpty)
        let savedRuns = try await running.workspace(user.id).runs
        #expect(savedRuns == [completed])
        let after = LocalRepository(root: root, clock: Fixed(seconds: 600))
        _ = try await after.open()
        let latest = try await after.refreshTracking()
        let routing = try await after.reminderPlan(latest, respondingTo: notice.tap)
        #expect(routing.route == nil)
    }

    @Test func bothSimultaneousShiftEndsCanReopenTheirFormsAndLists() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalRepository(root: root, clock: Fixed(seconds: 100))
        let user = WorkProfile(name: "A", zone: "UTC")
        _ = try await store.open()
        let before = try await store.commit(.save(user), revision: 0)
        var settings = before.preferences
        settings.modules = [.workspace]
        var current = try await store.commit(.configure(settings), revision: before.revision)
        let list = try ChecklistTemplate(profile: user.id, schema: ChecklistDraft(
            title: "List", items: [.init(id: UUID(), title: "Step", required: false)]))
        let form = try FormTemplate(profileID: user.id, schema: .init(title: "Form", fields: [.init(label: "A", kind: .line)]))
        func rule(_ target: WorkspaceReminder.Destination) -> WorkspaceChange {
            .reminder(previous: nil, value: .init(id: UUID(), profile: user.id, enabled: true,
                                                   destination: target, timing: .beforeEnd(seconds: 0)))
        }
        let changes: [WorkspaceChange] = [.checklist(previous: nil, value: list), .form(previous: nil, value: form),
                                          rule(.checklist(list.id)), rule(.form(form.id))]
        for change in changes {
            current = try await store.saveWorkspace(change, owner: user.id, generation: current.revision, staged: [:]).state
        }
        var tracked = try await store.refreshTracking()
        let initial = try #require(tracked.snapshot.policies[user.id])
        var choices = initial.reminders
        choices.modules = .init(tasks: true, checklists: true)
        tracked = try await store.perform(.init(policy: initial, operation: .settings(initial.breaks, choices)),
                                          revision: tracked.state.revision)
        for index in 10...11 {
            let policy = try #require(tracked.snapshot.policies[user.id])
            let start = TrackingOperation.start(plan: nil, at: Fixed(seconds: Double(index)).now(),
                                                until: Fixed(seconds: 600).now())
            tracked = try await store.perform(.init(policy: policy, operation: start, conflictsAccepted: true),
                                              revision: tracked.state.revision)
        }
        let scheduled = try await store.reminderPlan(tracked, respondingTo: nil).batch.requests
        #expect(scheduled.count == 4)
        let after = LocalRepository(root: root, clock: Fixed(seconds: 600))
        _ = try await after.open()
        let latest = try await after.refreshTracking()
        let shifts = Set(tracked.snapshot.shifts.map(\.id))
        var forms = Set<UUID>()
        var lists = Set<UUID>()
        for request in scheduled {
            switch try await after.reminderPlan(latest, respondingTo: request.tap).route {
            case .form(user.id, form.id, let id): forms.insert(id)
            case .checklist(let key) where key.profile == user.id && key.template == list.id:
                if case .prompted(let id) = key.source { lists.insert(id) }
            default: Issue.record("Lost reminder destination")
            }
        }
        #expect(forms == shifts && lists == shifts && forms.count == 2)
    }

    @Test func payAndListShareOneCommittedRevisionAndReplayOnlyWhileEnabled() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: copy)
        }
        let clock = Fixed(seconds: 0)
        let store = LocalRepository(root: root, clock: clock)
        let user = WorkProfile(name: "A", zone: "UTC")
        _ = try await store.open()
        let before = try await store.commit(.save(user), revision: 0)
        var settings = before.preferences
        settings.modules = [.workspace, .earnings]
        let state = try await store.commit(.configure(settings), revision: before.revision)
        let list = try ChecklistTemplate(profile: user.id, schema: ChecklistDraft(
            title: "List", items: [.init(id: UUID(), title: "Step", required: false)]))
        let saved = try await store.saveWorkspace(.checklist(previous: nil, value: list),
            owner: user.id, generation: state.revision, staged: [:])
        let rule = WorkspaceReminder.Rule(id: UUID(), profile: user.id, enabled: true,
                                          destination: .checklist(list.id), timing: .afterStart(seconds: 300))
        _ = try await store.saveWorkspace(.reminder(previous: nil, value: rule),
            owner: user.id, generation: saved.state.revision, staged: [:])
        let pay = try await store.payPage(user.id, request: .init())
        let dueTime = try #require(WallTime(hour: 1))
        let due = PayDueRule(id: UUID(), label: "Pay", date: .relative(to: .first, days: 0), reminder: dueTime)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: user.zone, scheme: .monthly(startDay: 1), payments: [due])
        let event = PayEvent(id: calendar.id, profile: user.id, recorded: clock.now(),
                             entry: .calendar(calendar, credit: .end))
        _ = try await store.savePay(event, expected: pay.revision)
        let ready = try await store.refreshTracking()
        let policy = try #require(ready.snapshot.policies[user.id])
        let start = TrackingCommand(policy: policy, operation: .start(plan: nil, at: nil, until: nil))
        let running = try await store.perform(start, revision: ready.state.revision)
        let disabled = try await store.reminderPlan(running, respondingTo: nil)
        #expect(disabled.batch.requests.isEmpty)
        var preferences = policy.reminders
        preferences.modules = ModuleReminderOptions(checklists: true, payments: true)
        let optIn = TrackingCommand(policy: policy, operation: .settings(policy.breaks, preferences))
        let updated = try await store.perform(optIn, revision: running.state.revision)
        await #expect(throws: StoreFailure.stale) { try await store.reminderPlan(running, respondingTo: nil) }
        let active = try await store.reminderPlan(updated, respondingTo: nil)
        let work = try #require(active.batch.requests.first { $0.kind == .checklist })
        let payment = try #require(active.batch.requests.first { $0.kind == .payment })
        #expect(work.fire == Fixed(seconds: 300).now())
        #expect(payment.fire == Fixed(seconds: 3600).now())
        let data = try await store.export()
        let target = LocalRepository(root: copy, clock: Fixed(seconds: 3700))
        _ = try await target.open()
        _ = try await target.restore(data, revision: 0)
        let fresh = try await target.refreshTracking()
        let shift = try #require(fresh.snapshot.shifts.first)
        let listTap = try await target.reminderPlan(fresh, respondingTo: work.tap)
        #expect(listTap.route == .checklist(.init(profile: user.id, template: list.id, source: .prompted(shift.id))))
        let payTap = try await target.reminderPlan(fresh, respondingTo: payment.tap)
        #expect(payTap.route == .payment(profile: user.id))
        settings.modules = []
        _ = try await target.commit(.configure(settings), revision: fresh.state.revision)
        let final = try await target.refreshTracking()
        let stale = try await target.reminderPlan(final, respondingTo: work.tap)
        #expect(stale.route == nil && stale.batch.requests.isEmpty)
    }
}
