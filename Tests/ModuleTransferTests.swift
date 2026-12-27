import Foundation
import GRDB
import Testing
@testable import Worktact

private extension LocalRepository {
    func transferHistory(_ owner: UUID) throws -> [WorkspaceEvent] {
        try access().read { db in
            try WorkspaceLedger(db: db).history(profile: owner, after: 0, limit: 32)
        }
    }
}

struct ModuleTransferTests {
    private struct Fixed: WorkClock {
        func now() -> Date { Date(timeIntervalSinceReferenceDate: 900) }
    }

    private struct Reader: WorkspaceGateway {
        let store: LocalRepository
        func page(_ query: JournalQuery, after cursor: JournalQuery.Cursor?,
                  generation: Int) async throws -> JournalQuery.Page {
            try await store.journal(query, after: cursor, generation: generation)
        }

        func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
            throw JournalIssue.archived
        }
    }

    @Test func transferIsAtomicRetainsBothRevisionsAndSurvivesRestoreAndCSV() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let other = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: other)
        }
        let store = LocalRepository(root: root, clock: Fixed())
        let owner = WorkProfile(name: "Synthetic", zone: "UTC")
        let initial = try await store.open()
        let saved = try await store.commit(.save(owner), revision: initial.revision)
        var settings = saved.preferences
        settings.modules = [.workspace]
        let configured = try await store.commit(.configure(settings), revision: saved.revision)
        let field = FormField(label: "X", kind: .number(.init(precision: 2)), required: true)
        let original = try FormTemplate(profileID: owner.id, schema: .init(title: "A", fields: [field]))
        let published = try await store.saveWorkspace(.form(previous: nil, value: original),
            owner: owner.id, generation: configured.revision, staged: [:])
        let query = JournalQuery(profile: owner.id, locale: Locale(identifier: "ru_RU"))
        let recordID = UUID()
        func insert(_ id: UUID, _ value: String, _ generation: Int) async throws -> WorkspaceSaved {
            let answer = try FormAnswer(fieldID: field.id, value: .number(FormNumber(value)))
            let entry = try original.makeEntry([answer], basedOn: original.current.id)
            let draft = JournalDraft(occurred: Fixed().now(), zone: "UTC", form: entry)
            return try await store.saveWorkspace(.record(id: id, previous: nil, draft: draft),
                owner: owner.id, generation: generation, staged: [:])
        }
        let first = try await insert(recordID, "1,20", published.snapshot.generation)
        let second = try await insert(UUID(), "0", first.snapshot.generation)
        var target = original
        var schema = original.current.schema
        schema.fields[0].label = "Y"
        try target.publish(schema, basedOn: original.current.id)
        let revised = try await store.saveWorkspace(.form(previous: original, value: target),
            owner: owner.id, generation: second.snapshot.generation, staged: [:])
        let generation = revised.snapshot.generation
        let before = try await store.journal(query, after: nil, generation: generation)
        let record = try #require(before.records.first { $0.id == recordID })
        let previous = try #require(record.draft.form)
        var review = try WorkspaceFormTransfer(previous: record, target: target)
        review.confirm(true)
        let transfer = try review.change()
        let expected = try previous.migrating(to: target, confirmedVersion: target.current.id)
        var draft = record.draft
        draft.form = expected
        let ordinary = WorkspaceChange.record(id: recordID, previous: record, draft: draft)
        await #expect(throws: JournalIssue.stale) {
            try await store.saveWorkspace(ordinary, owner: owner.id, generation: generation, staged: [:])
        }
        let tampered = try expected.editing(field.id, to: .number(FormNumber("0")))
        let forged = WorkspaceChange.migrate(previous: record, confirmedVersion: target.current.id, entry: tampered)
        await #expect(throws: JournalIssue.stale) {
            try await store.saveWorkspace(forged, owner: owner.id, generation: generation, staged: [:])
        }
        let still = try await store.journal(query, after: nil, generation: generation)
        #expect(still == before)
        let moved = try await store.saveWorkspace(transfer, owner: owner.id, generation: generation, staged: [:])
        await #expect(throws: JournalIssue.stale) {
            try await store.saveWorkspace(transfer, owner: owner.id, generation: moved.snapshot.generation, staged: [:])
        }
        let events = try await store.transferHistory(owner.id)
        try #require(events.count == 5)
        #expect(events[1].value == .record(record))
        #expect(events.dropLast().allSatisfy { $0.migration == nil })
        #expect(events.last?.migration == .init(from: previous.version.id, to: target.current.id))
        let backup = try await store.export()
        let destination = LocalRepository(root: other, clock: Fixed())
        _ = try await destination.open()
        let report = try await destination.report(backup)
        #expect(report.tracking.workspaceRevisions == 5)
        let recovered = try await destination.restore(backup, revision: 0)
        let repeated = try await destination.restore(backup, revision: recovered.revision)
        #expect(recovered == repeated)
        let restart = LocalRepository(root: other, clock: Fixed())
        let opened = try await restart.open()
        let history = try await restart.transferHistory(owner.id)
        #expect(history == events)
        let after = try await restart.journal(query, after: nil, generation: opened.revision)
        #expect(after.records.count == 2)
        let latest = try #require(after.records.first { $0.id == recordID })
        #expect(latest.revision == 2 && latest.draft.form == expected)
        let untouched = try #require(after.records.first { $0.id != recordID })
        #expect(untouched.draft.form?.version == original.current && untouched.revision == 1)
        let exported = try await JournalCSV.export(query: query, generation: opened.revision, gateway: Reader(store: restart))
        let csv = String(decoding: exported, as: UTF8.self)
        #expect(csv.contains("A v1 · X") && csv.contains("A v2 · Y"))
        #expect(csv.contains("\"1,20\"") && csv.contains("\"0\""))
        #expect(csv.contains(previous.id.uuidString) && csv.contains(target.current.id.uuidString))

        // The profile can be archived after the transfer was committed.
        let frozen = try await restart.commit(.archive(owner.id, true), revision: opened.revision)
        let frozenBackup = try await restart.export()
        let restored = try await store.restore(frozenBackup, revision: moved.state.revision)
        #expect(restored.profiles.first?.archived == true && frozen.profiles.first?.archived == true)
        let reopened = LocalRepository(root: root, clock: Fixed())
        let frozenState = try await reopened.open()
        #expect(frozenState.profiles.first?.archived == true)
        let replayed = try await reopened.transferHistory(owner.id)
        #expect(replayed == events)
        var next = try WorkspaceFormTransfer(previous: untouched, target: target)
        next.confirm(true)
        let remaining = try next.change()
        await #expect(throws: TrackingIssue.inactiveProfile) {
            try await reopened.saveWorkspace(remaining, owner: owner.id, generation: frozenState.revision, staged: [:])
        }
        let reactivated = try await reopened.commit(.archive(owner.id, false), revision: frozenState.revision)
        let finalPage = try await reopened.journal(query, after: nil, generation: reactivated.revision)
        #expect(finalPage.records == after.records)
    }
}
