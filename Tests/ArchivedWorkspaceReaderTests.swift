import Foundation
import Testing
@testable import Worktact

private actor ArchiveReaderProbe: WorkspaceStorage {
    private let records: [JournalRecord]
    private(set) var saves = 0
    private(set) var reads = 0
    private(set) var photoOwner: UUID?
    private let wrongAnswer: Bool

    init(_ records: [JournalRecord], wrongAnswer: Bool = false) {
        self.records = records
        self.wrongAnswer = wrongAnswer
    }

    func workspace(_ owner: UUID) async throws -> WorkspaceSnapshot { throw JournalIssue.invalid }

    func workspace(_ owner: UUID, launch: WorkspaceLaunch) async throws -> WorkspaceSnapshot { throw JournalIssue.invalid }
    func journal(_ query: JournalQuery, after cursor: JournalQuery.Cursor?,
                 generation: Int) async throws -> JournalQuery.Page {
        reads += 1
        guard generation == 3 else { throw JournalIssue.stale }
        if wrongAnswer { return JournalQuery.Page(records: records, next: nil) }
        let remaining = records.filter { record in
            guard let cursor else { return true }
            let position = JournalQuery.Position(record)
            return query.order == .newest ? position < cursor.position : position > cursor.position
        }
        return try query.page(from: remaining, generation: generation, after: cursor, limit: 1, scanLimit: 1)
    }

    func photo(_ owner: UUID, id: UUID) async throws -> Data? {
        photoOwner = owner
        return Data([0xff, 0xd8, 0xff])
    }

    func saveWorkspace(_ change: WorkspaceChange, owner: UUID, generation: Int,
                       staged: [UUID: Data]) async throws -> WorkspaceSaved {
        saves += 1
        throw JournalIssue.invalid
    }
}

struct ArchivedWorkspaceReaderTests {
    private func row(_ owner: UUID, title: String, when: Double) throws -> JournalRecord {
        let time = Date(timeIntervalSince1970: when)
        let draft = JournalDraft(occurred: time, zone: "UTC", title: title)
        return try JournalRecord(id: UUID(), draft: draft, now: time, in: JournalContext(profile: owner))
    }

