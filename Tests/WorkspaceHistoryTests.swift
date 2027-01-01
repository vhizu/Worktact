import Foundation
import GRDB
import Testing
@testable import Worktact

private struct HistoryClock: WorkClock {
    func now() -> Date { Date(timeIntervalSinceReferenceDate: 200 * 86_400) }
}

private struct HistoryGateway: WorkspaceGateway {
    let store: LocalRepository

    func page(_ query: JournalQuery, after cursor: JournalQuery.Cursor?,
              generation: Int) async throws -> JournalQuery.Page {
        try await store.journal(query, after: cursor, generation: generation)
    }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
        try await store.saveWorkspace(change, owner: profile, generation: generation, staged: [:]).snapshot
    }
}

private extension LocalRepository {
    func insertFixtures(_ facts: [ActualShift]) throws {
        try access().write { db in
            for fact in facts { try ShiftDatabase.write(fact, in: db) }
        }
    }

    func insertRuns(_ owner: WorkProfile, template: ChecklistTemplate, values: [ChecklistRun]) throws {
        try access().write { db in
            let ledger = WorkspaceLedger(db: db)
            for run in values {
                let snapshot = try WorkspaceSnapshot(profile: owner.id, profileName: owner.name, zone: .gmt,
                                                     generation: ledger.generation(owner.id), checklists: [template])
                let tx = WorkspaceTransaction(snapshot: snapshot, head: nil, shifts: [], files: [])
                let event = try tx.prepare(.run(previous: nil, value: run), at: run.modified)
                try TrackingBudget.reserve(.module(.workspace(event)), in: db)
                try ledger.insert(event, checkedBy: tx)
            }
        }
    }
}

