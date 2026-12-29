import Foundation
import Testing
@testable import Worktact

struct ModuleReminderTests {
    private let owner = UUID()
    private let epoch = Date(timeIntervalSinceReferenceDate: 0)
    private let all = ModuleReminderOptions(tasks: true, checklists: true, payments: true, sound: true)

    private func clock(_ seconds: Double) -> Date { epoch.addingTimeInterval(seconds) }

    @Test func failedReadCanRevokeOnlyDefinitivelyInactiveModuleAlerts() throws {
        let other = UUID()
        func pending(_ prefix: String, _ profile: UUID) -> ModuleReminderDelta.Pending {
            .init(id: prefix + profile.uuidString + ".sample", fire: clock(60), sound: true)
        }
        let a = pending(ModuleReminderRequest.workPrefix, owner)
        let b = pending(ModuleReminderRequest.payPrefix, owner)
        let c = pending(ModuleReminderRequest.workPrefix, other)
        let d = pending(ModuleReminderRequest.payPrefix, other)
        let rows = [a, b, c, d, pending(TrackingReminder.prefix, owner),
                    pending("foreign.worktact.workspace.", other)]
        func cancelled(_ modules: Set<Module>, archived: Bool = false) throws -> Set<String> {
            var value = try state(modules)
            try value.apply(.save(WorkProfile(id: other, name: "Beta", zone: "UTC")))
            if archived { try value.apply(.archive(other, true), at: epoch) }
            return try ModuleReminderDelta.disabled(in: value, pending: rows)
        }
        #expect(try cancelled([.workspace, .earnings]).isEmpty)
        #expect(try cancelled([.workspace, .earnings], archived: true) == [c.id, d.id])
        #expect(try cancelled([.earnings]) == [a.id, c.id])
        #expect(try cancelled([.workspace]) == [b.id, d.id])
        #expect(try cancelled([]) == [a.id, b.id, c.id, d.id])
        var malformed = try state()
        malformed.selected = UUID()
        #expect(throws: StoreFailure.invalid) { try ModuleReminderDelta.disabled(in: malformed, pending: rows) }
    }

    private func state(_ modules: Set<Module> = [.workspace, .earnings, .schedule]) throws -> FoundationState {
        var state = FoundationState()
        try state.apply(.save(WorkProfile(id: owner, name: "SyntheticOwner", zone: "UTC")))
        var settings = state.preferences
        settings.modules = modules
        for i in settings.cards.indices { settings.cards[i].visible = false }
        try state.apply(.configure(settings), at: epoch)
        return state
    }

    private func shift(
        profile: UUID? = nil, at start: Date? = nil, end: Date? = nil, zone: String = "UTC"
    ) throws -> ActualShift {
        let from = start ?? epoch
        return try ActualShift(id: UUID(), profile: profile ?? owner, zone: zone, planned: nil,
                               source: .manual, phase: .working(start: from, deadline: end),
                               policy: BreakPolicy(kinds: []), now: from)
    }

    private func tracking(_ now: Date, _ shifts: [ActualShift], plan: [PlannedPeriod] = [],
                          firstStart: Date? = nil) throws -> TrackingSnapshot {
        var policy = TrackingPolicy(profile: owner, zone: "UTC")
        if let firstStart { try policy.setConsent(firstStart: firstStart, now: epoch) }
        return TrackingSnapshot(policies: [owner: policy], shifts: shifts, periods: plan, conflicts: [],
                                reminders: [], asOf: now, refreshAt: now.addingTimeInterval(120))
    }

    private func form(_ profile: UUID? = nil) throws -> FormTemplate {
        let field = FormField(label: "SyntheticField", kind: .line)
        return try FormTemplate(profileID: profile ?? owner, schema: FormDraft(title: "SyntheticForm", fields: [field]))
    }

    private func list(automatic: Bool) throws -> ChecklistTemplate {
        try ChecklistTemplate(profile: owner, schema: ChecklistDraft(
            title: "SyntheticList", items: [.init(id: UUID(), title: "SyntheticStep", required: false)],
            atShiftStart: automatic
        ))
    }

    private func rule(_ target: WorkspaceReminder.Destination, _ timing: WorkspaceReminder.Timing,
                      profile: UUID? = nil) -> WorkspaceReminder.Rule {
        .init(id: UUID(), profile: profile ?? owner, enabled: true, destination: target, timing: timing)
    }

    private func snapshot(
        forms: [FormTemplate] = [], lists: [ChecklistTemplate] = [], runs: [ChecklistRun] = [],
        rules: [WorkspaceReminder.Rule], profile: UUID? = nil
    ) throws -> WorkspaceSnapshot {
        try WorkspaceSnapshot(profile: profile ?? owner, profileName: "SyntheticOwner", zone: .gmt, generation: 1,
                              forms: forms, checklists: lists, runs: runs, reminders: rules)
    }

    private func project(
        _ workspace: WorkspaceSnapshot, _ shifts: [ActualShift], now: Date? = nil,
        until: Date? = nil, capacity: Int = 60
    ) throws -> ModuleReminders.Batch {
        try ModuleReminders.project(state: state(), tracking: tracking(now ?? epoch, shifts),
                                    workspaces: [owner: workspace], books: [:], options: [owner: all],
                                    until: until ?? clock(7200), capacity: capacity)
    }

    private func resolve(_ tap: ModuleReminderTap, _ snapshot: WorkspaceSnapshot, _ shift: ActualShift,
                         enabled: Bool = true) throws -> ModuleReminderRoute? {
        try ModuleReminders.resolve(tap, state: state(), tracking: tracking(tap.fire, [shift]),
                                    workspaces: [owner: snapshot], books: [:],
                                    options: enabled ? [owner: all] : [:])
    }

