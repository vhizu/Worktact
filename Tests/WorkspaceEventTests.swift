import Foundation
import Testing
@testable import Worktact

struct WorkspaceEventTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 500)

    @Test @MainActor func replacingOnePhotoKeepsTheOuterSelectionUntilTheSheetIsAccepted() {
        let edits = DraftPhotoSelections()
        let field = UUID(), initial = UUID(), unrelated = UUID()
        let interval = edits.interval
        #expect(edits.selected(initial, field: field).isEmpty)
        #expect(edits.finish(keeping: [initial, unrelated]).isEmpty)
        #expect(edits.interval != interval)

        var pending = UUID()
        #expect(edits.selected(pending, field: field).isEmpty)
        for _ in 0..<1000 {
            let next = UUID()
            #expect(edits.selected(next, field: field) == [pending])
            pending = next
        }
        // Discard nested changes. Even a different field with an existing
        // photo must never be released unless this editor picked it.
        #expect(edits.finish(keeping: [initial]) == [pending])
        let accepted = UUID()
        #expect(edits.selected(accepted, field: field).isEmpty)
        #expect(edits.finish(keeping: [accepted]) == [initial])
        #expect(edits.finish(keeping: []) == [accepted])
        #expect(edits.finish(keeping: []).isEmpty)
    }

    @Test @MainActor func sharedPhotoIsKeptUntilTheLastReferenceIsRemoved() {
        let edits = DraftPhotoSelections()
        let one = UUID(), two = UUID(), shared = UUID(), next = UUID()
        #expect(edits.selected(shared, field: one).isEmpty)
        #expect(edits.selected(shared, field: two).isEmpty)
        #expect(edits.selected(next, field: one).isEmpty)
        #expect(edits.finish(keeping: [shared, next]).isEmpty)
        #expect(edits.finish(keeping: [next]) == [shared])
        #expect(edits.finish(keeping: []) == [next])
    }

    @Test func replayDerivesTheSameRevisionAndRejectsAChangedOwnerOrHead() throws {
        let entry = UUID()
        let file = UUID()
        let shot = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 0)
        let body = JournalDraft(occurred: now, zone: "UTC", title: "A", files: [file])
        let change = WorkspaceChange.record(id: entry, previous: nil, draft: body)
        let missing = WorkspaceTransaction(snapshot: shot, head: nil, shifts: [], files: [])
        #expect(throws: JournalIssue.missingLink) { try missing.prepare(change, at: now) }
        let first = WorkspaceTransaction(snapshot: shot, head: nil, shifts: [], files: [file])
        let inserted = try first.prepare(change, at: now)
        try first.verify(inserted)
        guard case .record(let record) = inserted.value else { Issue.record("Missing record"); return }
        let encoded = try JSONEncoder().encode(inserted)
        let saved = try JSONDecoder().decode(WorkspaceEvent.self, from: encoded)
        #expect(inserted == saved && inserted.number == 1 && inserted.value.fileIDs == [file])
        let switched = WorkspaceEvent(id: saved.id, profile: UUID(), number: saved.number, recorded: now, value: saved.value)
        #expect(throws: JournalIssue.wrongProfile) { try first.verify(switched) }
        let changed = WorkspaceEvent(id: saved.id, profile: owner, number: 3, recorded: now, value: saved.value)
        #expect(throws: JournalIssue.stale) { try first.verify(changed) }
        let second = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 1)
        let transaction = WorkspaceTransaction(snapshot: second, head: record, shifts: [], files: [file])
        #expect(throws: JournalIssue.stale) { try transaction.prepare(change, at: now) }
        let deleted = try transaction.prepare(.delete(record), at: now)
        try transaction.verify(deleted)
        guard case .record(let tombstone) = deleted.value else { Issue.record("Missing tombstone"); return }
        #expect(tombstone.deleted && tombstone.revision == 2 && tombstone.draft == record.draft)
    }

    @Test func schemaPhotoMustBeOwnedEvenIfTheAnswerIsEmpty() throws {
        let photo = UUID()
        let form = try FormTemplate(profileID: owner, schema: FormDraft(title: "A", fields: [
            FormField(label: "Optional", kind: .photo, initial: .photo(photo))
        ]))
        let answer = try form.makeEntry([], basedOn: form.current.id)
        let draft = JournalDraft(occurred: now, zone: "UTC", title: "A", form: answer)
        #expect(draft.attachmentIDs.isEmpty)
        let tests: [WorkspaceChange] = [
            .form(previous: nil, value: form),
            .record(id: UUID(), previous: nil, draft: draft)
        ]
        for (index, change) in tests.enumerated() {
            let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt,
                                                 generation: index, forms: index == 0 ? [] : [form])
            let context = WorkspaceTransaction(snapshot: snapshot, head: nil, shifts: [], files: [photo])
            let missing = WorkspaceTransaction(snapshot: snapshot, head: nil, shifts: [], files: [])
            let event = try context.prepare(change, at: now)
            #expect(event.value.fileIDs == [photo])
            try context.verify(event)
            #expect(throws: JournalIssue.missingLink) { try missing.prepare(change, at: now) }
            #expect(throws: JournalIssue.missingLink) { try missing.verify(event) }
        }
    }

    @Test func automaticRunsCheckTheShiftAndDeduplicateBeforeAndAfterArchive() throws {
        let item = ChecklistDraft.Item(id: UUID(), title: "B", required: true)
        let schema = ChecklistDraft(title: "A", items: [item], atShiftStart: true)
        var list = try ChecklistTemplate(profile: owner, schema: schema)
        let shot = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt,
                                         generation: 1, checklists: [list])
        let shift = UUID()
        let key = ChecklistKey(profile: owner, template: list.id, source: .shift(shift))
        let missing = WorkspaceTransaction(snapshot: shot, head: nil, shifts: [], files: [])
        #expect(throws: JournalIssue.missingLink) { try missing.automatic(key, at: now) }
        let open = WorkspaceTransaction(snapshot: shot, head: nil, shifts: [shift], files: [])
        let prepared = try open.automatic(key, at: now)
        let event = try #require(prepared)
        try open.verify(event)
        guard case .run(let run) = event.value else { Issue.record("Expected a checklist"); return }
        #expect(run.id == key && run.revision == 0 && !run.completed)
        list.setArchived(true)
        let archived = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt,
                                             generation: 3, checklists: [list], runs: [run])
        let next = WorkspaceTransaction(snapshot: archived, head: nil, shifts: [shift], files: [])
        #expect(try next.automatic(key, at: now) == nil)
        var result = run
        try result.apply(.set(item.id, checked: true), to: key, revision: 0, at: now)
        try result.apply(.complete, to: key, revision: 1, at: now)
        let updated = try next.prepare(.run(previous: run, value: result), at: now)
        try next.verify(updated)
        #expect(updated.value.key == event.value.key)
    }
}
