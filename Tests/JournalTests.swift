import Foundation
import Testing
@testable import Worktact

struct JournalTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 1234)
    private func note(_ text: String) -> JournalDraft {
        JournalDraft(occurred: now, zone: "UTC", text: text)
    }

    @Test func codesAreOptionalAndBelongToObjectsOnly() throws {
        let id = UUID()
        let legacy = try JournalItem(id: id, profile: owner, kind: .object, detail: .init(title: "Rack"))
        let data = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: data, as: UTF8.self).contains("assetCode"))
        #expect(try ArchiveJSON.decode(JournalItem.self, from: data) == legacy)
        for bad in ["", "  ", "\0", "A\nB", "\u{200B}"] {
            #expect(throws: JournalIssue.invalid) {
                try JournalItem(id: id, profile: owner, kind: .object, detail: .init(title: "Rack", assetCode: bad))
            }
        }
        #expect(throws: JournalIssue.invalid) {
            try JournalItem(id: id, profile: owner, kind: .category, detail: .init(title: "Rack", assetCode: "A"))
        }
        let changed = try legacy.updating(.init(title: "Rack", assetCode: "01"), archived: false, expected: 1)
        #expect(changed.id == id && changed.revision == 2 && changed.reference.caption == "Rack · 01")
        #expect(try ArchiveJSON.decode(JournalItem.self, from: JSONEncoder().encode(changed)) == changed)
        let malformed = JournalReference(id: id, profile: owner, kind: .category, revision: 1,
                                         title: "Rack", assetCode: "01")
        #expect(throws: JournalIssue.invalid) { try malformed.validate(.category, owner: owner) }
    }

    @Test func sameLabelsAndSameShortIDsStillGiveDifferentChoices() throws {
        let a = try #require(UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000001"))
        let b = try #require(UUID(uuidString: "CCCCCCCC-0000-4000-8000-000000000002"))
        let first = try JournalItem(id: a, profile: owner, kind: .object, detail: .init(title: "Box", assetCode: "X"))
        let second = try JournalItem(id: b, profile: owner, kind: .object, detail: .init(title: "Box", assetCode: "X"))
        let other = try JournalItem(id: UUID(), profile: owner, kind: .object, detail: .init(title: "Box", assetCode: "Y"))
        let choices = JournalChoices([first, second, other])
        #expect(choices.title(first.reference) == "#\(a) · Box · X")
        #expect(choices.title(second.reference) == "#\(b) · Box · X")
        #expect(choices.title(other.reference) == "Box · Y")
        let saved = JournalChoices([second, other], original: first.reference)
        #expect(saved.title(second.reference) != saved.title(first.reference))
        let lookalike = try JournalItem(id: UUID(), profile: owner, kind: .object,
                                       detail: .init(title: choices.title(first.reference)))
        let nested = JournalChoices([first, second, lookalike])
        #expect(nested.title(first.reference) != nested.title(lookalike.reference))
    }

    @Test func localizedMenuCommandsAndSavedReferencesCannotBeConfusedWithCatalogItems() throws {
        let prior = try JournalItem(id: UUID(), profile: owner, kind: .object,
                                    detail: .init(title: "Bench", assetCode: "Q10"))
        for name in ["Не указано", "Not set", "Выберите объект", "Choose an object",
                     "В записи · Bench · Q10", "In this entry · Bench · Q10", "Все категории", "All categories"] {
            let caption = name.uppercased().replacingOccurrences(of: " ", with: "  ")
            let item = try JournalItem(id: UUID(), profile: owner, kind: .object, detail: .init(title: caption))
            let choices = JournalChoices([item, prior], original: prior.reference, reserving: [name])
            #expect(choices.title(item.reference) == "#\(item.id.uuidString.prefix(8)) · \(caption)")
            #expect(choices.title(prior.reference) == "Bench · Q10")
        }
    }

    @Test func historicalCodesRemainDistinctInTheJournalAndSearchAcceptsTheVisibleLabel() throws {
        let detail = JournalItem.Detail(title: "Bench", assetCode: "Q20")
        let a = try #require(UUID(uuidString: "AAAA0000-0000-4000-8000-000000000001"))
        let b = try #require(UUID(uuidString: "BBBB0000-0000-4000-8000-000000000002"))
        let prior = try JournalItem(id: a, profile: owner, kind: .object, detail: detail)
        let next = try JournalItem(id: b, profile: owner, kind: .object, detail: detail)
        let context = JournalContext(profile: owner, catalog: [prior.id: prior, next.id: next])
        let rows = try [prior, next].map { item in
            var draft = note("Inspection")
            draft.object = .selected(item.reference)
            return try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        }.sorted { JournalQuery.Position($0) > JournalQuery.Position($1) }
        let replacements = try [prior, next].map {
            try $0.updating(.init(title: $0.id.uuidString), archived: false, expected: 1)
        }
        let labels = JournalChoices(replacements, records: rows)
        let first = labels.title(prior.reference)
        #expect(first.hasPrefix("#") && first != labels.title(next.reference))
        for record in rows {
            let link = try #require(record.draft.object?.reference)
            let page = JournalChoices(replacements, records: [record])
            #expect(page.title(link) == labels.title(link))
        }
        for term in [first, "#" + prior.id.uuidString, "#" + String(prior.id.uuidString.prefix(8))] {
            let filtered = try JournalQuery(profile: owner, text: term)
                .page(from: rows, generation: 1, limit: 10, scanLimit: 10)
            #expect(filtered.records.compactMap { $0.draft.object?.reference } == [prior.reference])
        }
        let all = try JournalQuery(profile: owner, text: "Bench · Q20")
            .page(from: rows, generation: 1, limit: 10, scanLimit: 10)
        #expect(all.records == rows)
    }

    @Test func aVisibleSnapshotWithLeadingSpacesIsSearchableLiterally() throws {
        let item = try JournalItem(id: UUID(), profile: owner, kind: .object,
                                   detail: .init(title: "  Bench ", assetCode: "  A "))
        let context = JournalContext(profile: owner, catalog: [item.id: item])
        var draft = note("Before")
        draft.object = .selected(item.reference)
        let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        let newer = try item.updating(.init(title: "After"), archived: false, expected: 1)
        let caption = JournalChoices([newer], records: [record]).title(item.reference)
        #expect(caption.hasPrefix("#"))
        let page = try JournalQuery(profile: owner, text: caption)
            .page(from: [record], generation: 2, limit: 1, scanLimit: 1)
        #expect(page.records == [record])
    }

    @Test func noteOutsideShiftBecomesLinkedOnlyOnConfirmedEdit() throws {
        let shift = UUID()
        var context = JournalContext(profile: owner)
        let earlier = try JournalRecord(id: UUID(), draft: note("A"), now: now, in: context)
        #expect(earlier.draft.shift == nil)
        var draft = earlier.draft
        draft.shift = shift
        func edit(_ confirmed: Bool = true) throws -> JournalRecord {
            try earlier.applying(.edit(draft), expected: 1, confirmed: confirmed, now: now, in: context)
        }
        #expect(throws: JournalIssue.needsConfirmation) { try edit(false) }
        #expect(throws: JournalIssue.missingLink) { try edit() }
        context.shifts.insert(shift)
        let attached = try edit()
        #expect(attached.id == earlier.id && attached.revision == 2 && attached.draft.shift == shift)
        #expect(throws: JournalIssue.stale) {
            try attached.applying(.delete, expected: 1, confirmed: true, now: now, in: context)
        }
        let removed = try attached.applying(.delete, expected: 2, confirmed: true, now: now, in: context)
        #expect(removed.deleted && removed.draft == draft && !attached.deleted)
        #expect(throws: JournalIssue.deleted) {
            try removed.applying(.edit(draft), expected: 3, confirmed: true, now: now, in: context)
        }
        context.archived = true
        #expect(throws: JournalIssue.archived) { try edit() }
    }

    @Test func archivedEquipmentPreservesSnapshotsAndBlocksNewLinks() throws {
        let item = try JournalItem(id: UUID(), profile: owner, kind: .object,
                                   detail: .init(title: "Bench", group: "Sample"))
        let tag = try JournalItem(id: UUID(), profile: owner, kind: .category, detail: .init(title: "Inspection"))
        var context = JournalContext(profile: owner, catalog: [item.id: item, tag.id: tag])
        var draft = note("A")
        draft.category = tag.reference
        draft.object = .selected(item.reference)
        let first = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        let edited = try item.updating(.init(title: "Stand"), archived: false, expected: 1)
        context.catalog[item.id] = edited
        #expect(throws: JournalIssue.stale) { try JournalRecord(id: UUID(), draft: draft, now: now, in: context) }
        context.catalog[item.id] = try edited.updating(edited.detail, archived: true, expected: 2)
        #expect(throws: JournalIssue.archived) { try JournalRecord(id: UUID(), draft: draft, now: now, in: context) }
        draft.text = "A\nB"
        let next = try first.applying(.edit(draft), expected: 1, confirmed: true, now: now, in: context)
        #expect(next.draft.object?.title == "Bench")
        let bytes = try JSONEncoder().encode(next)
        #expect(try ArchiveJSON.decode(JournalRecord.self, from: bytes) == next)
        draft.category = item.reference
        #expect(throws: JournalIssue.invalid) { try draft.validate(profile: owner) }
        #expect(throws: JournalIssue.wrongProfile) { try first.draft.validate(profile: UUID()) }
    }

    @Test func typedObjectsAndDowntimeDoNotRequireAShift() throws {
        var draft = note("")
        #expect(throws: JournalIssue.invalid) { try draft.validate(profile: owner) }
        draft.object = .free("Sample")
        try draft.setDowntime(start: now, seconds: 90_001)
        try draft.validate(profile: owner)
        for invalid in [0.0, -1, .nan, .infinity] {
            #expect(throws: JournalIssue.invalid) { try draft.setDowntime(start: now, seconds: invalid) }
            #expect(draft.downtime?.seconds == 90_001)
        }
        let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: JournalContext(profile: owner))
        var query = JournalQuery(profile: owner, shift: .outside, object: .free("SAMPLE"))
        #expect(try query.page(from: [record], generation: 1, limit: 1, scanLimit: 1).records == [record])
        query.object = .linked(UUID())
        #expect(try query.page(from: [record], generation: 1, limit: 1, scanLimit: 1).records.isEmpty)
    }

    @Test func photoLinksAndTypedValuesRemainInTheirOriginalSchema() throws {
        let file = UUID()
        let photo = FormField(label: "Image", kind: .photo, required: true)
        let count = FormField(label: "Reading", kind: .number(.init(precision: 2)))
        var template = try FormTemplate(profileID: owner, schema: .init(title: "Form", fields: [photo, count]))
        var draft = note("")
        draft.form = try template.makeEntry([.init(fieldID: photo.id, value: .photo(file)),
                                             .init(fieldID: count.id, value: .number(FormNumber("5.01")))],
                                            basedOn: template.current.id)
        var context = JournalContext(profile: owner, templates: [template.id: template])
        #expect(throws: JournalIssue.missingLink) { try JournalRecord(id: UUID(), draft: draft, now: now, in: context) }
        context.files.insert(file)
        let initial = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        let query = JournalQuery(profile: owner, template: template.id, text: "5,01")
        #expect(try query.page(from: [initial], generation: 1, limit: 1, scanLimit: 1).records == [initial])
        template.setArchived(true)
        context.templates[template.id] = template
        #expect(throws: JournalIssue.stale) { try JournalRecord(id: UUID(), draft: draft, now: now, in: context) }
        draft.form = try draft.form?.editing(count.id, to: .number(FormNumber("0")))
        let updated = try initial.applying(.edit(draft), expected: 1, confirmed: true, now: now, in: context)
        #expect(updated.draft.form?.version == initial.draft.form?.version)
        draft.form = nil
        draft.text = "Other"
        #expect(throws: JournalIssue.stale) {
            try updated.applying(.edit(draft), expected: 2, confirmed: true, now: now, in: context)
        }
    }

    @Test func invalidZoneCannotMutateAnExistingDowntime() throws {
        var draft = note("A")
        try draft.setDowntime(start: now, seconds: 42)
        for zone in ["GMT+00:99", "UTC\u{0}BAD"] {
            draft.zone = zone
            let prior = draft
            #expect(throws: JournalIssue.invalid) { try draft.setDowntime(start: now, seconds: 90) }
            #expect(draft == prior)
        }
    }

    @Test func searchMatchesTheUserChoiceButNeverTechnicalHandles() throws {
        let key = try #require(UUID(uuidString: "AAA0A019-0000-4000-8000-000000001111"))
        let photo = FormField(label: "Photo", kind: .photo)
        let option = FormChoice(id: key, label: "Вариант")
        let field = FormField(label: "Choice", kind: .choice([option]))
        let template = try FormTemplate(profileID: owner, schema: .init(title: "Form", fields: [photo, field]))
        let context = JournalContext(profile: owner, files: [key], templates: [template.id: template])
        for answer in [FormAnswer(fieldID: photo.id, value: .photo(key)),
                       FormAnswer(fieldID: field.id, value: .choice(key))] {
            var draft = note("")
            let form = try template.makeEntry([answer], basedOn: template.current.id)
            draft.form = form
            let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
            for term in ["A01", "1111", "ВАРИАНТ"] {
                let query = JournalQuery(profile: owner, text: term)
                let page = try query.page(from: [record], generation: 1, limit: 1, scanLimit: 1)
                #expect(page.records.isEmpty == (term != "ВАРИАНТ" || answer.fieldID == photo.id))
            }
            let table = try FormTable(versions: [form.version])
            let cells = try table.cells(for: form, locale: .current)
            #expect(cells.compactMap { $0 }.contains(where: { $0.contains(key.uuidString) }))
        }
    }

    @Test func cursorIsStableAcrossEqualStampsAndBoundToQueryAndGeneration() throws {
        let ctx = JournalContext(profile: owner)
        var records = try (0..<125).map { _ in
            try JournalRecord(id: UUID(), draft: note("Отметка"), now: now, in: ctx)
        }
        records.sort { JournalQuery.Position($0) < JournalQuery.Position($1) }
        var query = JournalQuery(profile: owner, order: .oldest, text: "ОТМЕТКА")
        let first = try query.page(from: records, generation: 2, limit: 20, scanLimit: 50)
        let cursor = try #require(first.next)
        #expect(first.records == Array(records.prefix(20)))
        #expect(throws: JournalIssue.stale) {
            try query.page(from: records, generation: 3, after: cursor, limit: 20, scanLimit: 50)
        }
        #expect(throws: JournalIssue.invalidOrder) {
            try query.page(from: records, generation: 2, after: cursor, limit: 20, scanLimit: 50)
        }
        let second = try query.page(from: records.dropFirst(20), generation: 2, after: cursor, limit: 105, scanLimit: 105)
        #expect(second.next == nil && first.records + second.records == records)
        query.text = "Other"
        #expect(throws: JournalIssue.stale) {
            try query.page(from: records, generation: 2, after: cursor, limit: 20, scanLimit: 50)
        }
        let empty = try query.page(from: records, generation: 2, limit: 10, scanLimit: 3)
        #expect(empty.records.isEmpty && empty.next?.position == JournalQuery.Position(records[2]))
        let foreign = JournalQuery(profile: UUID())
        #expect(throws: JournalIssue.wrongProfile) {
            try foreign.page(from: records, generation: 2, limit: 1, scanLimit: 1)
        }
    }
}