    @Test func onlyLiveStartsCanPresentZeroOffsetRulesAndReopenTheirOriginalOwner() throws {
        let template = try form()
        let task = try list(automatic: true)
        let first = rule(.form(template.id), .afterStart(seconds: 0))
        let duplicate = rule(first.destination, first.timing)
        let later = rule(.form(template.id), .afterStart(seconds: 60))
        let checklist = rule(.checklist(task.id), first.timing)
        let source = try snapshot(forms: [template], lists: [task], rules: [first, duplicate, checklist, later])
        let began = clock(0.25)
        let running = try shift(at: began)
        let other = try shift(at: began)
        let initial = try tracking(began, [other, running])
        let live = try state()
        func requests(_ current: TrackingSnapshot, _ options: ModuleReminderOptions, _ value: FoundationState,
                      _ id: UUID?) throws -> [ModuleReminderRequest] {
            try ModuleReminders.project(state: value, tracking: current, workspaces: [owner: source], books: [:],
                                        options: [owner: options], until: clock(600), purpose: .scheduling,
                                        startedShift: id).requests
        }
        let started = try requests(initial, all, live, running.id)
        let alerts = started.filter(\.immediate)
        // The second shift contributes three elapsed candidates for
        // comparison with the system queue. None may create a new alert.
        let elapsed = started.filter { !$0.immediate && $0.fire <= began }
        #expect(alerts.count == 2 && elapsed.count == 3 && started.count == 7)
        func identifier(_ shift: ActualShift, _ rule: WorkspaceReminder.Rule) -> String {
            let target = rule.destination == first.destination ? "form." + template.id.uuidString : "list." + task.id.uuidString
            let prefix = ModuleReminderRequest.workPrefix + owner.uuidString + "." + shift.id.uuidString + "."
            return prefix + rule.id.uuidString + "." + target + ".start"
        }
        #expect(Set(elapsed.map(\.id)) == Set([first, duplicate, checklist].map { identifier(other, $0) }))
        let chosen = first.id.uuidString < duplicate.id.uuidString ? first : duplicate
        let expected = Set([identifier(running, chosen), identifier(running, checklist)])
        #expect(Set(alerts.map(\.id)) == expected)
        #expect(started.filter { $0.fire == clock(60.25) }.count == 2)
        #expect(alerts.allSatisfy { $0.fire == began && $0.sound && !$0.id.contains(template.current.schema.title) })
        #expect(try requests(initial, all, live, nil).allSatisfy { !$0.immediate })
        #expect(try requests(tracking(clock(60), [running]), all, live, running.id).allSatisfy { !$0.immediate })
        #expect(try requests(initial, .init(), live, running.id).isEmpty)
        #expect(try requests(initial, all, state([]), running.id).isEmpty)
        #expect(try requests(initial, .init(tasks: true), live, running.id).filter(\.immediate).count == 1)
        let delta = try ModuleReminderDelta(tracking: [], modules: started, pending: [], allowed: true, now: clock(2))
        #expect(delta.replace.filter(\.immediate).count == 2 && delta.replace.count == 4)
        #expect(Set(delta.replace.filter(\.immediate).map(\.id)) == expected)
        let future = delta.replace.filter { !$0.immediate }
        #expect(future.count == 2 && future.allSatisfy { $0.fire == clock(61) })
        #expect(Set(future.map(\.id)) == Set([running, other].map { identifier($0, later) }))
        #expect(Set(delta.replace.map(\.id)).isDisjoint(with: elapsed.map(\.id)))
        let sameSecond = try ModuleReminderDelta(tracking: [], modules: started, pending: [], allowed: true, now: began)
        #expect(sameSecond == delta)
        let denied = try ModuleReminderDelta(tracking: [], modules: started, pending: [], allowed: false, now: clock(2))
        #expect(denied.blocked && denied.replace.isEmpty)
        let alreadyQueued = delta.replace.map(\.pending)
        let held = try ModuleReminderDelta(tracking: [], modules: started, pending: alreadyQueued,
                                           allowed: true, now: clock(2))
        #expect(held.replace.isEmpty && held.remove.isEmpty)
        let full = try ModuleReminderDelta(tracking: [], modules: started, pending: [], allowed: true,
                                           now: clock(2), capacity: 1)
        #expect(full.blocked && full.replace.count == 1 && full.replace.first?.immediate == true)
        #expect(full.delivery.missedStart && !full.delivery.retry)
        #expect(denied.delivery.missedStart && denied.delivery.retry)
        #expect(!delta.delivery.missedStart && !delta.delivery.retry)
        let foreign = (0..<59).map { ModuleReminderDelta.Pending(id: "foreign-\($0)", fire: clock(10), sound: false) }
        let busy = try ModuleReminderDelta(tracking: [], modules: started, pending: foreign, allowed: true, now: clock(2))
        #expect(busy.delivery == full.delivery && busy.remove.isEmpty)
        var report = delta.delivery
        report.failed(try #require(delta.replace.first { $0.immediate }))
        #expect(report.missedStart && !report.retry)
        report.failed(try #require(future.first))
        #expect(report.missedStart && report.retry)
        for alert in alerts {
            let tap = ModuleReminderTap(id: alert.id, fire: clock(1.25), immediate: true)
            let route = try resolve(tap, source, running)
            if alert.kind == .task {
                #expect(route == .form(profile: owner, template: template.id, shift: running.id))
            } else {
                #expect(route == .checklist(.init(profile: owner, template: task.id, source: .shift(running.id))))
            }
            #expect(try resolve(tap, source, other) == nil)
            #expect(try resolve(tap, source, running, enabled: false) == nil)
            #expect(try resolve(tap, snapshot(forms: [template], lists: [task], rules: [later]), running) == nil)
        }
        let ordinary = try #require(started.first { $0.id == identifier(running, later) })
        let invalid = ModuleReminderTap(id: ordinary.id, fire: ordinary.tap.fire, immediate: true)
        #expect(try resolve(invalid, source, running) == nil)
    }

    @Test func latePermissionRetainsTheExactQueuedRuleEvenWhenEarlierRulesHaveElapsed() throws {
        let form = try form()
        let active = try shift(at: clock(0.25), end: clock(180.75))
        let target = WorkspaceReminder.Destination.form(form.id)
        let earlier = (0..<65).map { _ in rule(target, .afterStart(seconds: 60)) }
        let later = rule(target, .beforeEnd(seconds: 120))
        for rules in [earlier + [later], [later] + earlier] {
            let source = try snapshot(forms: [form], rules: rules)
            func requests(_ seconds: Double) throws -> [ModuleReminderRequest] {
                try ModuleReminders.project(state: state(), tracking: tracking(clock(seconds), [active]),
                    workspaces: [owner: source], books: [:], options: [owner: all], until: clock(500),
                    purpose: .scheduling).requests
            }
            let original = try requests(0.25)
            let first = try ModuleReminderDelta(tracking: [], modules: original, pending: [], allowed: true, now: clock(0.25))
            let early = try #require(first.replace.first?.pending)
            let allowed = try requests(60.5)
            let late = try ModuleReminderDelta(tracking: [], modules: allowed, pending: [], allowed: true, now: clock(60.5))
            let queued = try #require(late.replace.first?.pending)
            #expect(late.replace.count == 1 && early.id != queued.id)
            #expect(queued.id.contains(later.id.uuidString) && queued.fire == clock(61))
            for now in [60.75, 60.99] {
                let fresh = try requests(now)
                for plan in [allowed, fresh] {
                    let delta = try ModuleReminderDelta(tracking: [], modules: plan, pending: [queued],
                                                        allowed: true, now: clock(now))
                    #expect(delta.remove.isEmpty && delta.replace.isEmpty)
                    let both = try ModuleReminderDelta(tracking: [], modules: plan, pending: [queued, early],
                                                       allowed: true, now: clock(now))
                    #expect(both.remove == [queued.id] && both.replace.isEmpty)
                }
            }
        }
    }

    @Test func retainedRequestAndNewRuleForOneSecondShareOneDeliveryWithoutConsumingFutureSlots() throws {
        let template = try form()
        let target = WorkspaceReminder.Destination.form(template.id)
        let interval = rule(target, .every(seconds: 60))
        let fixed = try rule(target, .daily(#require(WallTime(hour: 0, minute: 2))))
        let start = clock(59.25)
        let now = clock(119.5)
        let active = try shift(at: start)
        for rules in [[interval, fixed], [fixed, interval]] {
            let source = try snapshot(forms: [template], rules: rules)
            let first = try project(source, [active], now: start, capacity: 1)
            let queued = try ModuleReminderDelta(tracking: [], modules: first.requests, pending: [],
                                                  allowed: true, now: start)
            let original = try #require(queued.replace.first?.pending)
            #expect(original.fire == clock(120))
            let batch = try ModuleReminders.project(state: state(), tracking: tracking(now, [active]),
                workspaces: [owner: source], books: [:], options: [owner: all],
                until: clock(500), capacity: 2, purpose: .scheduling)
            #expect(batch.requests.map(\.fire) == [119.25, 120, 179.25].map(clock))
            let daily = try #require(batch.requests.first { $0.fire == clock(120) })
            #expect(daily.id != original.id)
            func compare(_ old: [ModuleReminderDelta.Pending]) throws -> ModuleReminderDelta {
                try ModuleReminderDelta(tracking: [], modules: batch.requests, pending: old,
                                        allowed: true, now: now, capacity: 2)
            }
            let kept = try compare([original])
            #expect(kept.remove.isEmpty && kept.replace.map(\.fire) == [clock(180)])
            let empty = try compare([])
            #expect(empty.replace.map(\.fire) == [120, 180].map(clock))
            #expect(empty.replace.first?.id == daily.id)
            var stale = original
            stale.contentCurrent = false
            let changed = try compare([stale])
            #expect(changed.remove == [original.id] && changed.replace == empty.replace)
        }
    }

    @Test func manualStartRestoresFutureOffsetsFromTheOriginalAnchorWithoutCatchUpSpam() throws {
        let template = try form()
        let start = clock(0.25)
        let active = try shift(at: start)
        let rules = [rule(.form(template.id), .afterStart(seconds: 120)),
                     rule(.form(template.id), .every(seconds: 60))]
        let workspace = try snapshot(forms: [template], rules: rules)
        let initial = try project(workspace, [active], now: start, capacity: 4)
        #expect(initial.requests.map(\.fire) == [60.25, 120.25, 180.25, 240.25].map(clock))
        #expect(initial.requests.map(\.tap.fire) == [61, 121, 181, 241].map(clock))
        #expect(initial.requests.allSatisfy { !$0.id.contains("Synthetic") && $0.sound && $0.kind == .task })
        let restored = try project(workspace, [active], now: clock(120.5), capacity: 2)
        #expect(restored.requests == Array(initial.requests.suffix(2)))
        let tap = try #require(restored.requests.first?.tap)
        #expect(try resolve(tap, workspace, active) == .form(profile: owner, template: template.id, shift: active.id))
        #expect(try project(workspace, [active], now: start, until: clock(61)).requests.isEmpty)
    }

    @Test func taskNeedsExplicitConsentLiveProfileAndEnabledModuleEvenWithHiddenCards() throws {
        let template = try form()
        let active = try shift()
        let request = rule(.form(template.id), .afterStart(seconds: 60))
        let source = try snapshot(forms: [template], rules: [request])
        let timeline = try tracking(epoch, [active])
        func batch(_ state: FoundationState, _ choices: [UUID: ModuleReminderOptions]) throws -> ModuleReminders.Batch {
            try ModuleReminders.project(state: state, tracking: timeline, workspaces: [owner: source],
                                        books: [:], options: choices, until: clock(500))
        }
        #expect(try batch(state(), [:]).requests.isEmpty)
        #expect(try batch(state(), [owner: .init(checklists: true)]).requests.isEmpty)
        #expect(try batch(state([]), [owner: all]).requests.isEmpty)
        var saved = try state([.workspace])
        let chosen = try batch(saved, [owner: .init(tasks: true)])
        #expect(chosen.requests.count == 1)
        #expect(chosen.requests.first?.sound == false)
        try saved.apply(.archive(owner, true), at: epoch)
        #expect(try batch(saved, [owner: all]).requests.isEmpty)
    }

    @Test func delayedTapCannotBeRedirectedByEditingOrRemovingTheRule() throws {
        var first = try form()
        let other = try form()
        let active = try shift()
        var task = rule(.form(first.id), .afterStart(seconds: 600))
        func current() throws -> WorkspaceSnapshot { try snapshot(forms: [first, other], rules: [task]) }
        let tap = try #require(project(current(), [active]).requests.first?.tap)
        #expect(try resolve(tap, current(), active, enabled: false) == nil)
        let altered = ModuleReminderTap(id: tap.id, fire: tap.fire.addingTimeInterval(1))
        #expect(try resolve(altered, current(), active) == nil)
        task.destination = .form(other.id)
        #expect(try resolve(tap, current(), active) == nil)
        task.destination = .form(first.id)
        task.timing = .afterStart(seconds: 300)
        #expect(try resolve(tap, current(), active) == nil)
        task.timing = .afterStart(seconds: 600)
        task.enabled = false
        #expect(try resolve(tap, current(), active) == nil)
        task.enabled = true
        first.setArchived(true)
        #expect(try resolve(tap, current(), active) == nil)
        #expect(try project(current(), [active]).requests.isEmpty)
    }

    @Test func twoProfilesShareOneChronologicalBudgetAndRejectMismatchedSnapshots() throws {
        var saved = try state()
        let second = UUID()
        try saved.apply(.save(WorkProfile(id: second, name: "SyntheticSecond", zone: "UTC")))
        let a = try form()
        let b = try form(second)
        let first = try snapshot(forms: [a], rules: [rule(.form(a.id), .every(seconds: 40))])
        let other = try snapshot(forms: [b], rules: [
            rule(.form(b.id), .every(seconds: 30), profile: second)
        ], profile: second)
        let shifts = try [shift(profile: second), shift()]
        let source = try tracking(epoch, shifts)
        let choices = [owner: all, second: all]
        let batch = try ModuleReminders.project(state: saved, tracking: source, workspaces: [owner: first, second: other],
                                                books: [:], options: choices, until: clock(1000), capacity: 3)
        #expect(batch.requests.map(\.fire) == [30, 40, 60].map(clock))
        let tap = try #require(batch.requests.first?.tap)
        let target = try ModuleReminders.resolve(tap, state: saved, tracking: tracking(clock(40), shifts),
                                                 workspaces: [owner: first, second: other], books: [:], options: choices)
        #expect(target == .form(profile: second, template: b.id, shift: shifts[0].id))
        #expect(throws: TrackingError.wrongProfile) {
            _ = try ModuleReminders.project(state: saved, tracking: source, workspaces: [owner: other], books: [:],
                                            options: choices, until: clock(1000))
        }
    }

    @Test func aPlanRequiresAutoConsentAndKeepsItsIdentityAfterAttendanceCreatesTheFact() throws {
        let key = OccurrenceKey(profile: owner, origin: .extra(UUID()))
        let period = try #require(WorkInterval(start: clock(100), end: clock(400)))
        let plan = PlannedPeriod(id: key, title: "SyntheticShift", colorRGB: 0, span: period, zone: "UTC",
                                 typeVersion: nil, source: .extra, repeatedStart: nil, repeatedEnd: nil)
        let template = try form()
        let source = try snapshot(forms: [template], rules: [rule(.form(template.id), .afterStart(seconds: 60))])
        func batch(_ current: TrackingSnapshot, module: Bool = true) throws -> [ModuleReminderRequest] {
            try ModuleReminders.project(state: state(module ? [.workspace, .schedule] : [.workspace]),
                tracking: current, workspaces: [owner: source], books: [:], options: [owner: all], until: clock(500)).requests
        }
        #expect(try batch(tracking(epoch, [], plan: [plan])).isEmpty)
        #expect(try batch(tracking(epoch, [], plan: [plan], firstStart: clock(101))).isEmpty)
        let agreed = try tracking(epoch, [], plan: [plan], firstStart: epoch)
        #expect(try batch(agreed, module: false).isEmpty)
        let pending = try #require(batch(agreed).first)
        #expect(!pending.id.contains(plan.title))
        let actual = try ActualShift(id: UUID(), profile: owner, zone: plan.zone, planned: plan, source: .automatic,
                                     phase: .working(start: period.start, deadline: period.end),
                                     policy: BreakPolicy(kinds: []), now: clock(101))
        let live = try tracking(clock(101), [actual], plan: [plan], firstStart: epoch)
        #expect(try batch(live) == [pending])
        #expect(try batch(live, module: false) == [pending])
        #expect(try resolve(pending.tap, source, actual) == .form(profile: owner, template: template.id, shift: actual.id))
        let skipped = try ActualShift(id: UUID(), profile: owner, zone: plan.zone, planned: plan, source: .manual,
                                      phase: .skipped, policy: BreakPolicy(kinds: []), now: epoch)
        #expect(try batch(tracking(epoch, [skipped], plan: [plan], firstStart: epoch)).isEmpty)
    }

    @Test func beforeEndWarnsOnOpenShiftAndSurvivesARealAutomaticEnd() throws {
        let template = try form()
        let rule = rule(.form(template.id), .beforeEnd(seconds: 0))
        let workspace = try snapshot(forms: [template], rules: [rule])
        let open = try shift()
        let unknown = try project(workspace, [open])
        #expect(unknown.warnings == [.work(profile: owner, origin: .actual(open.id), rule: rule.id, .missingEnd)])
        var timed = try shift(end: clock(900))
        let tap = try #require(project(workspace, [timed]).requests.first?.tap)
        try timed.reconcile(at: tap.fire)
        #expect(try project(workspace, [timed], now: tap.fire).requests.isEmpty)
        #expect(try resolve(tap, workspace, timed) == .form(profile: owner, template: template.id, shift: timed.id))
    }

    @Test func shiftZoneSurvivesAProfileZoneChangeAndReportsTheClockGap() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let day = try #require(LocalDay(year: 2024, month: 3, day: 10))
        let window = try WorkCalendar(timeZone: zone).dayInterval(on: day)
        let active = try shift(at: window.start, end: window.end, zone: zone.identifier)
        let template = try form()
        let missing = try rule(.form(template.id), .daily(#require(WallTime(hour: 2, minute: 30))))
        let good = try rule(.form(template.id), .daily(#require(WallTime(hour: 3, minute: 30))))
        let workspace = try snapshot(forms: [template], rules: [missing, good])
        let output = try project(workspace, [active], now: window.start, until: window.end)
        #expect(output.requests.map(\.fire) == [window.start.addingTimeInterval(9000)])
        #expect(output.warnings == [.work(profile: owner, origin: .actual(active.id), rule: missing.id, .gap(day))])
    }

    @Test func atStartCapacityCountsDistinctActionsBeforeTruncation() throws {
        let forms = try (0...60).map { _ in try form() }
        let running = try shift()
        func batch(_ count: Int) throws -> ModuleReminders.Batch {
            let rules = forms.prefix(count).map { rule(.form($0.id), .afterStart(seconds: 0)) }
            let duplicate = rule(.form(forms[0].id), .afterStart(seconds: 0))
            let data = try snapshot(forms: forms, rules: rules + [duplicate])
            return try ModuleReminders.project(state: state(), tracking: tracking(epoch, [running]),
                workspaces: [owner: data], books: [:], options: [owner: all], until: clock(3600),
                purpose: .scheduling, startedShift: running.id)
        }
        let full = try batch(60)
        #expect(full.requests.count == 60 && !full.startOverflow)
        let limited = try batch(61)
        #expect(limited.requests.count == 60 && limited.startOverflow)
        #expect(limited.warnings == [.startCapacity(profile: owner)])
    }

    @Test func aManualStartAtACivilSlotRespectsOtherShiftsAndQueuedRules() throws {
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let wall = try #require(WallTime(hour: 0, minute: 2))
        let slot = ChecklistSchedule.Slot(id: UUID(), time: wall)
        var template = try list(automatic: false)
        var draft = template.current.schema
        draft.schedule = ChecklistSchedule(zone: "UTC", first: day, rhythm: .every(days: 1), slots: [slot])
        try template.publish(draft, basedOn: template.current.id)
        let atStart = rule(.checklist(template.id), .afterStart(seconds: 0))
        let daily = rule(atStart.destination, .daily(wall))
        let form = try form()
        let source = try snapshot(forms: [form], lists: [template],
            rules: [atStart, daily, rule(.form(form.id), atStart.timing)])
        let earlier = try shift(at: clock(25.125))
        let first = try shift(at: clock(120))
        let second = try shift(at: clock(120))
        let later = try shift(at: clock(120.125))
        func live(_ shift: ActualShift, after prior: ActualShift) throws -> [ModuleReminderRequest] {
            try ModuleReminders.project(state: state(), tracking: tracking(shift.created, [prior, shift]),
                workspaces: [owner: source], books: [:], options: [owner: all], until: clock(3600),
                purpose: .scheduling, startedShift: shift.id).requests
        }
        let old = try #require(project(source, [earlier], now: clock(26)).requests.first { $0.fire == clock(120) })
        let pending = ModuleReminderDelta.Pending(id: old.id, fire: old.fire, sound: old.sound)
        let incoming = try live(first, after: earlier)
        let immediate = try #require(incoming.first { $0.immediate && $0.kind == .checklist })
        #expect(immediate.deliverySlot == old.deliverySlot)
        let keep = try ModuleReminderDelta(tracking: [], modules: incoming, pending: [pending],
                                           allowed: true, now: clock(120.25))
        #expect(keep.remove.isEmpty && keep.replace.count == 1)
        #expect(keep.replace.allSatisfy { $0.id.contains(form.id.uuidString) })
        var stale = pending
        stale.contentCurrent = false
        let replace = try ModuleReminderDelta(tracking: [], modules: incoming, pending: [stale],
                                              allowed: true, now: clock(120.25))
        #expect(replace.remove == [old.id] && replace.replace.contains { $0.id == immediate.id })
        let shared = try live(second, after: first)
        let existing = try #require(replace.replace.first { $0.id == immediate.id })
        for inventory in [[], [existing.pending]] {
            let again = try ModuleReminderDelta(tracking: [], modules: shared, pending: inventory,
                                                allowed: true, now: clock(120.5))
            #expect(again.remove.isEmpty && again.replace.count == 1)
            #expect(again.replace.first?.id.contains(form.id.uuidString) == true)
        }
        let separate = try live(later, after: first).filter(\.immediate)
        #expect(separate.count == 2 && separate.contains { $0.kind == .checklist && $0.deliverySlot != old.deliverySlot })
    }

    @Test func exactSlotsUseScheduleZoneAndDoNotShareShiftCompletion() throws {
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let slots = try [46, 47].map { minute in
            ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 5, minute: minute)))
        }
        let plan = ChecklistSchedule(zone: "Asia/Kathmandu", first: day, rhythm: .weekdays([1]), slots: slots)
        var template = try list(automatic: false)
        var draft = template.current.schema
        draft.schedule = plan
        try template.publish(draft, basedOn: template.current.id)
        let active = try shift(end: clock(240))
        let parallel = try shift(end: clock(240))
        let rules = [rule(.checklist(template.id), .every(seconds: 60))]
        func workspace(_ runs: [ChecklistRun] = []) throws -> WorkspaceSnapshot {
            try snapshot(lists: [template], runs: runs, rules: rules)
        }
        let original = try workspace()
        let requests = try project(original, [active]).requests
        try #require(requests.map(\.fire) == [clock(60), clock(120), clock(180)])
        #expect(requests.allSatisfy { $0.id.utf8.count <= 512 && !$0.id.contains(draft.title) })
        let shared = try project(original, [active, parallel]).requests
        #expect(shared.map(\.fire) == [clock(60), clock(120), clock(180), clock(180)])
        #expect(try resolve(requests[0].tap, original, active) == nil)
        let prompted = ChecklistKey(profile: owner, template: template.id, source: .prompted(active.id))
        #expect(try resolve(requests[2].tap, original, active) == .checklist(prompted))
        var runs = try slots.enumerated().map { index, slot in
            try ChecklistRun(version: template.current, source: .scheduled(slot: slot.id, day: day),
                             created: requests[index].fire)
        }
        for index in runs.indices {
            #expect(try resolve(requests[index].tap, workspace(runs), active) == .checklist(runs[index].id))
        }
        let first = runs[0].id
        try runs[0].apply(.complete, to: first, revision: 0, at: clock(60))
        #expect(try resolve(requests[0].tap, workspace(runs), active) == nil)
        #expect(try project(workspace(runs), [active], capacity: 1).requests == [requests[1]])
        var linked = try ChecklistRun(version: template.current, source: prompted.source, created: epoch)
        try linked.apply(.complete, to: prompted, revision: 0, at: epoch)
        runs.append(linked)
        #expect(try project(workspace(runs), [active], capacity: 1).requests == [requests[1]])
        #expect(try resolve(requests[1].tap, workspace(runs), active) == .checklist(runs[1].id))
        #expect(try resolve(requests[2].tap, workspace(runs), active) == nil)

        // Even if civil times are unchanged, a stale tap is not authority
        // to open a new publication, a different slot or a prompted draft.
        draft.title = "Revised"
        try template.publish(draft, basedOn: template.current.id)
        let revised = try project(workspace(), [active]).requests
        try #require(revised.count == requests.count)
        #expect(revised[1].id != requests[1].id)
        let next = try ChecklistRun(version: template.current, source: runs[1].source, created: clock(120))
        #expect(try resolve(requests[1].tap, workspace([next]), active) == nil)
        #expect(try resolve(revised[1].tap, workspace(runs), active) == nil)
        #expect(try resolve(revised[1].tap, workspace([next]), active) == .checklist(next.id))
        draft.schedule = nil
        try template.publish(draft, basedOn: template.current.id)
        #expect(try resolve(revised[1].tap, workspace(), active) == nil)
    }

    @Test func roundedTriggerAndOffRhythmDayStayLinkedToTheirOwnShift() throws {
        let first = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let slot = ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 0, minute: 1)))
        let plan = ChecklistSchedule(zone: "UTC", first: first, rhythm: .every(days: 2), slots: [slot])
        var template = try list(automatic: false)
        var draft = template.current.schema
        draft.schedule = plan
        try template.publish(draft, basedOn: template.current.id)
        let rules = [rule(.checklist(template.id), .afterStart(seconds: 59))]
        let workspace = try snapshot(lists: [template], rules: rules)
        for offset in [0.25, 86_401] {
            let active = try shift(at: clock(offset))
            let result = try project(workspace, [active], now: clock(offset), until: clock(offset + 65))
            let tap = try #require(result.requests.first?.tap)
            #expect(tap.fire == clock(offset < 1 ? 60 : 86_460))
            let expected = ChecklistKey(profile: owner, template: template.id, source: .prompted(active.id))
            #expect(try resolve(tap, workspace, active) == .checklist(expected))
        }
    }

