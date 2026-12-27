import Foundation
import Testing
@testable import Worktact

private struct WorkspaceTestClock: WorkClock {
    let instant = Date(timeIntervalSinceReferenceDate: 500)
    func now() -> Date { instant }
}

private actor WorkspaceTestGateway: WorkspaceGateway {
    let profile: UUID
    let reply: WorkspaceSnapshot?
    private(set) var writes = [WorkspaceChange]()
    private var readBlocked: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?

    init(profile: UUID, reply: WorkspaceSnapshot? = nil) {
        self.profile = profile
        self.reply = reply
    }

    func page(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) async throws -> JournalQuery.Page {
        guard query.profile == profile else { throw JournalIssue.wrongProfile }
        if query.text == "delayed" || (query.text == "lateError" && readBlocked == nil) {
            await withCheckedContinuation { continuation in
                readBlocked = continuation
                entered?.resume()
                entered = nil
            }
            if query.text == "lateError" { throw JournalIssue.stale }
        }
        let date = Date(timeIntervalSinceReferenceDate: 100)
        let row = try JournalRecord(id: UUID(), draft: JournalDraft(occurred: date, zone: "UTC", title: query.text),
                                    now: date, in: JournalContext(profile: profile))
        return try query.page(from: [row], generation: generation, after: after, limit: 1, scanLimit: 1)
    }

    func waitForRequest() async {
        if readBlocked != nil { return }
        await withCheckedContinuation { entered = $0 }
    }

    func release() {
        readBlocked?.resume()
        readBlocked = nil
    }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
        guard profile == self.profile else { throw JournalIssue.wrongProfile }
        writes.append(change)
        guard let reply else { throw JournalIssue.stale }
        return reply
    }
}

struct WorkspaceModelTests {
    private let profile = UUID()
    private let clock = WorkspaceTestClock()
    private let locale = Locale(identifier: "en_US")