    @Test func readOnlyPagesAndCSVShareTheSameOwnerAndFilters() async throws {
        let owner = UUID()
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "Fixture", zone: .gmt,
                                             generation: 3, archived: true)
        let omitted = try row(owner, title: "excluded", when: 300)
        let included = try row(owner, title: "included", when: 200)
        let probe = ArchiveReaderProbe([omitted, included])
        let reader = ArchivedWorkspaceReader(snapshot: snapshot, storage: probe)
        var query = JournalQuery(profile: owner)
        query.text = "included"
        let empty = try await reader.page(query, after: nil, generation: 3)
        #expect(empty.records.isEmpty)
        let cursor = try #require(empty.next)
        let next = try await reader.page(query, after: cursor, generation: 3)
        #expect(next.records == [included])
        let csv = try await JournalCSV.export(query: query, generation: 3, gateway: reader)
        let text = String(decoding: csv, as: UTF8.self)
        #expect(text.contains("included"))
        #expect(!text.contains("excluded"))
        await #expect(throws: JournalIssue.stale) { try await reader.page(query, after: nil, generation: 2) }
        await #expect(throws: JournalIssue.archived) {
            try await reader.save(.delete(included), profile: owner, generation: 3)
        }
        #expect(await probe.saves == 0)
    }

    @Test func foreignRequestAndResponseAndBadPhotosAreRejected() async throws {
        let owner = UUID()
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "Fixture", zone: .gmt,
                                             generation: 3, archived: true)
        let other = try row(UUID(), title: "foreign", when: 300)
        let probe = ArchiveReaderProbe([other], wrongAnswer: true)
        let reader = ArchivedWorkspaceReader(snapshot: snapshot, storage: probe)
        await #expect(throws: JournalIssue.wrongProfile) {
            try await reader.page(JournalQuery(profile: other.profile), after: nil, generation: 3)
        }
        #expect(await probe.reads == 0)
        await #expect(throws: JournalIssue.invalid) {
            try await reader.page(JournalQuery(profile: owner), after: nil, generation: 3)
        }
        await #expect(throws: WorkspaceJPEGEnvelope.Failure.self) { try await reader.photo(UUID()) }
        #expect(await probe.photoOwner == owner)
        let active = try WorkspaceSnapshot(profile: UUID(), profileName: "Active", zone: .gmt, generation: 3)
        let blocked = ArchivedWorkspaceReader(snapshot: active, storage: probe)
        await #expect(throws: JournalIssue.wrongProfile) { try await blocked.photo(UUID()) }
        #expect(await probe.photoOwner == owner)
    }

    @Test func historicalFormsPreserveTheOriginalSignedValueAndFieldIdentity() async throws {
        let owner = UUID()
        let rule = FormNumberRule(precision: 2, signed: true)
        let field = FormField(label: "First", kind: .number(rule), initial: .number(try FormNumber("+0.00")))
        var draft = FormDraft(title: "Synthetic A", fields: [field])
        var template = try FormTemplate(profileID: owner, schema: draft)
        let first = template.current
        let answer = FormAnswer(fieldID: field.id, value: .number(try FormNumber("-0.00")))
        let entry = try template.makeEntry([answer], basedOn: first.id)
        let other = try template.duplicate(titled: "Synthetic B")
        draft.fields[0].label = "Second"
        try template.publish(draft, basedOn: first.id)
        let second = template.current
        draft.fields[0].label = "Third"
        try template.publish(draft, basedOn: second.id)
        template.setArchived(true)
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "Fixture", zone: .gmt, generation: 3,
                                             forms: [template, other], archived: true,
                                             formHistory: [first, other.current, template.current, second])
        let versions = try await ArchivedWorkspaceHistory.forms(for: template, in: snapshot)
        #expect(versions == [second, first])
        #expect(entry.version == versions.last)
        #expect(entry.answers == [answer])
        #expect(entry.version.schema.fields[0].label == "First")
        let table = try FormTable(versions: versions)
        let cells = try table.cells(for: entry, locale: Locale(identifier: "ru_RU"))
        #expect(cells.compactMap { $0 } == ["-0,00"])
    }

    @Test func historyRemainsCompleteAcrossManyDisplaySlices() async throws {
        let field = FormField(label: "Fixture", kind: .line)
        var draft = FormDraft(title: "Synthetic", fields: [field])
        let owner = UUID()
        var template = try FormTemplate(profileID: owner, schema: draft)
        var history = [template.current]
        for n in 2...512 {
            draft.title = "Synthetic \(n)"
            try template.publish(draft, basedOn: template.current.id)
            history.append(template.current)
        }
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "Fixture", zone: .gmt, generation: 512,
                                             forms: [template], archived: true, formHistory: history)
        let versions = try await ArchivedWorkspaceHistory.forms(for: template, in: snapshot)
        #expect(versions.count == 511)
        #expect(versions.first?.number == 511)
        #expect(versions.last?.number == 1)
        #expect(versions.enumerated().allSatisfy { $0.element.number == 511 - $0.offset })
    }

    @Test func checklistVersionsStaySeparateFromRunProgress() async throws {
        let owner = UUID()
        let item = ChecklistDraft.Item(id: UUID(), title: "First", required: true)
        var draft = ChecklistDraft(title: "Synthetic", items: [item])
        var template = try ChecklistTemplate(profile: owner, schema: draft)
        let first = template.current
        let date = Date(timeIntervalSince1970: 500)
        var run = try ChecklistRun(version: first, source: .manual(UUID()), created: date)
        try run.apply(.set(item.id, checked: true), to: run.id, revision: 0, at: date)
        try run.apply(.complete, to: run.id, revision: 1, at: date)
        draft.items[0].title = "Second"
        try template.publish(draft, basedOn: first.id)
        template.setArchived(true)
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "Fixture", zone: .gmt, generation: 3,
                                             checklists: [template], runs: [run], archived: true,
                                             checklistHistory: [first, template.current])
        let versions = try await ArchivedWorkspaceHistory.checklists(for: template, in: snapshot)
        #expect(versions == [first])
        #expect(run.version == first)
        #expect(run.version.schema.items == [item])
        #expect(run.checked == [item.id])
        #expect(run.completed)
        let stale = try ChecklistTemplate(profile: owner, schema: draft)
        await #expect(throws: JournalIssue.stale) {
            try await ArchivedWorkspaceHistory.checklists(for: stale, in: snapshot)
        }
        let foreign = try ChecklistTemplate(profile: UUID(), schema: draft)
        await #expect(throws: JournalIssue.wrongProfile) {
            try await ArchivedWorkspaceHistory.checklists(for: foreign, in: snapshot)
        }
    }
}