    @Test func scheduleFollowsFirstFoldInstantAndSkipsSpringGap() throws {
        let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
        let clock = WorkCalendar(timeZone: zone)
        let time = try #require(WallTime(hour: 2, minute: 30))
        let gap = try #require(LocalDay(year: 2024, month: 3, day: 31))
        let fold = try #require(LocalDay(year: 2024, month: 10, day: 27))
        let slot = ChecklistSchedule.Slot(id: UUID(), time: time)
        var list = try list(automatic: true)
        var draft = list.current.schema
        draft.schedule = ChecklistSchedule(zone: zone.identifier, first: gap, rhythm: .every(days: 1), slots: [slot])
        try list.publish(draft, basedOn: list.current.id)
        let rule = rule(.checklist(list.id), .daily(time))
        let source = try snapshot(lists: [list], rules: [rule])
        for day in [gap, fold] {
            let interval = try clock.dayInterval(on: day)
            let active = try shift(at: interval.start, end: interval.end, zone: zone.identifier)
            let batch = try project(source, [active], now: interval.start, until: interval.end)
            if day == gap {
                #expect(batch.requests.isEmpty)
                #expect(batch.warnings == [.work(profile: owner, origin: .actual(active.id), rule: rule.id, .gap(day))])
            } else {
                let resolution = try clock.resolve(time, on: day)
                let second = try #require(resolution.secondOccurrence)
                #expect(batch.requests.map(\.fire) == [resolution.date])
                let tap = try #require(batch.requests.first?.tap)
                let run = try ChecklistRun(version: list.current, source: .scheduled(slot: slot.id, day: day), created: tap.fire)
                let current = try snapshot(lists: [list], runs: [run], rules: [rule])
                #expect(try resolve(tap, current, active) == .checklist(run.id))
                #expect(try resolve(.init(id: tap.id, fire: second), current, active) == nil)
                #expect(try project(current, [active], now: tap.fire, until: interval.end).requests.isEmpty)
            }
        }
    }