    private func snapshot(_ generation: Int) throws -> WorkspaceSnapshot {
        try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: generation)
    }

    @Test @MainActor func delayedFailureCannotHideNewerPageOrChangeAnotherProfile() async throws {
        for switching in [true, false] {
            let gateway = WorkspaceTestGateway(profile: profile)
            let model = try WorkspaceModel(snapshot: snapshot(1), gateway: gateway, clock: clock)
            model.search = "lateError"
            model.submit(locale: locale)
            let task = Task { @MainActor in await model.load() }
            await gateway.waitForRequest()
            if switching { model.selecting(UUID()) }
            else { await model.load() }
            await gateway.release()
            await task.value
            #expect(model.readFailure == nil && !model.reading)
            #expect((model.pages.page == nil) == switching)
        }
    }

    @Test @MainActor func civilFiltersSurviveProfileZoneChangesWithoutResettingUnsubmittedSearch() async throws {
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = try WorkspaceModel(snapshot: snapshot(1), gateway: gateway, clock: clock)
        let day = LocalDay(year: 2024, month: 3, day: 10)!
        let start = try WorkCalendar(timeZone: .gmt).dayInterval(on: day).start
        var filters = WorkspaceFilters(today: start)
        filters.useDates = true
        model.apply(filters, locale: locale)
        model.search = "draft"
        model.section = .forms
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        model.receive(try WorkspaceSnapshot(profile: profile, profileName: "A", zone: zone, generation: 2))
        #expect(model.pages.query.range?.seconds == 82_800)
        #expect(model.pages.query.range?.spans.first?.start == start.addingTimeInterval(5 * 3600))
        #expect(model.search == "draft" && model.section == .forms)
        #expect(model.pages.query.text.isEmpty)
    }

    @Test @MainActor func missingCivilDayCannotBeReplacedBySubmittingText() async throws {
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = try WorkspaceModel(snapshot: snapshot(1), gateway: gateway, clock: clock)
        let skipped = LocalDay(year: 2011, month: 12, day: 30)!
        let morning = try WorkCalendar(timeZone: .gmt).dayInterval(on: skipped).start
        var filters = WorkspaceFilters(today: morning.addingTimeInterval(43_200))
        filters.useDates = true
        model.apply(filters, locale: locale)
        let zone = try #require(TimeZone(identifier: "Pacific/Apia"))
        model.receive(try WorkspaceSnapshot(profile: profile, profileName: "A", zone: zone, generation: 2))
        model.search = "new"
        model.submit(locale: locale)
        await model.load()
        #expect(model.pages.page == nil && model.readFailure != nil)
        #expect(model.filters == filters && model.search == "new")
        filters.useDates = false
        model.apply(filters, locale: locale)
        #expect(model.readFailure == nil)
    }

    @Test @MainActor func latePageCannotOverwriteResultsForAnotherSearch() async throws {
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = try WorkspaceModel(snapshot: snapshot(1), gateway: gateway, clock: clock)
        model.search = "delayed"
        model.submit(locale: locale)
        let delayed = Task { @MainActor in await model.load() }
        await gateway.waitForRequest()
        model.search = "current"
        model.submit(locale: locale)
        await model.load()
        await gateway.release()
        await delayed.value
        #expect(model.pages.page?.records.first?.draft.title == "current")
        #expect(!model.reading)
        #expect(model.readFailure == nil)
    }

    @Test @MainActor func externalRefreshDoesNotReplacePresentationOrSaveThroughStaleHead() async throws {
        let old = try snapshot(2)
        let updated = try snapshot(3)
        let gateway = WorkspaceTestGateway(profile: profile, reply: updated)
        let model = WorkspaceModel(snapshot: old, gateway: gateway, clock: clock)
        model.start(.note(shift: nil), locale: locale)
        let sheet = try #require(model.sheet)
        model.receive(updated)
        #expect(model.sheet?.id == sheet.id)
        #expect(model.sheet?.snapshot == old)
        #expect(model.snapshot == updated)
        let note = JournalDraft(occurred: clock.now(), zone: "UTC", title: "A")
        let problem = await model.save(.record(id: UUID(), previous: nil, draft: note), from: sheet.snapshot)
        #expect(problem == .stale)
        let writes = await gateway.writes
        #expect(writes.isEmpty)
    }

    @Test @MainActor func saveFailureRetainsSheetAndSuccessfulCommitAdvancesGeneration() async throws {
        let old = try snapshot(3)
        let item = try JournalItem(id: UUID(), profile: profile, kind: .category, detail: .init(title: "B"))
        let change = WorkspaceChange.catalog(previous: nil, value: item)
        let updated = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 4, catalog: [item])
        let failed = WorkspaceModel(snapshot: old, gateway: WorkspaceTestGateway(profile: profile), clock: clock)
        failed.open(.item(.category, nil))
        let id = failed.sheet?.id
        let problem = await failed.save(change, from: old)
        #expect(problem == .stale)
        #expect(failed.snapshot == old)
        #expect(failed.sheet?.id == id)
        #expect(!failed.saving)
        let gateway = WorkspaceTestGateway(profile: profile, reply: updated)
        let model = WorkspaceModel(snapshot: old, gateway: gateway, clock: clock)
        let success = await model.save(change, from: old)
        #expect(success == nil)
        #expect(model.snapshot == updated)
        #expect(model.pages.generation == updated.generation)
        let duplicate = await model.save(change, from: old)
        #expect(duplicate == .stale)
        let writes = await gateway.writes
        #expect(writes == [change])
    }

    @Test @MainActor func changingProfileBlocksSavesWithoutDiscardingTheOpenDraft() async throws {
        let original = try snapshot(1)
        let gateway = WorkspaceTestGateway(profile: profile, reply: try snapshot(2))
        let model = WorkspaceModel(snapshot: original, gateway: gateway, clock: clock)
        model.start(.note(shift: nil), locale: locale)
        let editor = try #require(model.sheet)
        model.selecting(UUID())
        let input = JournalDraft(occurred: clock.now(), zone: "UTC", title: "X")
        let issue = await model.save(.record(id: UUID(), previous: nil, draft: input), from: original)
        #expect(issue == .missing)
        #expect(model.sheet?.id == editor.id)
        #expect(!model.profileActive)
        let writes = await gateway.writes
        #expect(writes.isEmpty)
        model.selecting(profile)
        #expect(model.profileActive)
        #expect(model.sheet?.snapshot == original)
    }

    @Test @MainActor func exhaustedGenerationCannotDispatchAnUnacknowledgeableWrite() async throws {
        let original = try snapshot(.max)
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = WorkspaceModel(snapshot: original, gateway: gateway, clock: clock)
        let input = JournalDraft(occurred: clock.now(), zone: "UTC", title: "X")
        let issue = await model.save(.record(id: UUID(), previous: nil, draft: input), from: original)
        #expect(issue == .stale)
        let writes = await gateway.writes
        #expect(writes.isEmpty)
    }

    @Test @MainActor func staleActionsCannotPresentAnotherProfilesOrArchivedContent() throws {
        let source = try snapshot(3)
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
        for owner in [UUID(), profile] {
            let template = try FormTemplate(profileID: owner, schema: .init(title: "A", fields: [
                FormField(label: "Item", kind: .line)
            ]))
            model.newEntry(shift: nil, form: template)
            #expect(model.sheet == nil && model.notice == .stale)
            let schema = ChecklistDraft(title: "A", items: [.init(id: UUID(), title: "B", required: false)])
            let list = try ChecklistTemplate(profile: owner, schema: schema)
            model.begin(list)
            #expect(model.sheet == nil && model.notice == .stale)
        }
    }

    @Test @MainActor func quickFormRequiresExactTemplateAndShiftInSameProfile() throws {
        let template = try FormTemplate(profileID: profile, schema: .init(title: "T", fields: [
            FormField(label: "A", kind: .line)
        ]))
        let shift = WorkspaceShift(id: UUID(), profile: profile, title: "X")
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 1,
                                           shifts: [shift], suggestedShift: shift.id, forms: [template])
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
        model.start(.form(template: template.id, shift: shift.id), locale: locale)
        guard case .record(nil, let linked, let incoming) = model.sheet?.editor else {
            Issue.record("Expected a journal form")
            return
        }
        #expect(linked == shift.id)
        #expect(incoming == template)
        let invalid = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
        invalid.start(.form(template: template.id, shift: UUID()), locale: locale)
        #expect(invalid.sheet == nil)
        #expect(invalid.notice == .missing)
    }
}
