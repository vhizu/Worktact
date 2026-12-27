import Foundation
import Testing
@testable import Worktact

struct WorkspaceChecklistStateTests {
    private let profile = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 0)

    private func template() throws -> ChecklistTemplate {
        try ChecklistTemplate(profile: profile, schema: ChecklistDraft(
            title: "A", items: [.init(id: UUID(), title: "X", required: true)]
        ))
    }

    @Test func previewSkipsNonexistentClockAndReportsRepeatedWallTimes() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        var draft = WorkspaceChecklistDraft(previous: nil, zone: zone, now: now)
        draft.schema.title = "A"
        draft.schema.items = [.init(id: UUID(), title: "X", required: true)]
        draft.scheduled = true
        draft.first = LocalDay(year: 2026, month: 3, day: 6)
        draft.mode = .weekdays
        draft.weekdays = [7]
        let time = try #require(WallTime(hour: 2, minute: 30, second: 13))
        let id = UUID()
        draft.slots = [.init(id: id, time: time)]
        let gap = try draft.preview()
        #expect(gap.count == 1)
        #expect(gap[0].resolution == nil)
        let sunday = try #require(LocalDay(year: 2026, month: 3, day: 8))
        #expect(gap[0].source == .scheduled(slot: id, day: sunday))
        draft.first = LocalDay(year: 2026, month: 11, day: 1)
        draft.slots[0].time = try #require(WallTime(hour: 1, minute: 30))
        let fold = try draft.preview()
        #expect(fold.first?.resolution?.secondOccurrence != nil)
        draft.slots.append(.init(id: UUID(), time: draft.slots[0].time))
        #expect(throws: ChecklistIssue.invalidSchedule) { try draft.proposal() }
        draft.slots.removeLast()
        draft.mode = .interval
        for interval in ["0", "-1", "1.5", String(Int.max) + "0"] {
            draft.interval = interval
            #expect(throws: ChecklistIssue.invalidSchedule) { try draft.proposal() }
        }
        draft.interval = "8"
        #expect(try draft.proposal().schedule?.rhythm == .every(days: 8))
    }

    @Test func scheduleEditsRetainZoneAndStableSlots() throws {
        var previous = try template()
        let slot = ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 9, minute: 30, second: 20)))
        let day = try #require(LocalDay(year: 2026, month: 1, day: 1))
        var schema = previous.current.schema
        schema.schedule = ChecklistSchedule(zone: "Asia/Kolkata", first: day, rhythm: .weekdays([5, 1]), slots: [slot])
        try previous.publish(schema, basedOn: previous.current.id)
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                           generation: 4, checklists: [previous])
        var draft = WorkspaceChecklistDraft(previous: previous, zone: .gmt, now: now)
        #expect(try draft.proposal() == schema)
        draft.schema.atShiftStart = true
        draft.slots[0].time = try #require(WorkspaceCivil.time(now, keeping: slot.time.second))
        guard case .checklist(let old, let changed) = try draft.change(in: source) else {
            Issue.record("Expected a checklist")
            return
        }
        #expect(old == previous)
        #expect(changed.current.sequence == previous.current.sequence + 1)
        #expect(changed.current.schema.schedule?.zone == "Asia/Kolkata")
        #expect(changed.current.schema.schedule?.slots.first?.id == slot.id)
        #expect(changed.current.schema.schedule?.slots.first?.time.second == 20)
        #expect(changed.current.schema.items == previous.current.schema.items)
    }

    @Test func completedRunBelongsToOneOccurrenceAndCanReopenAfterTemplateArchive() throws {
        var list = try template()
        let key = ChecklistKey(profile: profile, template: list.id, source: .manual(UUID()))
        let original = try list.start(key, at: now, basedOn: list.current.id, existing: nil)
        var changed = original
        #expect(throws: ChecklistIssue.missingRequired) {
            try changed.apply(.complete, to: key, revision: 0, at: now)
        }
        let item = list.current.schema.items[0]
        try changed.apply(.set(item.id, checked: true), to: key, revision: 0, at: now)
        try changed.apply(.complete, to: key, revision: 1, at: now)
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                           generation: 1, checklists: [list])
        try WorkspaceChange.run(previous: nil, value: changed).validate(in: source)
        #expect(original.checked.isEmpty)
        let next = ChecklistKey(profile: profile, template: list.id, source: .manual(UUID()))
        let another = try list.start(next, at: now, basedOn: list.current.id, existing: nil)
        #expect(another.checked.isEmpty && !another.completed)
        var replacement = list.current.schema
        replacement.items[0].title = "After"
        try list.publish(replacement, basedOn: list.current.id)
        list.setArchived(true)
        let archived = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                             generation: 2, checklists: [list], runs: [changed])
        var reopened = changed
        try reopened.apply(.reopen, to: key, revision: 2, at: now)
        try WorkspaceChange.run(previous: changed, value: reopened).validate(in: archived)
        #expect(reopened.version.schema.items[0].title == "X")
        #expect(throws: ChecklistIssue.inactive) {
            try WorkspaceChange.run(previous: nil, value: another).validate(in: archived)
        }
        #expect(throws: ChecklistIssue.stale) {
            try WorkspaceChange.run(previous: original, value: reopened).validate(in: archived)
        }
    }

    @Test func reminderModesPreserveIDsAndRejectUnavailableDestinations() throws {
        let list = try template()
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                           generation: 1, checklists: [list])
        var draft = WorkspaceReminderDraft(previous: nil, zone: .gmt, now: now)
        draft.checklist = list.id
        draft.duration = "0"
        #expect(try draft.timing() == .afterStart(seconds: 0))
        draft.mode = .recurring
        #expect(throws: ChecklistIssue.invalidSchedule) { try draft.change(in: source) }
        draft.duration = "1:00:03"
        #expect(try draft.timing() == .every(seconds: 3_603))
        draft.mode = .before
        #expect(try draft.timing() == .beforeEnd(seconds: 3_603))
        draft.mode = .daily
        let time = try #require(WallTime(hour: 0, minute: 1, second: 2))
        draft.time = time
        guard case .reminder(_, let proposal) = try draft.change(in: source) else {
            Issue.record("Expected reminder")
            return
        }
        let rule = try #require(proposal)
        #expect(rule.timing == .daily(time))
        #expect(rule.id == draft.id)
        var changed = WorkspaceReminderDraft(previous: rule, zone: .gmt, now: now)
        var disabled = list
        disabled.setArchived(true)
        let archived = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                             generation: 2, checklists: [disabled], reminders: [rule])
        #expect(throws: ChecklistIssue.inactive) { try changed.change(in: archived) }
        changed.enabled = false
        _ = try changed.change(in: archived)
        changed.checklist = UUID()
        #expect(throws: ChecklistIssue.inactive) { try changed.change(in: archived) }
        try WorkspaceChange.reminder(previous: rule, value: nil).validate(in: archived)
    }
}