    @Test func recoveryAfterManualStartCreatesOneShiftRunAndCompletionStopsItsReminders() throws {
        let template = try list(automatic: true)
        let active = try shift()
        let clock = try tracking(epoch, [active])
        let rules = [rule(.checklist(template.id), .every(seconds: 60))]
        let original = try snapshot(lists: [template], rules: rules)
        let key = ChecklistKey(profile: owner, template: template.id, source: .shift(active.id))
        func missing(_ workspace: WorkspaceSnapshot) throws -> [ChecklistKey] {
            try ModuleReminders.missingShiftRuns(state: state(), tracking: clock, workspaces: [owner: workspace])
        }
        #expect(try missing(original) == [key])
        let tx = WorkspaceTransaction(snapshot: original, head: nil, shifts: [active.id], files: [])
        let created = try tx.automatic(key, at: epoch)
        let event = try #require(created)
        guard case .run(var run) = event.value else { Issue.record("Expected a shift run"); return }
        let live = try snapshot(lists: [template], runs: [run], rules: rules)
        #expect(try missing(live).isEmpty)
        let repeated = WorkspaceTransaction(snapshot: live, head: nil, shifts: [active.id], files: [])
        #expect(try repeated.automatic(key, at: clock.asOf) == nil)
        let tap = try #require(project(live, [active]).requests.first?.tap)
        #expect(try resolve(tap, live, active) == .checklist(key))
        try run.apply(.complete, to: key, revision: run.revision, at: epoch)
        let closed = try snapshot(lists: [template], runs: [run], rules: rules)
        #expect(try missing(closed).isEmpty)
        #expect(try project(closed, [active]).requests.isEmpty)
        #expect(try resolve(tap, closed, active) == nil)
    }

