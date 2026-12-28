import Foundation
import GRDB
import Testing
@testable import Worktact

struct WorkspaceReplayTests {
    private let owner = WorkProfile(name: "Test", zone: "UTC")
    private let now = Date(timeIntervalSinceReferenceDate: 3600)

    private func database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: ":memory:")
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE profile(id BLOB PRIMARY KEY NOT NULL)")
            try db.execute(sql: "INSERT INTO profile(id) VALUES(?)", arguments: [owner.id])
            try ModuleSchema.install(in: db)
            try ModuleSchema.installBalances(in: db)
            try ModuleSchema.installFactors(in: db)
        }
        return queue
    }

    private func verify(_ events: [WorkspaceEvent], in db: Database) throws {
        var audit = ModuleAudit(db: db)
        var checked = [WorkspaceEvent]()
        try audit.workspace(profile: owner, shift: { _ in nil }) { row in
            guard case .workspace(let event) = row else { throw StoreFailure.damaged }
            checked.append(event)
        }
        #expect(checked == events)
        try audit.verifyCounts()
    }

    @Test func editReadsOnlyOldAndNewLinksAndReplaysTheWholeHistory() throws {
        let source = try database()
        let events: [WorkspaceEvent] = try source.write { db in
            let ledger = WorkspaceLedger(db: db)
            let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: now)
            var events = [WorkspaceEvent]()
            func save(_ change: WorkspaceChange) throws {
                let event = try writer.save(change, generation: events.count, staged: [:], shift: { _ in nil },
                                            validate: { _ in }, reserve: { _, _ in })
                events.append(event)
            }
            func item(_ name: String, _ kind: JournalReference.Kind = .object) throws -> JournalItem {
                let value = try JournalItem(id: UUID(), profile: owner.id, kind: kind, detail: .init(title: name))
                try save(.catalog(previous: nil, value: value))
                return value
            }
            for index in 0..<24 { _ = try item("Other \(index)") }
            let a = try item("A"), b = try item("B"), category = try item("Group", .category)
            let form = try FormTemplate(profileID: owner.id, schema: FormDraft(title: "Form",
                fields: [FormField(label: "Field", kind: .line)]))
            try save(.form(previous: nil, value: form))
            let unrelated = try form.duplicate(titled: "Other")
            try save(.form(previous: nil, value: unrelated))
            let entry = try form.makeEntry([], basedOn: form.current.id)
            var note = JournalDraft(occurred: now, zone: "UTC", category: category.reference,
                                    object: .selected(a.reference), title: "Sample", form: entry)
            let id = UUID()
            try save(.record(id: id, previous: nil, draft: note))
            let first = try #require(try ledger.record(profile: owner.id, id: id))
            let old = try a.updating(a.detail, archived: true, expected: a.revision)
            try save(.catalog(previous: a, value: old))
            var archived = form
            archived.setArchived(true)
            try save(.form(previous: form, value: archived))
            note.text = "With old references"
            try save(.record(id: id, previous: first, draft: note))
            let current = try #require(try ledger.record(profile: owner.id, id: id))
            #expect(throws: JournalIssue.stale) {
                try save(.record(id: UUID(), previous: nil, draft: note))
            }
            note.object = .selected(b.reference)
            let change = WorkspaceChange.record(id: id, previous: current, draft: note)
            var links = WorkspaceWriter.Links(change)
            links.include(current.draft)
            let slice = try ledger.snapshot(profile: owner, shifts: [], suggested: nil, scope: .edit(links))
            #expect(Set(slice.catalog.map(\.id)) == Set([a.id, b.id, category.id]))
            #expect(slice.forms == [archived] && slice.checklists.isEmpty && slice.reminders.isEmpty)
            try save(change)
            try verify(events, in: db)
            return events
        }

        let destination = try database()
        try destination.write { db in
            let ledger = WorkspaceLedger(db: db)
            let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: now)
            for event in events { try writer.replay(event, shift: { _ in nil }) }
            try verify(events, in: db)
            // The audit must still inspect an unrelated catalog head.
            try db.execute(sql: """
                UPDATE workspaceHead SET archived=1
                WHERE profile=? AND event=?
                """, arguments: [owner.id, try #require(events.first).id])
            #expect(throws: StoreFailure.damaged) { try verify(events, in: db) }
        }
    }

    @Test func changingReminderTargetChecksBothDestinationsAndPreservesTombstones() throws {
        let queue = try database()
        try queue.write { db in
            let ledger = WorkspaceLedger(db: db)
            let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: now)
            var events = [WorkspaceEvent]()
            func append(_ value: WorkspaceEvent.Revision) throws {
                let event = WorkspaceEvent(id: UUID(), profile: owner.id, number: events.count + 1, recorded: now,
                                           value: value)
                try writer.replay(event, shift: { _ in nil })
                events.append(event)
            }
            let form = try FormTemplate(profileID: owner.id, schema: FormDraft(title: "Form",
                fields: [FormField(label: "Field", kind: .line)]))
            let list = try ChecklistTemplate(profile: owner.id, schema: .init(title: "List",
                items: [.init(id: UUID(), title: "Step", required: true)]))
            try append(.form(form))
            try append(.form(form.duplicate(titled: "Other")))
            try append(.checklist(list))
            var rule = WorkspaceReminder.Rule(id: UUID(), profile: owner.id, enabled: true,
                                              destination: .form(form.id), timing: .afterStart(seconds: 30))
            try append(.reminder(rule))
            let prior = rule
            rule.destination = .checklist(UUID())
            #expect(throws: ChecklistIssue.inactive) { try append(.reminder(rule)) }
            rule.destination = .checklist(list.id)
            let links = WorkspaceWriter.Links(WorkspaceEvent.Revision.reminder(rule))
            let snapshot = try ledger.snapshot(profile: owner, shifts: [], suggested: nil, scope: .edit(links))
            #expect(snapshot.reminders == [prior] && snapshot.forms == [form] && snapshot.checklists == [list])
            try append(.reminder(rule))
            try append(.removeReminder(rule.id))
            #expect(throws: StoreFailure.stale) { try append(.reminder(prior)) }
            try verify(events, in: db)
        }
    }
}
