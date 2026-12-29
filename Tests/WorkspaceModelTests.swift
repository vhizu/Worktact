import Foundation
import Testing
@testable import Worktact

private struct WorkspaceTestClock: WorkClock {
    let instant = Date(timeIntervalSinceReferenceDate: 500)
    func now() -> Date { instant }
}

private actor WorkspaceTestGateway: WorkspaceGateway, WorkspaceDraftReading {
    let profile: UUID
    let reply: WorkspaceSnapshot?
    private let review: WorkspaceDraftReview?
    private let pauseReview: Bool
    private var busyOnce = false
    private(set) var writeGenerations = [Int]()
    private(set) var writes = [WorkspaceChange]()
    private var readBlocked: CheckedContinuation<Void, Never>?
    private var entered: CheckedContinuation<Void, Never>?

    init(profile: UUID, reply: WorkspaceSnapshot? = nil, review: WorkspaceDraftReview? = nil,
         pauseReview: Bool = false) {
        self.profile = profile
        self.reply = reply
        self.review = review
        self.pauseReview = pauseReview
    }

    func reviewDraft(_ owner: UUID, launch: WorkspaceLaunch, record: UUID?) async throws -> WorkspaceDraftReview {
        guard owner == profile, let review else { throw JournalIssue.stale }
        if pauseReview {
            await withCheckedContinuation { continuation in
                readBlocked = continuation
                entered?.resume()
                entered = nil
            }
        }
        return review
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

    func blockNextWrite() { busyOnce = true }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
        guard profile == self.profile else { throw JournalIssue.wrongProfile }
        if busyOnce { busyOnce = false; throw WorkspaceProblem.busy }
        writeGenerations.append(generation)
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

    @Test @MainActor func exportRetryCannotAdoptAStaleFileOrReuseApproval() async throws {
        let model = try WorkspaceModel(snapshot: snapshot(1), gateway: WorkspaceTestGateway(profile: profile), clock: clock)
        let read = WorkspaceRead(generation: 1, retry: UUID(), profile: profile, store: UUID())
        model.beginExport(read)
        #expect(model.journalExport == nil)
        model.search = "Sample"
        model.submit(locale: locale)
        await model.load()
        model.beginExport(read)
        let first = try #require(model.preparingExport)
        #expect(!model.approveExport(first, source: read))
        model.cancelExport(.preparing(first))
        model.beginExport(read)
        let second = try #require(model.preparingExport)
        #expect(first != second)
        model.cancelExport(.preparing(first))
        #expect(!model.reviewExport(first, source: read))
        #expect(model.reviewExport(second, source: read))
        model.cancelExport(.reviewing(second))
        model.beginExport(read)
        let third = try #require(model.preparingExport)
        #expect(model.reviewExport(third, source: read))
        model.cancelExport(.reviewing(second))
        #expect(!model.approveExport(second, source: read))
        #expect(model.approveExport(third, source: read))
        #expect(!model.approveExport(third, source: read))
        #expect(model.journalExport == nil)
    }

    @Test @MainActor func journalChangesRevokePreparationAndConfirmationEvenAfterReturning() async throws {
        for archived in [false, true] {
            let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                               generation: 1, archived: archived)
            let model = WorkspaceModel(snapshot: source, gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            for reviewing in [false, true] {
                for change in 0..<7 {
                    let read = WorkspaceRead(generation: model.snapshot.generation, retry: UUID(),
                                             profile: profile, store: UUID())
                    model.search = "Sample"
                    model.submit(locale: locale)
                    await model.load()
                    model.beginExport(read)
                    let id = try #require(model.preparingExport)
                    if reviewing { #expect(model.reviewExport(id, source: read)) }
                    switch change {
                    case 0:
                        model.selecting(UUID())
                        model.selecting(profile)
                    case 1:
                        model.section = .forms
                        model.section = .journal
                    case 2:
                        model.search = "Other"
                        model.search = "Sample"
                    case 3:
                        model.open(.filters)
                        #expect(model.sheet != nil)
                        model.sheet = nil
                    case 4: model.retry()
                    case 5: model.submit(locale: locale)
                    default:
                        let replacement = try WorkspaceSnapshot(profile: profile, profileName: "B", zone: .gmt,
                                                                generation: model.snapshot.generation + 1, archived: archived)
                        model.receive(replacement)
                    }
                    await model.load()
                    let updated = WorkspaceRead(generation: model.snapshot.generation, retry: UUID(),
                                                profile: profile, store: read.store)
                    #expect(model.canExportJournal(updated))
                    #expect(model.journalExport == nil)
                    #expect(!model.reviewExport(id, source: read))
                    #expect(!model.approveExport(id, source: read))
                }
            }
        }
    }

    @Test @MainActor func staleJournalConfirmationCannotOutliveARefreshOrStoreReplacement() async throws {
        for archived in [false, true] {
            let snapshot = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                                 generation: 4, archived: archived)
            let model = WorkspaceModel(snapshot: snapshot, gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            model.search = "Sample"
            model.submit(locale: locale)
            await model.load()
            let read = WorkspaceRead(generation: 4, retry: UUID(), profile: profile, store: UUID())
            #expect(read.current(revision: 4, store: read.store, retry: read.retry, failed: false) == read)
            let interrupted: [WorkspaceRead?] = [
                read.current(revision: 5, store: read.store, retry: read.retry, failed: false),
                read.current(revision: 4, store: read.store, retry: read.retry, failed: true),
                read.current(revision: 4, store: read.store, retry: UUID(), failed: false),
                read.current(revision: 4, store: UUID(), retry: read.retry, failed: false)
            ]
            for next in interrupted {
                #expect(next == nil)
                #expect(!model.canExportJournal(next))
                model.beginExport(next)
                #expect(model.journalExport == nil)
            }
            let refreshed = WorkspaceRead(generation: 4, retry: UUID(), profile: profile, store: read.store)
            let replaced = WorkspaceRead(generation: 4, retry: read.retry, profile: profile, store: UUID())
            let other = WorkspaceRead(generation: 4, retry: read.retry, profile: UUID(), store: read.store)
            #expect(!model.canExportJournal(other))
            for next in interrupted + [refreshed, replaced, other] {
                for preparing in [false, true] {
                    model.beginExport(read)
                    let id = try #require(model.preparingExport)
                    if preparing {
                        #expect(!model.reviewExport(id, source: next))
                    } else {
                        #expect(model.reviewExport(id, source: read))
                        #expect(!model.approveExport(id, source: next))
                    }
                    #expect(model.journalExport == nil)
                    model.beginExport(read)
                    let retry = try #require(model.preparingExport)
                    if !preparing { #expect(model.reviewExport(retry, source: read)) }
                    model.refreshExport(next)
                    #expect(model.journalExport == nil)
                    #expect(!model.approveExport(retry, source: read))
                    #expect(!model.approveExport(id, source: read))
                }
            }
            model.beginExport(refreshed)
            let id = try #require(model.preparingExport)
            #expect(model.reviewExport(id, source: refreshed))
            #expect(model.approveExport(id, source: refreshed))
        }
    }

    @Test @MainActor func filterDraftSurvivesUnrelatedChangesInActiveAndArchivedProfiles() async throws {
        let category = try JournalItem(id: UUID(), profile: profile, kind: .category, detail: .init(title: "Group"))
        let item = try JournalItem(id: UUID(), profile: profile, kind: .object, detail: .init(title: "Room"))
        let form = try FormTemplate(profileID: profile, schema: .init(title: "A", fields: [.init(label: "Field", kind: .line)]))
        let gateway = WorkspaceTestGateway(profile: profile)
        for archived in [false, true] {
            func page(_ generation: Int) throws -> WorkspaceSnapshot {
                try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: generation,
                                      catalog: [category, item], forms: [form], archived: archived)
            }
            let model = try WorkspaceModel(snapshot: page(12), gateway: gateway, clock: clock)
            model.open(.filters)
            let sheet = try #require(model.sheet)
            var draft = model.filters
            draft.text = "q20"
            draft.category = category.id
            draft.objectMode = .selected
            draft.object = item.id
            draft.template = form.id
            draft.useDates = true
            model.receive(try page(13))
            let issue = await model.apply(draft, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            #expect(issue == nil && model.filters == draft && model.pages.generation == 13)
            #expect(model.pages.query.text == draft.text && model.pages.query.template == form.id)
            #expect(model.pages.query.category == category.id && model.pages.query.object == .linked(item.id))
            #expect(model.pages.query.range != nil && sheet.snapshot.generation == 12)
        }
        let writes = await gateway.writes
        #expect(writes.isEmpty)
    }

    @Test @MainActor func changedFilterConditionBlocksOnlyThatDraftAndAllowsReset() async throws {
        let category = try JournalItem(id: UUID(), profile: profile, kind: .category, detail: .init(title: "Group"))
        let object = try JournalItem(id: UUID(), profile: profile, kind: .object, detail: .init(title: "Room"))
        let form = try FormTemplate(profileID: profile, schema: .init(title: "A", fields: [.init(label: "Field", kind: .line)]))
        let original = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 1,
                                             catalog: [category, object], forms: [form])
        for problem in ["zone", "category", "object", "form", "owner", "archived"] {
            let model = WorkspaceModel(snapshot: original, gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            model.search = "previous"
            model.submit(locale: locale)
            model.open(.filters)
            let sheet = try #require(model.sheet)
            var draft = model.filters
            draft.text = "new"
            draft.useDates = true
            draft.category = category.id
            draft.template = form.id
            draft.objectMode = .selected
            draft.object = object.id
            var revised = form
            if problem == "form" { revised.setArchived(true) }
            let changed = try [category, object].map { item in
                if item.kind == .category && problem == "category" || item.kind == .object && problem == "object" {
                    return try item.updating(.init(title: "Revised"), archived: false, expected: item.revision)
                }
                return item
            }
            let zone = problem == "zone" ? try #require(TimeZone(identifier: "America/New_York")) : .gmt
            model.receive(try WorkspaceSnapshot(profile: profile, profileName: "A", zone: zone, generation: 2,
                                               catalog: changed, forms: [revised], archived: problem == "archived"))
            if problem == "owner" { model.selecting(UUID()) }
            let issue = await model.apply(draft, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            #expect(issue != nil && model.sheet === sheet && model.pages.query.text == "previous")
            let reset = WorkspaceFilters(today: clock.now())
            let result = await model.apply(reset, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            if problem == "owner" || problem == "archived" {
                #expect(result != nil && model.pages.query.text == "previous")
            } else {
                #expect(result == nil && model.filters == reset && model.pages.query.text.isEmpty)
            }
        }
    }

    @Test @MainActor func refreshShiftHistoryOnlyAfterExplicitSelectionPreservesFrozenRecord() async throws {
        let row = WorkspaceShift(id: UUID(), profile: profile, title: "Linked", skipped: true)
        let first = try snapshot(4)
        let draft = JournalDraft(occurred: clock.now(), zone: "UTC", shift: row.id, title: "Original")
        let record = try JournalRecord(id: UUID(), draft: draft, now: clock.now(),
                                       in: JournalContext(profile: profile, shifts: [row.id]))
        let newer = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                          generation: 5, shifts: [row])
        let review = WorkspaceDraftReview(snapshot: newer, head: record)
        let gateway = WorkspaceTestGateway(profile: profile, review: review)
        let model = WorkspaceModel(snapshot: first, gateway: gateway, clock: clock)
        model.open(.record(record, shift: row.id, form: nil))
        let sheet = try #require(model.sheet)
        await sheet.resolveChoice(row.id, generation: 4) { _, _, _ in throw JournalIssue.stale }
        #expect(sheet.staleChoice && sheet.unavailableChoice == row.id)
        var edited = draft
        edited.title = "Local draft"
        let change = WorkspaceChange.record(id: record.id, previous: record, draft: edited)
        #expect(throws: JournalIssue.stale) { try sheet.check(change, against: review) }
        let offer = try await model.reviewShifts(in: sheet, selection: row.id)
        #expect(offer.linked == row && offer.generation == 5 && sheet.snapshot == first)
        let replay = try await model.reviewShifts(in: sheet, selection: row.id)
        #expect(throws: JournalIssue.stale) {
            try model.acceptShift(row, page: nil, review: offer, in: sheet, selection: row.id)
        }
        for generation in [3, 4, 6] {
            let page = WorkspaceHistoryPage(profile: profile, generation: generation, rows: [row], next: nil)
            #expect(throws: JournalIssue.stale) {
                try model.acceptShift(row, page: page, review: replay, in: sheet, selection: row.id)
            }
        }
        #expect(throws: JournalIssue.stale) {
            try model.acceptShift(row, page: nil, review: replay, in: sheet, selection: nil)
        }
        #expect(sheet.snapshot == first && sheet.staleChoice)
        try model.acceptShift(row, page: nil, review: replay, in: sheet, selection: row.id)
        #expect(sheet.snapshot.generation == 4 && sheet.snapshot.shifts == [row])
        #expect(sheet.unavailableChoice == nil && !sheet.staleChoice && model.sheet === sheet)
        try sheet.check(change, against: review)
        #expect(throws: JournalIssue.stale) {
            try model.acceptShift(row, page: nil, review: replay, in: sheet, selection: row.id)
        }
        let writes = await gateway.writes
        #expect(writes.isEmpty && model.snapshot == first)
    }

    @Test @MainActor func refreshedShiftPageCannotLeakBetweenEditorsOrChangeAnUnrelatedProfile() async throws {
        let first = try snapshot(4)
        let current = try snapshot(5)
        let row = WorkspaceShift(id: UUID(), profile: profile, title: "Target")
        let page = WorkspaceHistoryPage(profile: profile, generation: 5, rows: [row], next: nil)
        let scope = WorkspaceDraftReview(snapshot: current, head: nil)
        for situation in ["valid", "skipped", "page", "owner", "selection", "editor", "advance", "profile"] {
            let gateway = WorkspaceTestGateway(profile: profile, review: scope)
            let model = WorkspaceModel(snapshot: first, gateway: gateway, clock: clock)
            model.newEntry(shift: nil)
            let editor = try #require(model.sheet)
            let offer = try await model.reviewShifts(in: editor, selection: nil)
            var choice = row
            var source = page
            var link: UUID?
            switch situation {
            case "valid":
                try model.acceptShift(row, page: page, review: offer, in: editor, selection: nil)
                #expect(editor.snapshot.shifts == [row] && editor.snapshot.generation == 4)
                continue
            case "skipped": choice.skipped = true
            case "owner": choice = WorkspaceShift(id: row.id, profile: UUID(), title: "Other")
            case "page": source = WorkspaceHistoryPage(profile: UUID(), generation: 5, rows: [row], next: nil)
            case "selection": link = UUID()
            case "editor": model.sheet = nil; model.newEntry(shift: nil)
            case "advance": model.receive(try snapshot(6))
            default: model.selecting(UUID()); model.selecting(profile)
            }
            if choice != row { source = WorkspaceHistoryPage(profile: profile, generation: 5, rows: [choice], next: nil) }
            #expect(throws: JournalIssue.self) {
                try model.acceptShift(choice, page: source, review: offer, in: editor, selection: link)
            }
            #expect(editor.snapshot == first)
            let writes = await gateway.writes
            #expect(writes.isEmpty)
        }
    }

    @Test @MainActor func historyLookupFailureIsScopedAndRetryCannotChangeTheDraft() async throws {
        let source = try snapshot(9)
        let gateway = WorkspaceTestGateway(profile: profile)
        let model = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
        model.open(.filters)
        let sheet = try #require(model.sheet)
        let row = WorkspaceShift(id: UUID(), profile: profile, title: "History", skipped: true)
        await sheet.resolveChoice(row.id, generation: 9) { owner, generation, id in
            #expect(owner == profile && generation == 9 && id == row.id)
            throw JournalIssue.stale
        }
        #expect(sheet.unavailableChoice == row.id && sheet.snapshot == source)
        await sheet.resolveChoice(nil, generation: 9) { _, _, _ in
            Issue.record("An unlinked selection needs no read")
            return row
        }
        #expect(sheet.unavailableChoice == nil)
        for invalid in [WorkspaceShift(id: UUID(), profile: profile, title: "Other"),
                        WorkspaceShift(id: row.id, profile: UUID(), title: "Other")] {
            await sheet.resolveChoice(row.id, generation: 9) { _, _, _ in invalid }
            #expect(sheet.unavailableChoice == row.id && sheet.snapshot == source)
        }
        await sheet.resolveChoice(row.id, generation: 9) { _, _, _ in row }
        #expect(sheet.unavailableChoice == nil && sheet.snapshot.shifts.last == row)
        let retry = WorkspaceShift(id: UUID(), profile: profile, title: "Later")
        let before = sheet.snapshot
        await sheet.resolveChoice(retry.id, generation: 9) { _, _, _ in
            await sheet.resolveChoice(nil, generation: 9) { _, _, _ in row }
            return retry
        }
        #expect(sheet.snapshot == before && sheet.unavailableChoice == nil)
        await sheet.resolveChoice(retry.id, generation: 9) { _, _, _ in
            try sheet.select(row)
            throw JournalIssue.missingLink
        }
        #expect(sheet.snapshot == before && sheet.unavailableChoice == nil)
        let next = try snapshot(10)
        await sheet.resolveChoice(retry.id, generation: 9) { _, _, _ in
            model.receive(next)
            return retry
        }
        let stalePage = WorkspaceHistoryPage(profile: profile, generation: 9, rows: [retry], next: nil)
        #expect(throws: JournalIssue.stale) { try sheet.select(retry, from: stalePage) }
        #expect(sheet.snapshot == before && sheet.unavailableChoice == nil)
        let page = WorkspaceHistoryPage(profile: profile, generation: 10, rows: [retry], next: nil)
        try sheet.select(retry, from: page)
        #expect(sheet.snapshot.shifts.last == retry && sheet.snapshot.generation == 9)
        #expect(model.sheet === sheet && model.filters.shift == nil)
        let writes = await gateway.writes
        #expect(writes.isEmpty)
    }

    @Test @MainActor func reselectingAChangedShiftRefreshesOnlyTheExplicitFilterChoice() async throws {
        let original = WorkspaceShift(id: UUID(), profile: profile, title: "08:00 – 17:00")
        let updated = WorkspaceShift(id: original.id, profile: profile, title: "08:00 – 18:00")
        let other = WorkspaceShift(id: UUID(), profile: profile, title: "Earlier")
        let gateway = WorkspaceTestGateway(profile: profile)
        for archived in [false, true] {
            func source(_ generation: Int, _ row: WorkspaceShift) throws -> WorkspaceSnapshot {
                try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: generation,
                                      shifts: [row], suggestedShift: row.id, archived: archived)
            }
            let model = try WorkspaceModel(snapshot: source(12, original), gateway: gateway, clock: clock)
            model.open(.filters)
            let sheet = try #require(model.sheet)
            var draft = model.filters
            draft.text = "q20"
            draft.shiftMode = .linked
            draft.shift = original.id
            model.receive(try source(13, updated))
            try sheet.loadMissingChoice(updated, generation: 13)
            let before = await model.apply(draft, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            #expect(before == .stale && sheet.snapshot.shifts == [original])
            let stale = WorkspaceHistoryPage(profile: profile, generation: 12, rows: [updated], next: nil)
            #expect(throws: JournalIssue.stale) { try sheet.select(updated, from: stale) }
            let fresh = WorkspaceHistoryPage(profile: profile, generation: 13, rows: [updated, other], next: nil)
            #expect(throws: JournalIssue.stale) { try sheet.select(original, from: fresh) }
            try sheet.select(updated, from: fresh)
            #expect(sheet.snapshot.shifts == [updated] && sheet.snapshot.generation == 12)
            #expect(sheet.snapshot.suggestedShift == original.id)
            try sheet.select(other, from: fresh)
            #expect(sheet.snapshot.shifts == [updated, other])
            let result = await model.apply(draft, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            #expect(result == nil && model.pages.query.shift == .linked(updated.id))
            #expect(model.pages.query.text == "q20" && model.pages.generation == 13)
            model.receive(try source(14, original))
            #expect(throws: JournalIssue.stale) { try sheet.select(updated, from: fresh) }
            let changed = await model.apply(draft, from: sheet, locale: locale) { _, _, _ in throw JournalIssue.invalid }
            #expect(changed == .stale)
        }
        let initial = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                            generation: 12, shifts: [original])
        let editing = WorkspaceModel(snapshot: initial, gateway: gateway, clock: clock)
        editing.newEntry(shift: original.id)
        let record = try #require(editing.sheet)
        editing.receive(try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt,
                                              generation: 13, shifts: [updated]))
        let newer = WorkspaceHistoryPage(profile: profile, generation: 13, rows: [updated], next: nil)
        #expect(throws: JournalIssue.stale) { try record.select(updated, from: newer) }
        try record.select(updated)
        #expect(record.snapshot == initial)
    }

    @Test @MainActor func reopenedFiltersCanRefreshAPinnedHistoricalShiftFromTheCurrentPage() async throws {
        let pinned = WorkspaceShift(id: UUID(), profile: profile, title: "08:00 – 17:00")
        let updated = WorkspaceShift(id: pinned.id, profile: profile, title: "08:00 – 18:00")
        for archived in [false, true] {
            func state(_ generation: Int) throws -> WorkspaceSnapshot {
                try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: generation,
                                      archived: archived)
            }
            let model = try WorkspaceModel(snapshot: state(12), gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            model.open(.filters)
            let first = try #require(model.sheet)
            let prior = WorkspaceHistoryPage(profile: profile, generation: 12, rows: [pinned], next: nil)
            try first.select(pinned, from: prior)
            #expect(throws: JournalIssue.stale) { try first.select(updated) }
            var draft = model.filters
            draft.shiftMode = .linked
            draft.shift = pinned.id
            let applied = await model.apply(draft, from: first, locale: locale) { _, _, _ in pinned }
            #expect(applied == nil)
            model.sheet = nil
            model.receive(try state(13))
            model.open(.filters)
            let reopened = try #require(model.sheet)
            let original = WorkspaceFilters.Baseline(model.filters, in: reopened.snapshot)
            #expect(!original.hasChanges(draft, in: reopened.snapshot))
            try reopened.loadMissingChoice(updated, generation: 13)
            try reopened.select(updated)
            #expect(reopened.snapshot.shifts == [pinned])
            #expect(!original.hasChanges(draft, in: reopened.snapshot))
            let stale = await model.apply(draft, from: reopened, locale: locale) { _, _, _ in updated }
            #expect(stale == .stale)
            #expect(throws: JournalIssue.stale) { try reopened.select(pinned, from: prior) }
            let current = WorkspaceHistoryPage(profile: profile, generation: 13, rows: [updated], next: nil)
            try reopened.select(updated, from: current)
            #expect(reopened.snapshot.shifts == [updated])
            #expect(original.hasChanges(draft, in: reopened.snapshot))
            let result = await model.apply(draft, from: reopened, locale: locale) { _, _, _ in updated }
            #expect(result == nil && model.pages.query.shift == .linked(updated.id))
            #expect(model.pages.generation == 13)
            model.sheet = nil
            model.open(.filters)
            let next = try #require(model.sheet)
            #expect(next.snapshot.shifts == [updated])
            let saved = WorkspaceFilters.Baseline(model.filters, in: next.snapshot)
            #expect(!saved.hasChanges(draft, in: next.snapshot))
            var edited = draft
            edited.oldestFirst.toggle()
            #expect(saved.hasChanges(edited, in: next.snapshot))
        }
    }

    @Test @MainActor func oldShiftFiltersVerifyTheSelectedRowAtTheCurrentRevisionBeforeApplying() async throws {
        let old = WorkspaceShift(id: UUID(), profile: profile, title: "Historical", skipped: true)
        for test in ["success", "renamed", "missing", "different", "switched", "returned", "dismissed", "refreshed"] {
            let model = try WorkspaceModel(snapshot: snapshot(12), gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            model.open(.filters)
            let sheet = try #require(model.sheet)
            try sheet.select(old)
            var proposed = model.filters
            proposed.shiftMode = .linked
            proposed.shift = old.id
            model.receive(try snapshot(13))
            let result = await model.apply(proposed, from: sheet, locale: locale) { owner, generation, id in
                #expect(owner == profile && generation == 13 && id == old.id)
                switch test {
                case "renamed": return WorkspaceShift(id: id, profile: owner, title: "New", skipped: true)
                case "missing": throw JournalIssue.missingLink
                case "different": return WorkspaceShift(id: UUID(), profile: owner, title: old.title, skipped: true)
                case "switched": model.selecting(UUID())
                case "returned":
                    model.selecting(UUID())
                    model.selecting(profile)
                case "dismissed": model.sheet = nil
                case "refreshed": model.receive(try snapshot(14))
                default: break
                }
                return old
            }
            if test == "success" {
                #expect(result == nil && model.pages.query.shift == .linked(old.id))
            } else {
                #expect(result != nil && model.pages.query.shift == .any && !model.filters.active)
            }
        }
    }

    @Test @MainActor func busyWriteKeepsTheSameRevisionAndDoesNotRequireAReview() async throws {
        let gateway = try WorkspaceTestGateway(profile: profile, reply: snapshot(13))
        let model = try WorkspaceModel(snapshot: snapshot(12), gateway: gateway, clock: clock)
        model.newEntry(shift: nil)
        let sheet = try #require(model.sheet)
        let draft = JournalDraft(occurred: clock.now(), zone: "UTC", title: "Draft")
        let change = WorkspaceChange.record(id: UUID(), previous: nil, draft: draft)
        await gateway.blockNextWrite()
        let busy = await model.save(change, from: sheet.snapshot)
        #expect(busy == .busy && model.sheet === sheet && model.snapshot.generation == 12)
        let saved = await model.save(change, from: sheet.snapshot)
        let writes = await gateway.writes
        #expect(saved == nil && writes == [change] && model.snapshot.generation == 13)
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

    @Test @MainActor func explicitReviewAfterScheduledRunCommitsCurrentPhotoDraftOnlyOnce() async throws {
        let slot = ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: 0, minute: 1)))
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let schedule = ChecklistSchedule(zone: "UTC", first: day, rhythm: .every(days: 1), slots: [slot])
        let task = ChecklistDraft.Item(id: UUID(), title: "Task", required: true)
        let list = try ChecklistTemplate(profile: profile, schema: .init(title: "List", items: [task], schedule: schedule))
        let key = ChecklistKey(profile: profile, template: list.id, source: .scheduled(slot: slot.id, day: day))
        let run = try list.start(key, at: clock.now(), basedOn: list.current.id, existing: nil)
        let photo = UUID()
        let field = FormField(label: "Photo", kind: .photo, required: true)
        let form = try FormTemplate(profileID: profile, schema: .init(title: "Inspection", fields: [field]))
        let archivedPageChoice = WorkspaceShift(id: UUID(), profile: profile, title: "Earlier shift")
        func state(_ generation: Int, includeChoice: Bool = false) throws -> WorkspaceSnapshot {
            try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: generation,
                                  shifts: includeChoice ? [archivedPageChoice] : [], forms: [form], checklists: [list],
                                  runs: generation > 4 ? [run] : [])
        }
        let review = try WorkspaceDraftReview(snapshot: state(5, includeChoice: true), head: nil)
        let gateway = try WorkspaceTestGateway(profile: profile, reply: state(6), review: review)
        let model = try WorkspaceModel(snapshot: state(4), gateway: gateway, clock: clock)
        model.start(.form(template: form.id, shift: nil), locale: locale)
        let editor = try #require(model.sheet)
        try editor.select(archivedPageChoice)
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: archivedPageChoice.id, now: clock.now())
        try draft.accept(source: .new(form.current), answers: [.init(fieldID: field.id, value: .photo(photo))],
                         in: editor.snapshot)
        model.receive(try state(5))
        let first = try draft.change(in: editor.snapshot)
        let rejected = await model.save(first, from: editor.snapshot)
        #expect(rejected == .stale)
        draft.value.title = "Revised"
        let current = try draft.change(in: editor.snapshot)
        let result = await model.recheckAndSave(current, in: editor)
        #expect(result == nil && model.snapshot.generation == 6 && model.snapshot.runs == [run])
        let repeated = await model.recheckAndSave(current, in: editor)
        #expect(repeated == .stale)
        let writes = await gateway.writes
        let generations = await gateway.writeGenerations
        #expect(writes == [current] && generations == [5])
        #expect(draft.value.attachmentIDs == [photo])
    }

    @Test @MainActor func reviewRejectsChangedHeadAndEvenHistoricallyValidLinkChanges() async throws {
        let shift = WorkspaceShift(id: UUID(), profile: profile, title: "Original")
        let category = try JournalItem(id: UUID(), profile: profile, kind: .category, detail: .init(title: "Category"))
        let field = FormField(label: "Field", kind: .line)
        let form = try FormTemplate(profileID: profile, schema: .init(title: "Form", fields: [field]))
        let entry = try form.makeEntry([], basedOn: form.current.id)
        let draft = JournalDraft(occurred: clock.now(), zone: "UTC", shift: shift.id, category: category.reference,
                                 title: "Original", form: entry)
        let context = JournalContext(profile: profile, catalog: [category.id: category], shifts: [shift.id],
                                     templates: [form.id: form])
        let row = try JournalRecord(id: UUID(), draft: draft, now: clock.now(), in: context)
        var edit = draft
        edit.title = "Edited"
        let change = WorkspaceChange.record(id: row.id, previous: row, draft: edit)
        let original = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 4,
                                             shifts: [shift], catalog: [category], forms: [form])
        for conflict in ["shift", "category", "version", "archive", "owner", "record", "deleted", "zone"] {
            var latest = form
            if conflict == "archive" { latest.setArchived(true) }
            if conflict == "version" {
                try latest.publish(.init(title: "New version", fields: [field]), basedOn: form.current.id)
            }
            let link = conflict == "shift" ? WorkspaceShift(id: shift.id, profile: profile, title: "Moved") : shift
            let item = try category.updating(category.detail, archived: conflict == "category", expected: 1)
            let zone = try #require(TimeZone(identifier: "Europe/Berlin"))
            let fresh = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: conflict == "zone" ? zone : .gmt,
                                              generation: 5, shifts: [link], catalog: [item], forms: [latest],
                                              archived: conflict == "owner")
            var head = row
            if conflict == "record" || conflict == "deleted" {
                head = try row.applying(conflict == "record" ? .edit(edit) : .delete, expected: 1, confirmed: true,
                                        now: clock.now(), in: context)
            }
            let gateway = WorkspaceTestGateway(profile: profile, review: .init(snapshot: fresh, head: head))
            let model = WorkspaceModel(snapshot: original, gateway: gateway, clock: clock)
            model.open(.record(row, shift: nil, form: nil))
            let sheet = try #require(model.sheet)
            model.receive(fresh)
            let first = await model.save(change, from: sheet.snapshot)
            let result = await model.recheckAndSave(change, in: sheet)
            #expect(first == .stale && result != nil)
            #expect(model.sheet === sheet && sheet.snapshot == original && !model.saving)
            let writes = await gateway.writes
            #expect(writes.isEmpty)
        }
    }

    @Test @MainActor func reviewIsExclusiveAndCannotOutliveOwnerSheetOrObservedGeneration() async throws {
        for interruption in ["owner", "owner-return", "sheet", "sheet-return", "generation"] {
            let original = try snapshot(1)
            let fresh = try snapshot(2)
            let gateway = try WorkspaceTestGateway(profile: profile, reply: snapshot(3),
                review: .init(snapshot: fresh, head: nil), pauseReview: true)
            let model = WorkspaceModel(snapshot: original, gateway: gateway, clock: clock)
            model.newEntry(shift: nil)
            let editor = try #require(model.sheet)
            model.receive(fresh)
            let draft = JournalDraft(occurred: clock.now(), zone: "UTC", title: "Review")
            let change = WorkspaceChange.record(id: UUID(), previous: nil, draft: draft)
            let first = await model.save(change, from: editor.snapshot)
            #expect(first == .stale)
            let reviewing = Task { @MainActor in await model.recheckAndSave(change, in: editor) }
            await gateway.waitForRequest()
            let duplicate = await model.recheckAndSave(change, in: editor)
            #expect(duplicate == .stale && model.saving)
            switch interruption {
            case "owner": model.selecting(UUID())
            case "owner-return":
                model.selecting(UUID())
                model.selecting(profile)
            case "sheet": model.sheet = nil
            case "sheet-return":
                model.sheet = nil
                model.sheet = editor
            default: model.receive(try snapshot(3))
            }
            await gateway.release()
            let outcome = await reviewing.value
            let writes = await gateway.writes
            #expect(outcome == .stale && writes.isEmpty && !model.saving)
            if interruption == "owner-return" {
                try #require(writes.isEmpty && model.profileActive && !model.saving)
                try #require(model.sheet === editor && model.snapshot == fresh)
                let deliberate = Task { @MainActor in await model.recheckAndSave(change, in: editor) }
                await gateway.waitForRequest()
                await gateway.release()
                let success = await deliberate.value
                let confirmed = await gateway.writes
                #expect(success == nil && confirmed.count == 1 && model.snapshot.generation == 3)
            }
        }
    }

    @Test @MainActor func skippedShiftCannotStartANewRecordButExistingLinksRemainEditable() async throws {
        let skipped = WorkspaceShift(id: UUID(), profile: profile, title: "Previous", skipped: true)
        let current = WorkspaceShift(id: UUID(), profile: profile, title: "Current")
        let form = try FormTemplate(profileID: profile, schema: .init(title: "Form", fields: [
            FormField(label: "A", kind: .line)
        ]))
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 2,
                                           shifts: [skipped, current], suggestedShift: current.id, forms: [form])
        let gateway = WorkspaceTestGateway(profile: profile)
        for template in [nil, Optional(form)] {
            let action = template.map { WorkspaceLaunch.form(template: $0.id, shift: skipped.id) }
            let model = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
            model.start(action ?? .note(shift: skipped.id), locale: locale)
            #expect(model.sheet == nil && model.notice == .missing)

            let direct = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
            direct.open(.record(nil, shift: skipped.id, form: template))
            #expect(direct.sheet == nil && direct.notice == .stale)
            for link in [nil, Optional(current.id)] {
                let valid = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
                valid.newEntry(shift: link, form: template)
                guard case .record(nil, let actual, let incoming)? = valid.sheet?.editor else {
                    Issue.record("An unlinked or eligible draft should open")
                    continue
                }
                #expect(actual == link && incoming == template)
                let sheet = try #require(valid.sheet)
                #expect(throws: JournalIssue.missingLink) { try sheet.select(skipped) }
                #expect(sheet.snapshot == source)
            }
        }

        let original = JournalDraft(occurred: clock.now(), zone: "UTC", shift: skipped.id, title: "Before")
        let context = JournalContext(profile: profile, shifts: [skipped.id])
        let row = try JournalRecord(id: UUID(), draft: original, now: clock.now(), in: context)
        let history = WorkspaceModel(snapshot: source, gateway: gateway, clock: clock)
        history.open(.record(row, shift: skipped.id, form: nil))
        let reopened = try #require(history.sheet)
        try reopened.select(skipped)
        var edited = row.draft
        edited.title = "After"
        try WorkspaceChange.record(id: row.id, previous: row, draft: edited).validate(in: reopened.snapshot)
        let fresh = WorkspaceChange.record(id: UUID(), previous: nil, draft: edited)
        #expect(throws: JournalIssue.missingLink) { try fresh.validate(in: source) }
        history.sheet = nil
        history.open(.filters)
        try #require(history.sheet).select(skipped)
        let writes = await gateway.writes
        #expect(writes.isEmpty)
    }

    @Test @MainActor func aSkippedShiftCanReopenAnExistingRunButCannotLaunchANewPrompt() throws {
        let shift = WorkspaceShift(id: UUID(), profile: profile, title: "Skipped", skipped: true)
        let task = ChecklistDraft.Item(id: UUID(), title: "Task", required: false)
        let list = try ChecklistTemplate(profile: profile, schema: .init(title: "List", items: [task]))
        let key = ChecklistKey(profile: profile, template: list.id, source: .prompted(shift.id))
        let run = try list.start(key, at: clock.now(), basedOn: list.current.id, existing: nil)
        let gateway = WorkspaceTestGateway(profile: profile)
        let skipped = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 2,
                                            shifts: [shift], checklists: [list])
        let model = WorkspaceModel(snapshot: skipped, gateway: gateway, clock: clock)
        model.start(.run(key), locale: locale)
        #expect(model.sheet == nil && model.notice == .missing)
        model.open(.run(run, creating: true))
        #expect(model.sheet == nil)
        let change = WorkspaceChange.run(previous: nil, value: run)
        #expect(throws: JournalIssue.missingLink) { try change.validate(in: skipped) }
        let existing = try skipped.including(run: run)
        let historical = WorkspaceModel(snapshot: existing, gateway: gateway, clock: clock)
        historical.start(.run(key), locale: locale)
        guard case .run(let saved, false)? = historical.sheet?.editor else {
            Issue.record("An earlier run must remain accessible")
            return
        }
        #expect(saved == run)
        var finished = run
        try finished.apply(.complete, to: key, revision: run.revision, at: clock.now())
        try WorkspaceChange.run(previous: run, value: finished).validate(in: existing)
    }

    @Test @MainActor func linkedRunFreezesOnlyItsExactShiftFromTheSameProfileAndGeneration() async throws {
        let shift = WorkspaceShift(id: UUID(), profile: profile, title: "Previous shift")
        let task = ChecklistDraft.Item(id: UUID(), title: "Task", required: true)
        let template = try ChecklistTemplate(profile: profile, schema: .init(title: "List", items: [task], atShiftStart: true))
        let key = ChecklistKey(profile: profile, template: template.id, source: .shift(shift.id))
        let run = try template.start(key, at: clock.now(), basedOn: template.current.id, existing: nil)
        for scenario in ["old", "foreign", "wrongID", "wrongOwner", "changed", "owner-return", "current", "alreadyLoaded"] {
            let owner = scenario == "foreign" ? UUID() : profile
            let page = WorkspaceHistoryPage(profile: owner, generation: scenario == "old" ? 3 : 4, rows: [run], next: nil)
            let original = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 4,
                shifts: scenario == "alreadyLoaded" ? [shift] : [], checklists: [template])
            let model = WorkspaceModel(snapshot: original, gateway: WorkspaceTestGateway(profile: profile), clock: clock)
            var reads = 0
            await model.openRun(run, from: page) { user, generation, id in
                #expect(user == profile && generation == 4 && id == shift.id)
                reads += 1
                if scenario == "changed" { model.receive(try snapshot(5)) }
                if scenario == "owner-return" {
                    model.selecting(UUID())
                    model.selecting(profile)
                }
                return WorkspaceShift(id: scenario == "wrongID" ? UUID() : id,
                                      profile: scenario == "wrongOwner" ? UUID() : user, title: shift.title)
            }
            let expected = ["old", "foreign", "alreadyLoaded"].contains(scenario) ? 0 : 1
            #expect(reads == expected)
            if scenario == "current" || scenario == "alreadyLoaded" {
                let frozen = try #require(model.sheet?.snapshot)
                #expect(frozen.shifts == [shift] && frozen.runs == [run] && frozen.generation == 4)
            } else {
                #expect(model.sheet == nil && model.notice == .stale)
            }
        }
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