    @Test func explicitListTapUsesOneLinkedOperationAcrossIntervalsAndTemplateChanges() throws {
        var template = try list(automatic: false)
        let active = try shift()
        let rules = [rule(.checklist(template.id), .every(seconds: 120))]
        let empty = try snapshot(lists: [template], rules: rules)
        let batch = try project(empty, [active], capacity: 2)
        let key = ChecklistKey(profile: owner, template: template.id, source: .prompted(active.id))
        #expect(batch.requests.count == 2)
        for item in batch.requests {
            #expect(try resolve(item.tap, empty, active) == .checklist(key))
        }
        let started = try template.start(key, at: clock(120), basedOn: template.current.id, existing: nil)
        var updated = template.current.schema
        updated.atShiftStart = true
        try template.publish(updated, basedOn: template.current.id)
        let changed = try snapshot(lists: [template], runs: [started], rules: rules)
        let pending = try ModuleReminders.missingShiftRuns(state: state(), tracking: tracking(clock(125), [active]),
                                                           workspaces: [owner: changed])
        #expect(pending.isEmpty)
        let auto = ChecklistKey(profile: owner, template: template.id, source: .shift(active.id))
        let prior = WorkspaceTransaction(snapshot: changed, head: nil, shifts: [active.id], files: [])
        #expect(try prior.automatic(auto, at: clock(125)) == nil)
        let other = try template.start(auto, at: clock(125), basedOn: template.current.id, existing: nil)
        let duplicate = WorkspaceEvent(id: UUID(), profile: owner, number: changed.generation + 1,
                                       recorded: clock(125), value: .run(other))
        #expect(throws: ChecklistIssue.stale) { try prior.verify(duplicate) }
        let last = try #require(batch.requests.last)
        #expect(try resolve(last.tap, changed, active) == .checklist(key))
    }

