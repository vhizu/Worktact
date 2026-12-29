import Foundation
import Testing
@testable import Worktact

struct ModuleReminderStoreTests {
    private struct Fixed: WorkClock {
        let seconds: Double
        func now() -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    }

    @Test func liveStartSchedulesOneImmediateTaskWithoutCatchUpAfterReplayOrRelaunch() async throws {
        for seconds in [0.0, 0.25] {
            let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = WorkProfile(name: "Example", zone: "UTC")
            let other = WorkProfile(name: "Example", zone: "UTC")
            let clock = Fixed(seconds: seconds)
            let source = LocalRepository(root: root, clock: clock)
            _ = try await source.open()
            var state = try await source.commit(.save(owner), revision: 0)
            state = try await source.commit(.save(other), revision: state.revision)
            state = try await source.commit(.configure(.init(modules: [.workspace])), revision: state.revision)
            let form = try FormTemplate(profileID: owner.id, schema: .init(
                title: "Task", fields: [.init(label: "Flag", kind: .flag)]))
            var snapshot = try await source.saveWorkspace(.form(previous: nil, value: form), owner: owner.id,
                                                           generation: state.revision, staged: [:]).snapshot
            for minutes in ["0", "1"] {
                var rule = WorkspaceReminderDraft(previous: nil, zone: .gmt, now: clock.now())
                rule.target = .form
                rule.form = form.id
                rule.duration = minutes
                let change = try rule.change(in: snapshot)
                snapshot = try await source.saveWorkspace(change, owner: owner.id,
                                                           generation: snapshot.generation, staged: [:]).snapshot
            }
            let original = try await source.refreshTracking()
            let policy = try #require(original.snapshot.policies[owner.id])
            var options = policy.reminders
            options.modules = .init(tasks: true)
            let ready = try await source.perform(.init(policy: policy, operation: .settings(policy.breaks, options)),
                                                  revision: original.state.revision)
            let next = try #require(ready.snapshot.policies[owner.id])
            let command = TrackingCommand(policy: next, operation: .start(plan: nil, at: nil, until: nil))
            let active = try await source.perform(command, revision: ready.state.revision)
            let shift = try #require(active.startedShift)
            let alerts = try await source.reminderPlan(active, respondingTo: nil).batch.requests
            let delta = try ModuleReminderDelta(tracking: [], modules: alerts, pending: [], allowed: true, now: clock.now())
            #expect(delta.replace.map(\.immediate) == [true, false])
            #expect(delta.replace.map { $0.fire.timeIntervalSinceReferenceDate } ==
                    [seconds.rounded(.up), (seconds + 60).rounded(.up)])
            let alert = try #require(alerts.first { $0.immediate })
            let destination = ModuleReminderRoute.form(profile: owner.id, template: form.id, shift: shift)
            let tap = try await source.reminderPlan(active, respondingTo: alert.tap)
            #expect(tap.route == destination && tap.batch.requests.allSatisfy { !$0.immediate })
            let repeated = try await source.perform(command, revision: ready.state.revision)
            #expect(repeated.startedShift == nil)
            let replay = try await source.reminderPlan(repeated, respondingTo: nil)
            #expect(replay.batch.requests.allSatisfy { !$0.immediate })
            let refreshed = try await source.refreshTracking()
            #expect(refreshed.startedShift == nil)
            let restarted = LocalRepository(root: root, clock: Fixed(seconds: 90))
            _ = try await restarted.open()
            let latest = try await restarted.refreshTracking()
            let delivered = ModuleReminderTap(id: alert.id, fire: Fixed(seconds: 2).now(), immediate: true)
            let response = try await restarted.reminderPlan(latest, respondingTo: delivered)
            #expect(response.route == destination && response.batch.requests.isEmpty)
            let current = try #require(latest.snapshot.policies[owner.id])
            let backdated = TrackingCommand(policy: current, operation: .start(plan: nil, at: clock.now(), until: nil),
                                            conflictsAccepted: true)
            let history = try await restarted.perform(backdated, revision: latest.state.revision)
            #expect(history.startedShift == nil)
            let after = try await restarted.reminderPlan(history, respondingTo: nil)
            #expect(after.batch.requests.isEmpty)
        }
    }

    @Test func matchingShiftEndsWithinOneSystemSecondKeepIndependentActions() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let owner = WorkProfile(name: "Example", zone: "UTC")
        let template = try FormTemplate(profileID: owner.id, schema: .init(
            title: "Example", fields: [.init(label: "Text", kind: .line)]))
        let rule = WorkspaceReminder.Rule(id: UUID(), profile: owner.id, enabled: true,
            destination: .form(template.id), timing: .beforeEnd(seconds: 0))
        let initial = LocalRepository(root: root, clock: Fixed(seconds: 0.25))
        _ = try await initial.open()
        var state = try await initial.commit(.save(owner), revision: 0)
        state = try await initial.commit(.configure(Preferences(modules: [.workspace])), revision: state.revision)
        for change in [WorkspaceChange.form(previous: nil, value: template), .reminder(previous: nil, value: rule)] {
            state = try await initial.saveWorkspace(change, owner: owner.id, generation: state.revision, staged: [:]).state
        }
        let ready = try await initial.refreshTracking()
        let policy = try #require(ready.snapshot.policies[owner.id])
        var reminders = policy.reminders
        reminders.modules = .init(tasks: true)
        _ = try await initial.perform(.init(policy: policy, operation: .settings(policy.breaks, reminders)),
                                      revision: ready.state.revision)
        var alerts = [ModuleReminderRequest]()
        for (start, end) in [(0.25, 60.25), (1.5, 60.5)] {
            let store = LocalRepository(root: root, clock: Fixed(seconds: start))
            _ = try await store.open()
            let current = try await store.refreshTracking()
            let config = try #require(current.snapshot.policies[owner.id])
            let operation = TrackingOperation.start(plan: nil, at: nil, until: Fixed(seconds: end).now())
            let active = try await store.perform(.init(policy: config, operation: operation, conflictsAccepted: true),
                                                 revision: current.state.revision)
            alerts = try await store.reminderPlan(active, respondingTo: nil).batch.requests
        }
        let queued = try ModuleReminderDelta(tracking: [], modules: alerts, pending: [], allowed: true,
                                             now: Fixed(seconds: 2).now())
        let pending = queued.replace.map(\.pending)
        #expect(pending.count == 2 && pending.allSatisfy { $0.fire == Fixed(seconds: 61).now() })
        let now = Fixed(seconds: 60.875)
        let store = LocalRepository(root: root, clock: now)
        _ = try await store.open()
        let current = try await store.refreshTracking()
        let plan = try await store.reminderPlan(current, respondingTo: nil)
        let delta = try ModuleReminderDelta(tracking: [], modules: plan.batch.requests, pending: pending,
                                            allowed: true, now: now.now())
        #expect(delta.remove.isEmpty && delta.replace.isEmpty)
    }

    @Test func refreshDuringTheLastFractionOfASecondKeepsOnlyTheOriginalSystemTrigger() async throws {
        for end in [true, false] {
            let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let owner = WorkProfile(name: "Example", zone: "UTC")
            let template = try FormTemplate(profileID: owner.id, schema: .init(
                title: "Example", fields: [.init(label: "Text", kind: .line)]))
            let rule = WorkspaceReminder.Rule(id: UUID(), profile: owner.id, enabled: true,
                destination: .form(template.id), timing: end ? .beforeEnd(seconds: 0) : .afterStart(seconds: 60))
            let early = Fixed(seconds: 0.25)
            let raw = Fixed(seconds: 60.25).now()
            let fire = Fixed(seconds: 61)
            let store = LocalRepository(root: root, clock: early)
            _ = try await store.open()
            var state = try await store.commit(.save(owner), revision: 0)
            state = try await store.commit(.configure(Preferences(modules: [.workspace])), revision: state.revision)
            for change in [WorkspaceChange.form(previous: nil, value: template), .reminder(previous: nil, value: rule)] {
                state = try await store.saveWorkspace(change, owner: owner.id, generation: state.revision, staged: [:]).state
            }
            let ready = try await store.refreshTracking()
            let policy = try #require(ready.snapshot.policies[owner.id])
            var reminders = policy.reminders
            reminders.modules = .init(tasks: true)
            let enabled = try await store.perform(.init(policy: policy, operation: .settings(policy.breaks, reminders)),
                                                  revision: ready.state.revision)
            let current = try #require(enabled.snapshot.policies[owner.id])
            let deadline = end ? raw : Fixed(seconds: 300).now()
            let operation = TrackingOperation.start(plan: nil, at: nil, until: deadline)
            let active = try await store.perform(.init(policy: current, operation: operation), revision: enabled.state.revision)
            let shift = try #require(active.snapshot.shifts.first)
            let original = try await store.reminderPlan(active, respondingTo: nil).batch.requests
            let request = try #require(original.first)
            #expect(original.count == 1 && request.fire == raw && request.tap.fire == fire.now())
            let queued = try ModuleReminderDelta(tracking: [], modules: original, pending: [], allowed: true, now: early.now())
            let pending = queued.replace.map(\.pending)
            #expect(pending.count == 1 && pending.first?.fire == fire.now())

            for seconds in [60.25, 60.50, 60.999] {
                let mid = Fixed(seconds: seconds)
                let again = LocalRepository(root: root, clock: mid)
                _ = try await again.open()
                let refreshed = try await again.refreshTracking()
                let desired = try await again.reminderPlan(refreshed, respondingTo: nil).batch.requests
                for rows in [original, desired] {
                    let delta = try ModuleReminderDelta(tracking: [], modules: rows, pending: pending, allowed: true, now: mid.now())
                    #expect(delta.remove.isEmpty && delta.replace.isEmpty)
                    let absent = try ModuleReminderDelta(tracking: [], modules: rows, pending: [], allowed: true, now: mid.now())
                    #expect(absent.replace.isEmpty)
                    let off = try ModuleReminderDelta(tracking: [], modules: rows, pending: pending, allowed: false, now: mid.now())
                    #expect(off.remove == [request.id] && off.replace.isEmpty)
                }
                let stale = try ModuleReminderDelta(tracking: [], modules: [], pending: pending, allowed: true, now: mid.now())
                #expect(stale.remove == [request.id] && stale.replace.isEmpty)
            }
            let later = LocalRepository(root: root, clock: fire)
            _ = try await later.open()
            let delivered = try await later.refreshTracking()
            let response = try await later.reminderPlan(delivered, respondingTo: request.tap)
            #expect(response.route == .form(profile: owner.id, template: template.id, shift: shift.id))
            #expect(response.batch.requests.isEmpty)
        }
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

    @Test func twoAlertsOpenIndependentScheduledRunsAndDelayedRecoveryDoesNotDuplicateThem() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: copy)
        }
        let store = LocalRepository(root: root, clock: Fixed(seconds: 0))
        let user = WorkProfile(name: "Schedule", zone: "UTC")
        _ = try await store.open()
        let initial = try await store.commit(.save(user), revision: 0)
        var state = try await store.commit(.configure(Preferences(modules: [.workspace])), revision: initial.revision)
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let slots = try (1...15).map { minute in
            ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 0, minute: minute)))
        }
        let plan = ChecklistSchedule(zone: "UTC", first: day, rhythm: .every(days: 1), slots: slots)
        let list = try ChecklistTemplate(profile: user.id, schema: ChecklistDraft(
            title: "Scheduled", items: [.init(id: UUID(), title: "Step", required: false)], schedule: plan))
        state = try await store.saveWorkspace(.checklist(previous: nil, value: list),
            owner: user.id, generation: state.revision, staged: [:]).state
        for index in [0, 1, 14] {
            let rule = WorkspaceReminder.Rule(id: UUID(), profile: user.id, enabled: true,
                                              destination: .checklist(list.id), timing: .daily(slots[index].time))
            state = try await store.saveWorkspace(.reminder(previous: nil, value: rule),
                owner: user.id, generation: state.revision, staged: [:]).state
        }
        let ready = try await store.refreshTracking()
        let policy = try #require(ready.snapshot.policies[user.id])
        var options = policy.reminders
        options.modules = .init(checklists: true)
        let configured = try await store.perform(.init(policy: policy, operation: .settings(policy.breaks, options)),
                                                 revision: ready.state.revision)
        let updated = try #require(configured.snapshot.policies[user.id])
        let start = TrackingOperation.start(plan: nil, at: nil, until: Fixed(seconds: 1020).now())
        let live = try await store.perform(.init(policy: updated, operation: start), revision: configured.state.revision)
        let alerts = try await store.reminderPlan(live, respondingTo: nil).batch.requests
        try #require(alerts.map(\.fire) == [60, 120, 900].map { Fixed(seconds: $0).now() })
        let keys = slots.map { ChecklistKey(profile: user.id, template: list.id, source: .scheduled(slot: $0.id, day: day)) }

        let first = LocalRepository(root: root, clock: Fixed(seconds: 60))
        _ = try await first.open()
        let tick = try await first.refreshTracking()
        let opened = try await first.reminderPlan(tick, respondingTo: alerts[0].tap)
        #expect(opened.route == .checklist(keys[0]))
        let page = try await first.workspace(user.id, launch: .run(keys[0]))
        let run = try #require(page.runs.first)
        #expect(run.id == keys[0] && page.runs.count == 1)
        var done = run
        try done.apply(.complete, to: run.id, revision: 0, at: alerts[0].fire)
        _ = try await first.saveWorkspace(.run(previous: run, value: done), owner: user.id,
                                          generation: page.generation, staged: [:])
        let after = try await first.refreshTracking()
        let prior = try await first.reminderPlan(after, respondingTo: alerts[0].tap)
        #expect(prior.route == nil && prior.batch.requests == Array(alerts.dropFirst()))

        let second = LocalRepository(root: root, clock: Fixed(seconds: 120))
        _ = try await second.open()
        let next = try await second.refreshTracking()
        let delivered = try await second.reminderPlan(next, respondingTo: alerts[1].tap)
        #expect(delivered.route == .checklist(keys[1]))
        let both = try await second.workspace(user.id)
        #expect(Set(both.runs.map(\.id)) == Set(keys.prefix(2)))
        #expect(both.runs.filter(\.completed) == [done])

        // Thirteen slots remain. The first recovery transaction may write
        // twelve runs. A tap while its run is missing must remain retryable.
        let late = LocalRepository(root: root, clock: Fixed(seconds: 900))
        _ = try await late.open()
        let partial = try await late.refreshTracking()
        await #expect(throws: ChecklistIssue.inactive) {
            try await late.reminderPlan(partial, respondingTo: alerts[2].tap)
        }
        let finished = try await late.refreshTracking()
        let last = try await late.reminderPlan(finished, respondingTo: alerts[2].tap)
        #expect(last.route == .checklist(keys[14]))
        let archive = try await late.export()
        let restored = LocalRepository(root: copy, clock: Fixed(seconds: 1100))
        _ = try await restored.open()
        _ = try await restored.restore(archive, revision: 0)
        let current = try await restored.refreshTracking()
        let delayed = try await restored.reminderPlan(current, respondingTo: alerts[1].tap)
        let closed = try await restored.reminderPlan(current, respondingTo: alerts[0].tap)
        #expect(delayed.route == .checklist(keys[1]) && closed.route == nil)
        let final = try await restored.workspace(user.id)
        #expect(final.runs.count == 15 && Set(final.runs.map(\.id)) == Set(keys))
        #expect(final.runs.filter(\.completed) == [done])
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
