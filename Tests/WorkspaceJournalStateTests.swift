import Foundation
import Testing
@testable import Worktact

struct WorkspaceJournalStateTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 1_234.875)

    private func snapshot(generation: Int = 1) throws -> WorkspaceSnapshot {
        try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: generation)
    }

    private func record(_ title: String, after seconds: Double, profile: UUID? = nil) throws -> JournalRecord {
        let date = now.addingTimeInterval(seconds)
        let input = JournalDraft(occurred: date, zone: "UTC", title: title)
        return try JournalRecord(id: UUID(), draft: input, now: date, in: JournalContext(profile: profile ?? owner))
    }

    @Test func invalidProfileLinksAndDuplicateIDsAreRejected() throws {
        let other = WorkspaceShift(id: UUID(), profile: UUID(), title: "X")
        #expect(throws: JournalIssue.wrongProfile) {
            try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 0, shifts: [other])
        }
        let row = WorkspaceShift(id: UUID(), profile: owner, title: "A")
        #expect(throws: JournalIssue.invalid) {
            try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 0, shifts: [row, row])
        }
        #expect(throws: JournalIssue.invalid) {
            try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 0, suggestedShift: UUID())
        }
        let outsider = try record("X", after: 1, profile: UUID())
        let source = try snapshot()
        #expect(throws: JournalIssue.wrongProfile) { try WorkspaceChange.delete(outsider).validate(in: source) }
    }

    @Test func emptyPageHasANextPositionAndReturningRestoresThePriorCursor() throws {
        let rows = try [record("A", after: 4), record("B", after: 3), record("match", after: 2), record("C", after: 1)]
        var query = JournalQuery(profile: owner)
        query.text = "match"
        var pages = WorkspacePages(query: query, generation: 3)
        let initial = pages.request
        let first = try query.page(from: rows, generation: 3, limit: 1, scanLimit: 2)
        try pages.receive(first, for: initial)
        #expect(pages.page?.records.isEmpty == true)
        #expect(pages.page?.next != nil)
        pages.next()
        #expect(pages.hasPrevious)
        #expect(throws: JournalIssue.stale) { try pages.receive(first, for: initial) }
        let second = try query.page(from: rows.dropFirst(2), generation: 3, after: pages.cursor, limit: 1, scanLimit: 2)
        try pages.receive(second, for: pages.request)
        #expect(pages.page?.records == [rows[2]])
        pages.next()
        let third = try query.page(from: rows.suffix(1), generation: 3, after: pages.cursor, limit: 1, scanLimit: 2)
        try pages.receive(third, for: pages.request)
        #expect(pages.page?.next == nil)
        pages.previous()
        #expect(pages.cursor == first.next)
        pages.previous()
        #expect(pages.cursor == nil)
        #expect(!pages.hasPrevious)
    }

    @Test func readValidationRejectsMixedGenerationsProfilesAndOrder() throws {
        let rows = try [record("A", after: 2), record("B", after: 1)]
        let query = JournalQuery(profile: owner)
        var pages = WorkspacePages(query: query, generation: 4)
        let stale = try query.page(from: rows, generation: 3, limit: 1, scanLimit: 2)
        #expect(throws: JournalIssue.stale) { try pages.receive(stale, for: pages.request) }
        #expect(throws: JournalIssue.invalidOrder) {
            try pages.receive(.init(records: rows.reversed(), next: nil), for: pages.request)
        }
        let outsider = try record("Z", after: 0, profile: UUID())
        #expect(throws: JournalIssue.wrongProfile) {
            try pages.receive(.init(records: [outsider], next: nil), for: pages.request)
        }
        #expect(pages.page == nil)
    }

    @Test func inclusiveDatesUseRealCivilCoverageAndInvalidLinksCannotBroadenSearch() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = WorkCalendar(timeZone: zone)
        let day = try #require(LocalDay(year: 2026, month: 3, day: 8))
        let time = try #require(WallTime(hour: 12))
        let noon = try clock.resolve(time, on: day).date
        let source = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: zone, generation: 1)
        var filters = WorkspaceFilters(today: noon)
        filters.useDates = true
        filters.oldestFirst = true
        filters.objectMode = .free
        filters.freeName = "Delta"
        filters.shiftMode = .outside
        let locale = Locale(identifier: "en_US")
        let query = try filters.query(in: source, locale: locale)
        let window = try #require(query.range)
        #expect(window.seconds == 82_800.0)
        #expect(query.order == .oldest)
        #expect(query.object == .free("Delta"))
        #expect(query.shift == .outside)
        filters.shiftMode = .linked
        filters.shift = UUID()
        #expect(throws: JournalIssue.missingLink) { try filters.query(in: source, locale: locale) }
        filters.shiftMode = .all
        filters.category = UUID()
        #expect(throws: JournalIssue.missingLink) { try filters.query(in: source, locale: locale) }
        filters.category = nil
        filters.last = noon.addingTimeInterval(-86_400)
        #expect(throws: JournalIssue.invalid) { try filters.query(in: source, locale: locale) }
    }

    @Test func freeObjectOutsideShiftAndExactDowntime() throws {
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: now)
        let source = try snapshot()
        #expect(throws: JournalIssue.invalid) { try draft.change(in: source) }
        draft.objectMode = .free
        draft.freeName = "Delta"
        draft.downtimeMode = .duration
        draft.duration = "1:20:01"
        guard case .record(let id, let previous, let value) = try draft.change(in: source) else {
            Issue.record("Wrong change kind")
            return
        }
        #expect(id == draft.id)
        #expect(previous == nil)
        #expect(value.shift == nil)
        #expect(value.object?.title == "Delta")
        #expect(value.downtime?.seconds == 4_801)
        #expect(value.occurred == now)
        draft.duration = "0"
        #expect(throws: JournalIssue.invalid) { try draft.change(in: source) }
        draft.downtimeMode = .end
        draft.end = now.addingTimeInterval(0.5)
        #expect(try draft.proposed().downtime?.seconds == 0.5)
        draft.invalidEnd = true
        #expect(throws: JournalIssue.invalid) { try draft.change(in: source) }
        draft.downtimeMode = .none
        draft.value.text = "Manual"
        _ = try draft.change(in: source)
    }

    @Test func historicalSchemaAndEditedEntryRetainIDsAndOriginalCatalogNames() throws {
        let field = FormField(label: "A", kind: .line, required: true)
        let optional = FormField(label: "B", kind: .flag, initial: .flag(true))
        let schema = FormDraft(title: "T", fields: [field, optional])
        var form = try FormTemplate(profileID: owner, schema: schema)
        let answers = [FormAnswer(fieldID: field.id, value: .text("First"))]
        let original = try form.makeEntry(answers, basedOn: form.current.id)
        let object = try JournalItem(id: UUID(), profile: owner, kind: .object, detail: .init(title: "Original"))
        var db = JournalContext(profile: owner)
        db.catalog[object.id] = object
        db.templates[form.id] = form
        let head = try JournalRecord(
            id: UUID(), draft: JournalDraft(occurred: now, zone: "UTC", object: .selected(object.reference), form: original),
            now: now, in: db
        )
        let updatedObject = try object.updating(.init(title: "Renamed"), archived: true, expected: object.revision)
        db.catalog[object.id] = updatedObject
        try form.publish(FormDraft(title: "New", fields: [optional]), basedOn: form.current.id)
        form.setArchived(true)
        db.templates[form.id] = form
        let src = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 2,
                                        catalog: [updatedObject], forms: [form])
        var editing = WorkspaceRecordDraft(previous: head, zone: .gmt, shift: UUID(), now: now)
        #expect(throws: FormProblem.required(field.id)) {
            try editing.accept(source: .editing(original), answers: [], in: src)
        }
        #expect(editing.value.form == original)
        let changed = [FormAnswer(fieldID: field.id, value: .text("Second"))]
        try editing.accept(source: .editing(original), answers: changed, in: src)
        let revised = try editing.proposed()
        _ = try editing.change(in: src)
        #expect(revised.shift == nil)
        #expect(revised.object?.title == "Original")
        #expect(revised.form?.version == original.version)
        #expect(revised.form?.id == original.id)
        #expect(revised.form?.answers == changed)
        #expect(throws: JournalIssue.stale) { try editing.accept(source: .editing(original), answers: answers, in: src) }
        let committed = try head.applying(.edit(revised), expected: head.revision, confirmed: true, now: now, in: db)
        #expect(committed.revision == 2)
        #expect(head.draft.form == original)
        var new = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: now)
        #expect(throws: JournalIssue.stale) { try new.accept(source: .new(original.version), answers: answers, in: src) }
        new.value.title = "Another"
        new.objectMode = .selected
        new.object = updatedObject.reference
        #expect(throws: JournalIssue.stale) { try new.change(in: src) }
    }

    @Test func invalidSaveGuidanceDistinguishesObjectContentAndUnchangedHistory() throws {
        let page = try snapshot()
        var draft = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: now)
        draft.value.title = "Inspection"
        draft.objectMode = .selected
        #expect(throws: JournalIssue.missingLink) { try draft.change(in: page) }
        #expect(draft.invalidSaveHint == .objectField)
        draft.objectMode = .none
        _ = try draft.change(in: page)
        draft.value.title = ""
        draft.objectMode = .free
        draft.freeName = "Bench"
        draft.value.text = "  \n "
        #expect(throws: JournalIssue.invalid) { try draft.change(in: page) }
        #expect(draft.invalidSaveHint == .missingContent)
        draft.value.text = "  \n OK"
        _ = try draft.change(in: page)
        draft.invalidDate = true
        #expect(draft.invalidSaveHint == .reviewValues)
        draft.invalidDate = false
        draft.value.text = ""
        draft.downtimeMode = .duration
        draft.duration = "10"
        #expect(try draft.proposed().hasEntryContent)
        draft.downtimeMode = .none
        #expect(draft.invalidSaveHint == .missingContent)
        draft.value.files = [UUID()]
        #expect(try draft.proposed().hasEntryContent)
        let head = try record("Inspection", after: 0)
        let original = WorkspaceRecordDraft(previous: head, zone: .gmt, shift: nil, now: now)
        #expect(original.invalidSaveHint == .unchanged)
    }

    @Test func invalidWallTimeNeverSilentlyReplacesOriginalAndSubsecondsSurvive() throws {
        let input = WorkspaceInstant.input(date: now, zone: .gmt, invalid: false)
        #expect(WorkspaceInstant.resolve(input, prior: now, zone: .gmt) == now)
        let invalid = WorkspaceInstant.input(date: now, zone: .gmt, invalid: true)
        #expect(WorkspaceInstant.resolve(invalid, prior: now, zone: .gmt) == nil)
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        #expect(WorkspaceInstant.resolve(input, prior: now, zone: zone) == nil)
    }

    @Test func formAnswersAreAppliedToAnIndependentCopyBeforeSaving() async throws {
        let field = FormField(label: "N", kind: .number(.init(precision: 2, signed: true)), required: true)
        let template = try FormTemplate(profileID: owner, schema: .init(title: "T", fields: [field]))
        let input = WorkspaceRecordDraft(previous: nil, zone: .gmt, shift: nil, now: now)
        let snapshot = try WorkspaceSnapshot(profile: owner, profileName: "A", zone: .gmt, generation: 1, forms: [template])
        let answer = try FormAnswer(fieldID: field.id, value: .number(FormNumber("+0,10")))
        let result = try await input.applying(.new(template.current), answers: [answer], in: snapshot)
        #expect(input.value.form == nil)
        #expect(result.value.form?.answers == [answer])
        _ = try result.change(in: snapshot)
    }
}