struct WorkspaceHistoryTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let a = WorkProfile(name: "Synthetic A", zone: "UTC")
    private let b = WorkProfile(name: "Synthetic B", zone: "UTC")
    private let locale = Locale(identifier: "en_US")
    private let clock = HistoryClock()

    private func store() async throws -> LocalRepository {
        let source = LocalRepository(root: root, clock: clock)
        let initial = try await source.open()
        let first = try await source.commit(.save(a), revision: initial.revision)
        let both = try await source.commit(.save(b), revision: first.revision)
        var prefs = both.preferences
        prefs.modules = [.workspace]
        _ = try await source.commit(.configure(prefs), revision: both.revision)
        return source
    }

    private func fact(_ owner: WorkProfile, at time: Int, id: UUID = UUID(), deadline: Int? = nil) throws -> ActualShift {
        let start = Date(timeIntervalSinceReferenceDate: Double(time))
        let phase: ActualShift.Phase
        if let deadline {
            phase = .working(start: start, deadline: Date(timeIntervalSinceReferenceDate: Double(deadline)))
        } else {
            phase = .finished(try #require(WorkInterval(start: start, end: start.addingTimeInterval(5))))
        }
        return try ActualShift(id: id, profile: owner.id, zone: owner.zone, planned: nil, source: .manual,
                               phase: phase, policy: BreakPolicy(kinds: []), now: clock.now())
    }

    private func allShifts(_ source: LocalRepository, snapshot: WorkspaceSnapshot) async throws -> [WorkspaceShift] {
        var rows = [WorkspaceShift]()
        var cursor: WorkspaceHistoryPosition?
        repeat {
            let page = try await source.shiftPage(snapshot.profile, generation: snapshot.generation, after: cursor)
            #expect(page.rows.count <= 32)
            rows.append(contentsOf: page.rows)
            cursor = page.next
            guard rows.count < 512 else { throw JournalIssue.invalidOrder }
        } while cursor != nil
        return rows
    }

    @Test @MainActor func oldShiftCanBeAttachedSearchedFilteredAndExportedAfterArchiving() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await store()
        let rows = try (0..<145).map { try fact(a, at: $0 * 10) }
        let other = try fact(b, at: 400)
        try await source.insertFixtures(rows + [other])
        let recent = try await source.workspace(a.id)
        #expect(recent.shifts.count == 32)
        let candidates = try await allShifts(source, snapshot: recent)
        #expect(candidates.map(\.id) == rows.reversed().map(\.id))
        let old = try #require(candidates.last)
        #expect(!recent.shifts.contains(old))
        let gateway = HistoryGateway(store: source)
        let model = WorkspaceModel(snapshot: recent, gateway: gateway, clock: clock)
        model.start(.journal, locale: locale)
        model.newEntry(shift: nil)
        let sheet = try #require(model.sheet)
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: clock.now())
        draft.value.title = "Synthetic search term"
        try sheet.select(old)
        draft.value.shift = old.id
        #expect(sheet.snapshot.shifts.count == 33)
        let change = try draft.change(in: sheet.snapshot)
        let failure = await model.save(change, from: sheet.snapshot)
        #expect(failure == nil)
        model.sheet = nil
        model.open(.filters)
        let filter = try #require(model.sheet)
        try filter.select(old)
        var options = WorkspaceFilters(today: clock.now())
        options.text = "search term"
        options.shiftMode = .linked
        options.shift = old.id
        model.apply(options, locale: locale)
        model.sheet = nil
        await model.load()
        #expect(model.pages.page?.records.map(\.id) == [draft.id])
        let linked = try await source.workspace(a.id, launch: .note(shift: old.id))
        #expect(linked.shifts.contains(old))
        let archived = try await source.commit(.archive(a.id, true), revision: linked.generation)
        let history = try await source.workspace(a.id)
        #expect(history.archived)
        #expect(history.generation == archived.revision)
        let archiveChoices = try await allShifts(source, snapshot: history)
        #expect(archiveChoices == candidates)
        let reader = ArchivedWorkspaceReader(snapshot: history, storage: source)
        let archive = WorkspaceModel(snapshot: history, gateway: reader, clock: clock)
        archive.start(.journal, locale: locale)
        archive.open(.filters)
        let archiveFilter = try #require(archive.sheet)
        try archiveFilter.select(old)
        archive.apply(options, locale: locale)
        archive.sheet = nil
        await archive.load()
        #expect(archive.pages.page?.records.map(\.id) == [draft.id])
        let data = try await JournalCSV.export(query: archive.pages.query, generation: history.generation, gateway: reader)
        let csv = String(decoding: data, as: UTF8.self)
        #expect(csv.contains(old.id.uuidString))
        #expect(csv.contains(draft.value.title))
        #expect(!csv.contains(other.id.uuidString))
        await #expect(throws: JournalIssue.archived) {
            try await reader.save(change, profile: a.id, generation: history.generation)
        }
    }

    @Test func equalStartTimesAndMatchingShortReferencesStayDistinctAcrossPages() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await store()
        let first = try #require(UUID(uuidString: "11223300-0000-4000-8000-000000000001"))
        let second = try #require(UUID(uuidString: "112233FF-0000-4000-8000-000000000002"))
        let one = try fact(a, at: 100, id: first)
        let two = try fact(a, at: 100, id: second)
        let common = Int(clock.now().timeIntervalSinceReferenceDate) + 3_600
        let planned = try [fact(a, at: 200, deadline: common), fact(a, at: 200, deadline: common + 3_600)]
        let more = try (0..<66).map { n in
            let text = String(format: "11223380-0000-4000-8000-%012d", n)
            return try fact(a, at: 100, id: #require(UUID(uuidString: text)))
        }
        try await source.insertFixtures([one, two] + planned + more)
        let initial = try await source.open()
        var prefs = initial.preferences
        prefs.formats.order = .yearFirst
        prefs.formats.clock = .twentyFour
        _ = try await source.commit(.configure(prefs), revision: initial.revision)
        let snapshot = try await source.workspace(a.id)
        let choices = try await allShifts(source, snapshot: snapshot)
        #expect(choices.count == 70)
        #expect(snapshot.shifts.allSatisfy { $0.title.contains("2001-01-01") })
        #expect(choices.allSatisfy { $0.title.contains("2001-01-01") && $0.title.contains("UTC") })
        #expect(Set(choices.map(\.title)).count == choices.count)
        #expect(Set(choices.map(\.id)).count == choices.count)
        let selected = try await source.shiftChoice(a.id, generation: snapshot.generation, id: first)
        #expect(selected.title.contains("#11223300"))
        #expect(selected.title.contains("2001-01-01 · 00:01:40"))
        #expect(selected.title.contains("2001-01-01 · 00:01:45"))
        #expect(choices.last == selected)
        let filtered = try await source.filterShiftPage(a.id, generation: snapshot.generation, after: nil)
        #expect(filtered.rows == snapshot.shifts)
        #expect(choices.last?.id == first)
        #expect(choices[2].id == second)
        let spans = Set(choices.prefix(2).map { $0.title.prefix(while: { $0 != "#" }) })
        #expect(spans.count == 2)
        #expect(snapshot.suggestedShift == nil)
        let page = try await source.shiftPage(a.id, generation: snapshot.generation, after: nil)
        let cursor = try #require(page.next)
        await #expect(throws: JournalIssue.stale) {
            try await source.shiftPage(b.id, generation: snapshot.generation, after: cursor)
        }
        await #expect(throws: JournalIssue.missingLink) {
            try await source.shiftChoice(b.id, generation: snapshot.generation, id: first)
        }
        let query = JournalQuery(profile: b.id, shift: .linked(first))
        await #expect(throws: JournalIssue.missingLink) {
            try await source.journal(query, after: nil, generation: snapshot.generation)
        }
    }

    @Test func disablingWorkspaceRevokesAllHistoryReads() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await store()
        let row = try fact(a, at: 100)
        try await source.insertFixtures([row])
        let previous = try await source.open()
        var prefs = previous.preferences
        prefs.modules.remove(.workspace)
        let state = try await source.commit(.configure(prefs), revision: previous.revision)
        await #expect(throws: TrackingIssue.disabled) {
            try await source.shiftPage(a.id, generation: state.revision, after: nil)
        }
        await #expect(throws: TrackingIssue.disabled) {
            try await source.shiftChoice(a.id, generation: state.revision, id: row.id)
        }
        await #expect(throws: TrackingIssue.disabled) {
            try await source.runPage(a.id, generation: state.revision, group: .all, after: nil)
        }
    }

    @Test @MainActor func refreshKeepsPinnedScopeAndOpenDraftButRejectsAStaleWrite() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await store()
        try await source.insertFixtures((0..<40).map { try fact(a, at: $0 * 10) })
        let original = try await source.workspace(a.id)
        let model = WorkspaceModel(snapshot: original, gateway: HistoryGateway(store: source), clock: clock)
        let choices = try await allShifts(source, snapshot: original)
        let old = try #require(choices.last)
        model.open(.filters)
        let filter = try #require(model.sheet)
        try filter.select(old)
        var options = WorkspaceFilters(today: clock.now())
        options.shiftMode = .linked
        options.shift = old.id
        model.apply(options, locale: locale)
        model.sheet = nil
        model.newEntry(shift: nil)
        let sheet = try #require(model.sheet)
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: clock.now())
        draft.value.title = "Keep me"
        try sheet.select(old)
        draft.value.shift = old.id
        let saved = try await source.open()
        var renamed = try #require(saved.profiles.first(where: { $0.id == b.id }))
        renamed.name = "Revised"
        let state = try await source.commit(.save(renamed), revision: original.generation)
        let refreshed = try await source.workspace(a.id)
        model.receive(refreshed)
        #expect(model.sheet?.id == sheet.id)
        #expect(sheet.snapshot.shifts.contains(old))
        #expect(model.pages.query.shift == .linked(old.id))
        #expect(model.readFailure == nil)
        #expect(model.pages.generation == state.revision)
        let change = try draft.change(in: sheet.snapshot)
        let result = await model.save(change, from: sheet.snapshot)
        #expect(result == .stale)
        #expect(draft.value.title == "Keep me")
        #expect(draft.value.shift == old.id)
        let foreign = WorkspaceShift(id: UUID(), profile: b.id, title: "Foreign")
        #expect(throws: JournalIssue.wrongProfile) { try sheet.select(foreign) }
        #expect(sheet.snapshot.shifts.contains(old))
        await #expect(throws: JournalIssue.stale) {
            try await source.shiftPage(a.id, generation: original.generation, after: nil)
        }
    }

    @Test func skippingAfterARequestBlocksNewPromptedRunsButPreservesEarlierOnesAcrossRestore() async throws {
        let copy = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: copy)
        }
        let source = try await store()
        let state = try await source.open()
        var prefs = state.preferences
        prefs.modules.insert(.schedule)
        let ready = try await source.commit(.configure(prefs), revision: state.revision)
        let editor = try await source.editor(for: a.id)
        let span = try #require(WorkInterval(start: clock.now(), end: clock.now().addingTimeInterval(3600)))
        let extra = PlanChange(id: OccurrenceKey(profile: a.id, origin: .extra(UUID())),
                               reason: "Test", operation: .extra("Sample", 2, span))
        let planned = try await source.perform(TrackingCommand(policy: editor.policy, operation: .exception(extra)),
                                               revision: ready.revision)
        let policy = try #require(planned.snapshot.policies[a.id])
        let plan = try #require(planned.snapshot.periods.first)
        let start = TrackingCommand(policy: policy, operation: .start(plan: plan, at: nil, until: nil))
        let active = try await source.perform(start, revision: planned.state.revision)
        let fact = try #require(active.snapshot.shifts.first)
        var generation = active.state.revision
        var runs = [ChecklistRun]()
        for title in ["Earlier", "Pending"] {
            let item = ChecklistDraft.Item(id: UUID(), title: "Item", required: false)
            let list = try ChecklistTemplate(profile: a.id, schema: .init(title: title, items: [item]))
            generation = try await source.saveWorkspace(.checklist(previous: nil, value: list), owner: a.id,
                                                        generation: generation, staged: [:]).state.revision
            runs.append(try ChecklistRun(version: list.current, source: .prompted(fact.id), created: clock.now()))
        }
        let saved = try await source.saveWorkspace(.run(previous: nil, value: runs[0]), owner: a.id,
                                                   generation: generation, staged: [:])
        let current = try #require(active.snapshot.policies[a.id])
        let skip = TrackingCommand(policy: current, operation: .edit(ShiftTarget(fact), .skip))
        _ = try await source.perform(skip, revision: saved.state.revision)
        let target = LocalRepository(root: copy, clock: clock)
        _ = try await target.open()
        let data = try await source.export()
        _ = try await target.restore(data, revision: 0)
        for store in [source, target] {
            let page = try await store.workspace(a.id, launch: .run(runs[1].id))
            #expect(page.shifts.first { $0.id == fact.id }?.skipped == true)
            #expect(page.runs == [runs[0]])
            await #expect(throws: JournalIssue.missingLink) {
                try await store.saveWorkspace(.run(previous: nil, value: runs[1]), owner: a.id,
                                              generation: page.generation, staged: [:])
            }
            var completed = runs[0]
            try completed.apply(.complete, to: completed.id, revision: completed.revision, at: clock.now())
            let result = try await store.saveWorkspace(.run(previous: runs[0], value: completed), owner: a.id,
                                                       generation: page.generation, staged: [:])
            #expect(result.snapshot.runs == [completed])
            _ = try await store.export()
        }
    }

    @Test @MainActor func completedRunsOlderThanNinetyDaysStayBrowsableAndEditableWithTheirOriginalVersion() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let source = try await store()
        let start = try await source.workspace(a.id)
        let first = ChecklistDraft.Item(id: UUID(), title: "Original", required: false)
        let list = try ChecklistTemplate(profile: a.id, schema: .init(title: "Synthetic", items: [first]))
        _ = try await source.saveWorkspace(.checklist(previous: nil, value: list), owner: a.id,
                                           generation: start.generation, staged: [:])
        let date = Date(timeIntervalSinceReferenceDate: 0)
        let runs = try (0..<76).map { n in
            var run = try ChecklistRun(version: list.current, source: .manual(UUID()), created: date)
            if n % 10 != 0 { try run.apply(.complete, to: run.id, revision: 0, at: date) }
            return run
        }
        try await source.insertRuns(a, template: list, values: runs)
        var revised = list
        var updated = list.current.schema
        updated.items[0].title = "Updated"
        try revised.publish(updated, basedOn: list.current.id)
        let before = try await source.workspace(a.id)
        let revision = try await source.saveWorkspace(.checklist(previous: list, value: revised), owner: a.id,
                                                      generation: before.generation, staged: [:])
        let snapshot = revision.snapshot
        #expect(snapshot.runs.count == 32)
        var oldest: WorkspaceHistoryPage<ChecklistRun>?
        for group in [WorkspaceRunGroup.all, .active, .completed] {
            var cursor: WorkspaceHistoryPosition?
            var found = [ChecklistKey]()
            repeat {
                let page = try await source.runPage(a.id, generation: snapshot.generation, group: group, after: cursor)
                #expect(page.rows.count <= 32)
                found.append(contentsOf: page.rows.map(\.id))
                cursor = page.next
                if group == .completed { oldest = page }
                guard found.count < 256 else { throw JournalIssue.invalidOrder }
            } while cursor != nil
            let expected = runs.filter { group == .all || $0.completed == (group == .completed) }
                .map(\.id).sorted { $0.storageKey > $1.storageKey }
            #expect(found == expected)
        }
        let last = try #require(oldest)
        let prior = try #require(last.rows.last)
        #expect(!snapshot.runs.contains(prior))
        let launched = try await source.workspace(a.id, launch: .run(prior.id))
        #expect(launched.runs.contains(prior))
        let page = try await source.runPage(a.id, generation: snapshot.generation, group: .all, after: nil)
        let cursor = try #require(page.next)
        await #expect(throws: JournalIssue.stale) {
            try await source.runPage(a.id, generation: snapshot.generation, group: .completed, after: cursor)
        }
        let model = WorkspaceModel(snapshot: snapshot, gateway: HistoryGateway(store: source), clock: clock)
        model.openRun(prior, from: last)
        let presentation = try #require(model.sheet)
        #expect(presentation.snapshot.runs.contains(prior))
        #expect(prior.version.schema.items == [first])
        var reopened = prior
        try reopened.apply(.reopen, to: prior.id, revision: prior.revision, at: clock.now())
        let issue = await model.save(.run(previous: prior, value: reopened), from: presentation.snapshot)
        #expect(issue == nil)
        let active = try await source.runPage(a.id, generation: model.snapshot.generation, group: .active, after: nil)
        #expect(active.rows.contains(reopened))
        let archived = try await source.commit(.archive(a.id, true), revision: model.snapshot.generation)
        let copy = try await source.workspace(a.id)
        #expect(copy.archived && copy.runs.count == 32)
        let history = try await source.runPage(a.id, generation: archived.revision, group: .active, after: nil)
        #expect(history.rows.contains(reopened))
    }
}