    @Test func twoListsPromptedInOneShiftHaveDistinctKeysAndRequireARealLink() throws {
        let first = try list(automatic: false)
        let second = try list(automatic: false)
        let active = try shift()
        let lists = [first, second]
        let rules = lists.map { rule(.checklist($0.id), .afterStart(seconds: 120)) }
        let source = try snapshot(lists: lists, rules: rules)
        let alerts = try project(source, [active]).requests
        #expect(alerts.count == 2)
        let unlinked = WorkspaceTransaction(snapshot: source, head: nil, shifts: [], files: [])
        let choice = WorkspaceShift(id: active.id, profile: owner, title: "Active")
        let missingStatus = WorkspaceTransaction(snapshot: source, head: nil, shifts: [active.id], files: [])
        let linked = try WorkspaceTransaction(snapshot: source.including(shift: choice), head: nil, shifts: [active.id], files: [])
        var keys = Set<String>()
        for alert in alerts {
            guard case .checklist(let key) = try resolve(alert.tap, source, active) else {
                Issue.record("Expected a checklist")
                return
            }
            #expect(key.source == .prompted(active.id))
            let automatic = ChecklistKey(profile: owner, template: key.template, source: .shift(active.id))
            #expect(key.storageKey == automatic.storageKey)
            let list = try #require(lists.first { $0.id == key.template })
            let run = try list.start(key, at: clock(120), basedOn: list.current.id, existing: nil)
            let change = WorkspaceChange.run(previous: nil, value: run)
            #expect(throws: JournalIssue.missingLink) { try unlinked.prepare(change, at: clock(120)) }
            #expect(throws: JournalIssue.missingLink) { try missingStatus.prepare(change, at: clock(120)) }
            #expect(throws: ChecklistIssue.wrongTarget) { try linked.automatic(key, at: clock(120)) }
            let event = try linked.prepare(change, at: clock(120))
            try linked.verify(event)
            #expect(event.value.shiftID == active.id)
            keys.insert(key.storageKey)
        }
        #expect(keys.count == 2)
    }

