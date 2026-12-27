import Foundation
import Testing
@testable import Worktact

struct WorkspaceTransferTests {
    private let owner = UUID()
    private let shift = UUID()
    private let file = UUID()
    private let fallback = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 800)
    private let number = FormField(label: "Count", kind: .number(.init(precision: 2, signed: true, unit: "m")))
    private let photo = FormField(label: "Photo", kind: .photo)
    private let flag = FormField(label: "Flag", kind: .flag, required: true, initial: .flag(true))

    private func fixture() throws -> (JournalRecord, FormTemplate) {
        let original = try FormTemplate(profileID: owner, schema: .init(title: "A", fields: [number, photo]))
        let entry = try original.makeEntry([
            .init(fieldID: number.id, value: .number(FormNumber("+0,10"))),
            .init(fieldID: photo.id, value: .photo(file))
        ], basedOn: original.current.id)
        let draft = JournalDraft(occurred: now, zone: "UTC", shift: shift, object: .free("A"), text: "A", form: entry)
        let context = JournalContext(profile: owner, shifts: [shift], files: [file], templates: [original.id: original])
        return try (JournalRecord(id: UUID(), draft: draft, now: now, in: context), original)
    }

    private func target(_ previous: FormTemplate) throws -> FormTemplate {
        var next = previous
        var renamed = number
        renamed.label = "Length"
        let missing = FormField(label: "Extra", kind: .photo, initial: .photo(fallback))
        try next.publish(.init(title: "B", fields: [flag, photo, renamed, missing]), basedOn: previous.current.id)
        return next
    }

    private func transaction(_ previous: JournalRecord, _ template: FormTemplate) throws -> WorkspaceTransaction {
        let page = try WorkspaceSnapshot(profile: owner, profileName: "Synthetic", zone: .gmt,
                                         generation: 3, forms: [template])
        return WorkspaceTransaction(snapshot: page, head: previous, shifts: [shift], files: [file, fallback])
    }

    private func review(_ record: JournalRecord, _ template: FormTemplate) throws -> WorkspaceFormTransfer {
        var value = try WorkspaceFormTransfer(previous: record, target: template)
        value[flag.id] = .selected(.flag(false))
        value.confirm(true)
        return value
    }

    @Test func transferPreservesHistoricalLinksAndInputsAndNeverAdoptsDefaults() throws {
        let (record, template) = try fixture()
        let next = try target(template)
        let source = try #require(record.draft.form)
        var draft = try WorkspaceFormTransfer(previous: record, target: next)
        #expect(!draft.modified && !draft.canConfirm)
        #expect(draft.issues == [flag.id: .missing])
        draft.confirm(true)
        #expect(throws: JournalIssue.needsConfirmation) { try draft.change() }
        draft[number.id] = .raw("900")
        #expect(!draft.modified)
        draft[flag.id] = .selected(.flag(true))
        draft.confirm(true)
        #expect(draft.ready)
        draft[flag.id] = .selected(.flag(false))
        #expect(!draft.ready && draft.canConfirm)
        draft.confirm(true)
        let tx = try transaction(record, next)
        let event = try tx.prepare(draft.change(), at: now.addingTimeInterval(1))
        #expect(event.migration == .init(from: template.current.id, to: next.current.id))
        #expect(event.value.fileIDs == [file, fallback])
        let restored = try ArchiveJSON.decode(WorkspaceEvent.self, from: JSONEncoder().encode(event))
        try tx.verify(restored)
        guard case .record(let moved) = restored.value else { Issue.record("Expected record"); return }
        let result = try #require(moved.draft.form)
        #expect(result.version == next.current && result.id == source.id && result.answers.count == 3)
        #expect(result.answers.first?.value == .flag(false))
        #expect(moved.id == record.id && moved.revision == 2 && moved.created == record.created)
        var expected = record.draft
        expected.form = result
        #expect(moved.draft == expected && moved.draft.attachmentIDs == [file])
        let table = try FormTable(versions: [source.version, result.version])
        let locale = Locale(identifier: "ru_RU")
        #expect(try table.cells(for: source, locale: locale) == ["+0,10", file.uuidString, nil, nil, nil, nil])
        #expect(try table.cells(for: result, locale: locale) == [nil, nil, "false", file.uuidString, "+0,10", nil])
        #expect(record.draft.form == source && record.revision == 1)
    }

    @Test func directEditSubstitutionChangesAndOmissionsAreRejected() throws {
        let (record, template) = try fixture()
        let next = try target(template)
        let tx = try transaction(record, next)
        let change = try review(record, next).change()
        guard case .migrate(_, let id, let entry) = change else { Issue.record("Expected migration"); return }
        var ordinary = record.draft
        ordinary.form = entry
        let edit = WorkspaceChange.record(id: record.id, previous: record, draft: ordinary)
        #expect(throws: JournalIssue.stale) { try tx.prepare(edit, at: now) }
        let links = JournalContext(profile: owner, shifts: [shift], files: [file, fallback], templates: [next.id: next])
        #expect(throws: JournalIssue.stale) {
            try record.applying(.edit(ordinary), expected: 1, confirmed: true, now: now, in: links)
        }
        #expect(throws: JournalIssue.needsConfirmation) {
            try record.applying(.migrate(confirmedVersion: id, entry: entry),
                                expected: 1, confirmed: false, now: now, in: links)
        }
        let forged = try [
            entry.editing(number.id, to: .number(FormNumber("0"))),
            entry.editing(photo.id, to: nil),
            next.makeEntry(entry.answers, basedOn: id)
        ]
        for altered in forged {
            let substitution = WorkspaceChange.migrate(previous: record, confirmedVersion: id, entry: altered)
            #expect(throws: JournalIssue.stale) { try tx.prepare(substitution, at: now) }
        }
        let wrong = WorkspaceChange.migrate(previous: record, confirmedVersion: UUID(), entry: entry)
        #expect(throws: FormProblem.staleVersion) { try tx.prepare(wrong, at: now) }
    }

    @Test func staleTargetsTransferredHeadsAndMissingLinksCannotBeReused() throws {
        let (record, template) = try fixture()
        var next = try target(template)
        let tx = try transaction(record, next)
        let change = try review(record, next).change()
        let event = try tx.prepare(change, at: now)
        guard case .record(let moved) = event.value else { Issue.record("Expected record"); return }
        let again = try transaction(moved, next)
        #expect(throws: JournalIssue.stale) { try again.prepare(change, at: now) }
        for retained in [Set([file]), Set([fallback])] {
            let missing = WorkspaceTransaction(snapshot: tx.snapshot, head: record, shifts: [shift], files: retained)
            #expect(throws: JournalIssue.missingLink) { try missing.verify(event) }
        }
        let absent = WorkspaceTransaction(snapshot: tx.snapshot, head: record, shifts: [], files: [file, fallback])
        #expect(throws: JournalIssue.missingLink) { try absent.prepare(change, at: now) }
        next.setArchived(true)
        let archived = try transaction(record, next)
        #expect(throws: FormProblem.archived) { try archived.prepare(change, at: now) }
        var normal = record.draft
        normal.text = "Edited"
        let edit = WorkspaceChange.record(id: record.id, previous: record, draft: normal)
        try archived.verify(archived.prepare(edit, at: now))
        next.setArchived(false)
        var schema = next.current.schema
        schema.title = "C"
        try next.publish(schema, basedOn: next.current.id)
        let refreshed = try transaction(record, next)
        #expect(throws: JournalIssue.stale) { try refreshed.verify(event) }
        let other = try next.duplicate(titled: "Other")
        #expect(throws: JournalIssue.stale) { try WorkspaceFormTransfer(previous: record, target: other) }
        #expect(throws: JournalIssue.stale) { try WorkspaceFormTransfer(previous: moved, target: template) }
    }

    @Test func incompatibleAnswersBlockTransferIncludingEquivalentLabels() throws {
        let (record, template) = try fixture()
        let changed = [
            FormField(label: number.label, kind: number.kind),
            FormField(id: number.id, label: number.label, kind: .line),
            FormField(id: number.id, label: number.label, kind: .number(.init(precision: 2, signed: true, unit: "km"))),
            FormField(id: number.id, label: number.label, kind: .number(.init(precision: 1, signed: true, unit: "m"))),
            FormField(id: number.id, label: number.label, kind: .number(.init(precision: 2, unit: "m")))
        ]
        for field in changed {
            var next = template
            try next.publish(.init(title: "B", fields: [photo, field]), basedOn: template.current.id)
            var review = try WorkspaceFormTransfer(previous: record, target: next)
            #expect(review.incompatible == [number])
            review.confirm(true)
            #expect(!review.ready)
            #expect(throws: JournalIssue.needsConfirmation) { try review.change() }
        }
        var withoutPhoto = template
        try withoutPhoto.publish(.init(title: "C", fields: [number]), basedOn: template.current.id)
        #expect(try WorkspaceFormTransfer(previous: record, target: withoutPhoto).incompatible == [photo])
    }

    @Test func replayRequiresBothVersionIDsAndRejectsTransferMarkersOnOrdinaryEdits() throws {
        let (record, template) = try fixture()
        let next = try target(template)
        let tx = try transaction(record, next)
        let event = try tx.prepare(review(record, next).change(), at: now)
        let deleted = try tx.prepare(.delete(record), at: now)
        let legacy = try JSONEncoder().encode(deleted)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("\"migration\""))
        try tx.verify(ArchiveJSON.decode(WorkspaceEvent.self, from: legacy))
        func alter(_ value: WorkspaceEvent.Revision, _ proof: WorkspaceEvent.Migration?) -> WorkspaceEvent {
            WorkspaceEvent(id: event.id, profile: owner, number: event.number,
                           recorded: now, value: value, migration: proof)
        }
        for forged in [alter(event.value, nil), alter(event.value, .init(from: UUID(), to: next.current.id)),
                       alter(event.value, .init(from: template.current.id, to: UUID())),
                       alter(deleted.value, event.migration)] {
            #expect(throws: JournalIssue.stale) { try tx.verify(forged) }
        }
    }
}