    @Test func paymentScheduleEditsReplaceMoveAndRemoveOnlyTheAffectedAlert() throws {
        let f = try PayScheduleFixture(owner: owner)
        var book = f.book
        func requests() throws -> [ModuleReminderRequest] {
            try ModuleReminders.project(state: state([.earnings]), tracking: tracking(f.now, []),
                workspaces: [:], books: [owner: book], options: [owner: all], until: clock(48 * 3600)).requests
        }
        func route(_ request: ModuleReminderRequest) throws -> ModuleReminderRoute? {
            try ModuleReminders.resolve(request.tap, state: state([.earnings]), tracking: tracking(request.fire, []),
                                        workspaces: [:], books: [owner: book], options: [owner: all])
        }
        func delta(from old: ModuleReminderRequest) throws -> ModuleReminderDelta {
            let pending = ModuleReminderDelta.Pending(id: old.id, fire: old.fire, sound: old.sound)
            return try ModuleReminderDelta(tracking: [], modules: requests(), pending: [pending], allowed: true, now: f.now)
        }
        let original = try #require(requests().first)
        #expect(original.fire == clock(8 * 3600))
        let revision = try f.edit(f.page(book))
        try book.append(revision)
        let updated = try #require(requests().first)
        #expect(try requests().count == 1)
        #expect(updated.id == original.id && updated.fire == clock(9 * 3600))
        #expect(try route(original) == nil)
        #expect(try route(updated) == .payment(profile: owner))
        let changed = try delta(from: original)
        #expect(changed.remove.isEmpty && changed.replace.map(\.fire) == [updated.fire])
        let page = try f.page(book)
        var draft = PayCalendarDraft(zone: "UTC", source: page.window.calendar, credit: .end)
        draft.payments[0].dayOffset = "1"
        try book.append(page.calendarEvent(draft.calendar(), credit: .end, recorded: f.now))
        let moved = try #require(requests().first)
        let relocated = try delta(from: updated)
        #expect(moved.id != updated.id && moved.fire == clock(33 * 3600))
        #expect(relocated.remove == [updated.id] && relocated.replace.map(\.id) == [moved.id])
        let current = try f.page(book)
        var empty = PayCalendarDraft(zone: "UTC", source: current.window.calendar, credit: .end)
        empty.payments = []
        try book.append(current.calendarEvent(empty.calendar(), credit: .end, recorded: f.now))
        let removed = try delta(from: moved)
        #expect(removed.remove == [moved.id] && removed.replace.isEmpty)
        #expect(try route(moved) == nil)
    }

    @Test func latestPayCalendarHasItsOwnZoneAndNeverExposesAmountsOrLabels() throws {
        var book = PayBook(profile: owner)
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        for hour in [7, 8] {
            let time = try #require(WallTime(hour: hour))
            let rule = PayDueRule(id: UUID(), label: "SyntheticSalary", date: .relative(to: .first, days: 0),
                                  reminder: time)
            let schedule = try PayPeriodCalendar(id: UUID(), zone: "Asia/Kathmandu",
                                                 scheme: .repeatingDays(anchor: day, length: 1), payments: [rule])
            try book.append(.init(id: schedule.id, profile: owner, recorded: epoch, entry: .calendar(schedule, credit: .end)))
        }
        let tracking = try tracking(epoch, [])
        func payment(_ modules: Set<Module>, enabled: Bool) throws -> [ModuleReminderRequest] {
            try ModuleReminders.project(state: state(modules), tracking: tracking, workspaces: [:], books: [owner: book],
                                        options: [owner: .init(payments: enabled)], until: clock(20_000)).requests
        }
        #expect(try payment([.earnings], enabled: false).isEmpty)
        #expect(try payment([.workspace], enabled: true).isEmpty)
        let due = try payment([.earnings], enabled: true)
        #expect(due.map(\.fire) == [clock(8100)])
        let request = try #require(due.first)
        #expect(request.kind == .payment && !request.id.contains("Synthetic") && !request.sound)
        let current = try self.tracking(request.fire, [])
        let route = try ModuleReminders.resolve(request.tap, state: state(), tracking: current,
                                                workspaces: [:], books: [owner: book], options: [owner: all])
        #expect(route == .payment(profile: owner))
        let laterShifts = (0..<70).map { index in
            TrackingReminder(id: TrackingReminder.prefix + String(index) + ".start", kind: .start,
                             fire: request.fire.addingTimeInterval(Double(index + 1)), sound: false)
        }
        let loaded = try ModuleReminderDelta(tracking: laterShifts, modules: [request], pending: [],
                                              allowed: true, now: epoch)
        #expect(loaded.replace.count == 60 && loaded.replace.first?.id == request.id)
        let retained = try ModuleReminderDelta(tracking: laterShifts, modules: [request],
            pending: loaded.replace.map(\.pending), allowed: true, now: epoch)
        #expect(retained.remove.isEmpty && retained.replace.isEmpty)
        #expect(throws: TrackingError.wrongProfile) {
            _ = try ModuleReminders.project(state: state(), tracking: current, workspaces: [:],
                                            books: [owner: PayBook(profile: UUID())], options: [owner: all], until: clock(10_000))
        }
    }

    @Test func denialAndChangedSettingsOnlyRemoveOwnedRequests() throws {
        let template = try form()
        let source = try snapshot(forms: [template], rules: [rule(.form(template.id), .afterStart(seconds: 60))])
        let modules = try project(source, [shift()]).requests
        let alert = try #require(modules.first)
        let inherited = TrackingReminder(id: TrackingReminder.prefix + owner.uuidString + ".end",
                                         kind: .end, fire: clock(800), sound: false)
        let unrelated = ModuleReminderDelta.Pending(id: "another.feature", fire: nil, sound: false)
        let old = ModuleReminderDelta.Pending(id: inherited.id, fire: inherited.fire, sound: false)
        let extra = ModuleReminderDelta.Pending(id: alert.id, fire: alert.tap.fire, sound: true)
        let pending = [unrelated, old, extra]
        func delta(_ permitted: Bool, _ room: Int) throws -> ModuleReminderDelta {
            try ModuleReminderDelta(tracking: [inherited], modules: modules, pending: pending,
                                    allowed: permitted, now: epoch, capacity: room)
        }
        let denied = try delta(false, 3)
        #expect(denied.blocked && denied.replace.isEmpty && denied.remove == [inherited.id, alert.id])
        let full = try delta(true, 2)
        #expect(full.remove == [inherited.id] && full.replace.isEmpty)
        let tie = TrackingReminder(id: inherited.id, kind: .end, fire: alert.tap.fire, sound: false)
        let simultaneous = try ModuleReminderDelta(tracking: [tie], modules: modules, pending: pending,
                                                    allowed: true, now: epoch, capacity: 2)
        #expect(simultaneous.remove == [alert.id])
        #expect(simultaneous.replace.map(\.id) == [inherited.id])
        let repeated = try delta(true, 3)
        #expect(!repeated.blocked && repeated.remove.isEmpty && repeated.replace.isEmpty)
        let disabled = try ModuleReminderDelta(tracking: [inherited], modules: [], pending: pending,
                                               allowed: true, now: epoch)
        #expect(disabled.remove == [alert.id] && disabled.replace.isEmpty)
        let changed = try ModuleReminderDelta(tracking: [inherited], modules: modules,
            pending: [unrelated, old, .init(id: alert.id, fire: alert.tap.fire, sound: false)], allowed: true, now: epoch)
        #expect(changed.replace.map(\.id) == [alert.id])
    }

    @Test func horizonAndCapacityAreFiniteAndDuplicateShiftInputFails() throws {
        let template = try form()
        let active = try shift()
        let workspace = try snapshot(forms: [template], rules: [rule(.form(template.id), .every(seconds: 1))])
        #expect(try project(workspace, [active], capacity: .max).requests.count == 60)
        #expect(try project(workspace, [active], capacity: 0).requests.isEmpty)
        #expect(throws: TrackingError.invalidWindow) { _ = try project(workspace, [active], until: epoch) }
        #expect(throws: TrackingError.invalidWindow) { _ = try project(workspace, [active], until: clock(367 * 86400)) }
        #expect(throws: TrackingError.duplicate) { _ = try project(workspace, [active, active]) }
    }

    @Test func simultaneousShiftsKeepIndependentRunScopesAndReopeningOnlyRestoresOne() throws {
        let template = try list(automatic: true)
        let first = try shift()
        let other = try shift()
        let rules = [rule(.checklist(template.id), .every(seconds: 90))]
        let key = ChecklistKey(profile: owner, template: template.id, source: .shift(first.id))
        var run = try template.start(key, at: epoch, basedOn: template.current.id, existing: nil)
        try run.apply(.complete, to: key, revision: run.revision, at: epoch)
        let closed = try snapshot(lists: [template], runs: [run], rules: rules)
        let requested = try project(closed, [first, other], until: clock(120))
        #expect(requested.requests.count == 1)
        let tap = try #require(requested.requests.first?.tap)
        let otherKey = ChecklistKey(profile: owner, template: template.id, source: .shift(other.id))
        #expect(try resolve(tap, closed, other) == .checklist(otherKey))
        #expect(try resolve(tap, closed, first) == nil)
        let missing = try ModuleReminders.missingShiftRuns(state: state(), tracking: tracking(epoch, [first, other]),
                                                           workspaces: [owner: closed])
        #expect(missing == [otherKey])
        try run.apply(.reopen, to: key, revision: run.revision, at: clock(30))
        let reopened = try snapshot(lists: [template], runs: [run], rules: rules)
        let all = try project(reopened, [other, first], now: clock(40), until: clock(120))
        #expect(all.requests.count == 2 && all.requests.contains(requested.requests[0]))
        #expect(try project(reopened, [first, other], now: clock(40), until: clock(120)) == all)
    }

    @Test func sameKeyMovesAfterADeadlineEditAndOldTapCanNoLongerOpen() throws {
        let template = try form()
        let rules = [rule(.form(template.id), .beforeEnd(seconds: 90))]
        let workspace = try snapshot(forms: [template], rules: rules)
        var active = try shift(end: clock(600))
        let first = try project(workspace, [active])
        let old = try #require(first.requests.first)
        try active.rescheduleEnd(clock(900), revision: active.revision, now: clock(20))
        let updated = try project(workspace, [active], now: clock(20))
        let new = try #require(updated.requests.first)
        #expect(old.id == new.id && old.tap.fire == clock(510) && new.tap.fire == clock(810))
        #expect(try resolve(old.tap, workspace, active) == nil)
        #expect(try resolve(new.tap, workspace, active) == .form(profile: owner, template: template.id, shift: active.id))
        let delta = try ModuleReminderDelta(tracking: [], modules: updated.requests,
            pending: [.init(id: old.id, fire: old.tap.fire, sound: old.sound)], allowed: true, now: clock(20))
        #expect(delta.remove.isEmpty && delta.replace.count == 1 && delta.replace.first?.fire == new.tap.fire)
    }
}
