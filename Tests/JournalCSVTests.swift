import Foundation
import Synchronization
import Testing
@testable import Worktact

/// A scripted reader also permits malformed responses to exercise the export boundary.
actor JournalCSVSource: WorkspaceGateway {
    private let expected: JournalQuery
    private let pages: [JournalQuery.Page]
    private(set) var reads = 0

    init(_ query: JournalQuery, _ pages: [JournalQuery.Page]) {
        expected = query
        self.pages = pages
    }

    func page(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) throws -> JournalQuery.Page {
        guard query == expected, generation == 7, reads < pages.count,
              after == (reads == 0 ? nil : pages[reads - 1].next) else { throw StoreFailure.damaged }
        defer { reads += 1 }
        return pages[reads]
    }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) throws -> WorkspaceSnapshot {
        throw StoreFailure.invalid
    }
}

struct JournalCSVTests {
    private let owner = UUID()
    private let now = Date(timeIntervalSince1970: 0)

    private func note(_ text: String, at seconds: Double, id: UUID = UUID(), profile: UUID? = nil) throws -> JournalRecord {
        let draft = JournalDraft(occurred: now.addingTimeInterval(seconds), zone: "UTC", text: text)
        return try JournalRecord(id: id, draft: draft, now: now, in: JournalContext(profile: profile ?? owner))
    }

    private func end(_ rows: [JournalRecord]) -> JournalQuery.Page {
        .init(records: rows, next: nil)
    }

    @Test func objectCodeIsSearchableAndQuotedAsUserText() async throws {
        let detail = JournalItem.Detail(title: "Box", assetCode: "=X9,\"0\"")
        let item = try JournalItem(id: UUID(), profile: owner, kind: .object, detail: detail)
        let draft = JournalDraft(occurred: now, zone: "UTC", object: .selected(item.reference), title: "Test")
        let record = try JournalRecord(id: UUID(), draft: draft, now: now,
                                       in: JournalContext(profile: owner, catalog: [item.id: item]))
        for term in ["x9", item.id.uuidString, String(item.id.uuidString.prefix(8)).lowercased()] {
            let query = JournalQuery(profile: owner, text: term)
            let csv = try await export(query, [end([record]), end([record])])
            #expect(csv.contains("\"object_code\",\"object_kind\""))
            #expect(csv.contains("\"'=X9,\"\"0\"\"\",\"selected\",\"\(item.id)\""))
        }
    }

    private func export(_ query: JournalQuery, _ pages: [JournalQuery.Page]) async throws -> String {
        let reader = JournalCSVSource(query, pages)
        let data = try await JournalCSV.export(query: query, generation: 7, gateway: reader)
        #expect(await reader.reads == pages.count)
        return String(decoding: data, as: UTF8.self)
    }

    @Test func bothPassesFollowEmptyContinuationsAndHonorTheSameHalfOpenFilter() async throws {
        let span = try #require(WorkInterval(start: now, end: now.addingTimeInterval(5)))
        let query = JournalQuery(profile: owner, order: .oldest, shift: .outside, range: IntervalSet([span]), text: "OK")
        let rows = try [note("ok before", at: -1), note("unrelated", at: 0), note("ok first", at: 1),
                        note("other", at: 2), note("ok last", at: 4), note("ok after", at: 5)]
        let first = try query.page(from: rows, generation: 7, limit: 1, scanLimit: 2)
        let second = try query.page(from: rows.dropFirst(2), generation: 7, after: first.next, limit: 1, scanLimit: 1)
        let third = try query.page(from: rows.dropFirst(3), generation: 7, after: second.next, limit: 1, scanLimit: 1)
        let last = try query.page(from: rows.dropFirst(4), generation: 7, after: third.next, limit: 2, scanLimit: 2)
        #expect(first.records.isEmpty && third.records.isEmpty && third.next != nil)
        let index = try query.page(from: rows, generation: 7, limit: 10, scanLimit: 10)
        for script in [[index, first, second, third, last], [first, second, third, last, index]] {
            let csv = try await export(query, script)
            let lines = csv.components(separatedBy: "\r\n")
            try #require(lines.count == 4)
            #expect(lines[0].hasPrefix("\"record_id\",\"profile_id\""))
            #expect(lines[1].hasPrefix("\"\(rows[2].id.uuidString)\""))
            #expect(lines[2].hasPrefix("\"\(rows[4].id.uuidString)\""))
            #expect(lines[3].isEmpty)
        }
    }

    @Test func allJournalMetadataIsQuotedAndDowntimeUsesUTCAndMillisecondBoundaries() async throws {
        let object = try JournalItem(id: UUID(), profile: owner, kind: .object, detail: .init(title: "=Machine"), revision: 3)
        let category = try JournalItem(id: UUID(), profile: owner, kind: .category, detail: .init(title: "@Stop"), revision: 2)
        let shift = UUID(), a = UUID(), b = UUID()
        let context = JournalContext(profile: owner, catalog: [object.id: object, category.id: category],
                                     shifts: [shift], files: [a, b])
        var draft = JournalDraft(occurred: now, zone: "Europe/Paris", shift: shift, category: category.reference,
                                 object: .selected(object.reference), title: " +1", files: [a, b])
        try draft.setDowntime(start: now.addingTimeInterval(-0.25), seconds: 60.5)
        let initial = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        draft.text = "\u{200B}＝A,\"test\"\r\nB"
        let record = try initial.applying(.edit(draft), expected: 1, confirmed: true,
                                          now: now.addingTimeInterval(3), in: context)
        let query = JournalQuery(profile: owner, shift: .linked(shift), category: category.id, object: .linked(object.id))
        let csv = try await export(query, [end([record]), end([record])])
        #expect(csv.contains("\"\(record.id)\",\"\(owner)\",2,\"1970-01-01T00:00:00.000Z\",\"Europe/Paris\""))
        #expect(csv.contains("\"1970-01-01T00:00:03.000Z\",\"\(shift)\",\"\(category.id)\",2,\"'@Stop\""))
        #expect(csv.contains("\"selected\",\"\(object.id)\",3,\"'=Machine\",\"' +1\",\"'\u{200B}＝A,\"\"test\"\"\r\nB\""))
        #expect(csv.hasSuffix("\"1969-12-31T23:59:59.750Z\",\"1970-01-01T00:01:00.250Z\",60500,\"\(a);\(b)\",,,,,\r\n"))
    }

    @Test func flagAnswersUseJournalLanguageAndKeepPortableCSV() async throws {
        let field = FormField(label: "A", kind: .flag)
        let template = try FormTemplate(profileID: owner, schema: .init(title: "B", fields: [field]))
        let context = JournalContext(profile: owner, templates: [template.id: template])
        for value in [false, true] {
            let entry = try template.makeEntry([.init(fieldID: field.id, value: .flag(value))], basedOn: template.current.id)
            let draft = JournalDraft(occurred: now, zone: "UTC", form: entry)
            let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
            for (language, yes, no) in [("ru_RU", "Да", "Нет"), ("en_US", "Yes", "No")] {
                let locale = Locale(identifier: language)
                let label = value ? yes : no
                #expect(try FormTable.searchValues(for: entry, locale: locale) == [label])
                var query = JournalQuery(profile: owner, text: label.lowercased(), locale: locale)
                let matches = try query.page(from: [record], generation: 1, limit: 1, scanLimit: 1)
                #expect(matches.records == [record])
                let csv = try await export(query, [matches, matches])
                #expect(csv.hasSuffix("\"\(value)\"\r\n"))
                query.text = value ? no : yes
                #expect(try query.page(from: [record], generation: 1, limit: 1, scanLimit: 1).records.isEmpty)
            }
        }
    }

    @Test func sameLabelsRenamesAndBlankAnswersStayInSeparateHistoricalColumns() async throws {
        let number = FormField(label: "X", kind: .number(.init(precision: 2, signed: true, unit: "m")))
        let flag = FormField(label: "X", kind: .flag)
        let photo = FormField(label: "Image", kind: .photo)
        let text = FormField(label: "Note", kind: .paragraph)
        let file = UUID()
        var schema = FormDraft(title: "=Form", fields: [number, flag, photo, text])
        var template = try FormTemplate(profileID: owner, schema: schema)
        let old = template.current
        func row(_ answers: [FormAnswer], at seconds: Double) throws -> JournalRecord {
            let form = try template.makeEntry(answers, basedOn: template.current.id)
            let draft = JournalDraft(occurred: now.addingTimeInterval(seconds), zone: "UTC", form: form)
            let context = JournalContext(profile: owner, files: [file], templates: [template.id: template])
            return try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        }
        let first = try row([.init(fieldID: number.id, value: .number(FormNumber("+0.10"))),
                             .init(fieldID: flag.id, value: .flag(false)), .init(fieldID: photo.id, value: .photo(file)),
                             .init(fieldID: text.id, value: .text("=1+1"))], at: 3)
        schema.fields = [number]
        schema.fields[0].label = "Y"
        try template.publish(schema, basedOn: old.id)
        let second = try row([.init(fieldID: number.id, value: .number(FormNumber("0")))], at: 2)
        let blank = try row([], at: 1)
        let note = try note("plain", at: 0)
        let query = JournalQuery(profile: owner, locale: Locale(identifier: "ru_RU"))
        let all = [first, second, blank, note]
        let firstPage = try query.page(from: all, generation: 7, limit: 1, scanLimit: 1)
        let csv = try await export(query, [firstPage, end(Array(all.dropFirst())), end(all)])
        let rows = csv.components(separatedBy: "\r\n")
        try #require(rows.count == 6)
        #expect(rows[0].contains("\"'=Form v1 · X (m) [\(old.id)/\(number.id)]\""))
        #expect(rows[0].contains("\"'=Form v1 · X [\(old.id)/\(flag.id)]\""))
        #expect(rows[0].hasSuffix("\"'=Form v2 · Y (m) [\(template.current.id)/\(number.id)]\""))
        #expect(rows[1].hasSuffix("\"\(old.id)\",1,\"'+0,10\",\"false\",\"\(file)\",\"'=1+1\","))
        #expect(rows[2].hasSuffix("\"\(template.current.id)\",2,,,,,\"0\""))
        let blankID = try #require(blank.draft.form?.id)
        #expect(rows[3].hasSuffix("\"\(blankID)\",\"\(template.id)\",\"'=Form\",\"\(template.current.id)\",2,,,,,"))
        #expect(rows[0].contains("\"downtime_seconds\",\"downtime_start_utc\""))
        #expect(rows[4].hasSuffix("\"plain\",,,,,,,,,,,,,,,"))
        #expect(rows[4].split(separator: ",", omittingEmptySubsequences: false).count ==
                rows[0].split(separator: ",", omittingEmptySubsequences: false).count)
    }

    @Test func rejectUnexpectedOwnersDeletedRowsAndRowsOutsideTheQueryOnEitherPass() async throws {
        let query = JournalQuery(profile: owner, text: "match")
        let row = try note("match", at: 1)
        let foreign = try note("match", at: 0, profile: UUID())
        let deleted = try row.applying(.delete, expected: 1, confirmed: true, now: now, in: JournalContext(profile: owner))
        for prefix in [[], [end([row])]] {
            await #expect(throws: JournalIssue.wrongProfile) { try await export(query, prefix + [end([foreign])]) }
            for invalid in [deleted, try note("other", at: 0)] {
                await #expect(throws: JournalIssue.invalid) { try await export(query, prefix + [end([invalid])]) }
            }
        }
    }

    @Test func rejectStaleOrRepeatedCursorAndDuplicateHeadsAcrossPages() async throws {
        let query = JournalQuery(profile: owner)
        let rows = try [note("A", at: 1), note("B", at: 0)]
        let page = try query.page(from: rows, generation: 7, limit: 1, scanLimit: 1)
        let stale = try query.page(from: rows, generation: 6, limit: 1, scanLimit: 1)
        await #expect(throws: JournalIssue.stale) { try await export(query, [stale]) }
        let different = JournalQuery(profile: owner, text: "missing")
        let wrongQuery = try different.page(from: rows, generation: 7, limit: 1, scanLimit: 1)
        await #expect(throws: JournalIssue.stale) { try await export(query, [end(rows), wrongQuery]) }
        let behind = JournalQuery.Page(records: rows, next: page.next)
        await #expect(throws: JournalIssue.invalidOrder) { try await export(query, [behind]) }
        let stalled = JournalQuery.Page(records: [], next: page.next)
        await #expect(throws: JournalIssue.invalidOrder) { try await export(query, [page, stalled]) }
        let duplicate = try note("moved", at: -1, id: rows[0].id)
        await #expect(throws: JournalIssue.invalidOrder) { try await export(query, [page, end([duplicate])]) }
        await #expect(throws: JournalIssue.invalidOrder) { try await export(query, [end(rows.reversed())]) }
    }

    @Test func conflictingSchemasCannotShareAColumnOnEitherPass() async throws {
        let schema = FormDraft(title: "Fixture", fields: [FormField(label: "OldLabel", kind: .flag)])
        let template = try FormTemplate(profileID: owner, schema: schema)
        let context = JournalContext(profile: owner, templates: [template.id: template])
        let entry = try template.makeEntry([], basedOn: template.current.id)
        let draft = JournalDraft(occurred: now, zone: "UTC", form: entry)
        let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
        let raw = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        let changed = raw.replacingOccurrences(of: "OldLabel", with: "NewLabel")
        let alias = try JSONDecoder().decode(JournalRecord.self, from: Data(changed.utf8))
        let query = JournalQuery(profile: owner)
        await #expect(throws: FormProblem.conflictingVersion) {
            try await export(query, [end([record]), end([alias])])
        }
        var other = draft
        other.occurred = now.addingTimeInterval(1)
        let first = try JournalRecord(id: UUID(), draft: other, now: now, in: context)
        await #expect(throws: FormProblem.conflictingVersion) {
            try await export(query, [end([first, alias])])
        }
    }

    @Test func readerFailureAfterWritingOneRecordDoesNotReturnAPartialDocument() async throws {
        let query = JournalQuery(profile: owner)
        let rows = try [note("A", at: 2), note("B", at: 1)]
        let partial = try query.page(from: rows, generation: 7, limit: 1, scanLimit: 1)
        let gateway = JournalCSVSource(query, [end(rows), partial])
        await #expect(throws: StoreFailure.damaged) {
            try await JournalCSV.export(query: query, generation: 7, gateway: gateway)
        }
        #expect(await gateway.reads == 2)
    }

    @Test func refuseMissingExtraReplacedAndRevisedHeadsEvenWithSameGeneration() async throws {
        let query = JournalQuery(profile: owner)
        let a = try note("A", at: 2), b = try note("B", at: 1), c = try note("C", at: 0)
        var replacement = a.draft
        replacement.text = "Updated"
        let edited = try a.applying(.edit(replacement), expected: 1, confirmed: true,
                                    now: now, in: JournalContext(profile: owner))
        for changed in [[a], [a, b, c], [a, c], [edited, b]] {
            await #expect(throws: JournalIssue.stale) { try await export(query, [end([a, b]), end(changed)]) }
        }
        let empty = try await export(query, [end([]), end([])])
        #expect(empty.components(separatedBy: "\r\n").count == 2)
    }

    @Test func streamingMatchesBufferedAndPropagatesWriteFailureAndFinalCancellation() async throws {
        let query = JournalQuery(profile: owner, object: .free("SAMPLE"))
        let draft = JournalDraft(occurred: now, zone: "UTC", object: .free("Sample"), title: "A")
        let record = try JournalRecord(id: UUID(), draft: draft, now: now, in: JournalContext(profile: owner))
        let pages = [end([record]), end([record])]
        let expected = try await export(query, pages)
        #expect(expected.contains("\"free\",,,\"Sample\""))
        let chunks = Mutex([Data]())
        try await JournalCSV.export(query: query, generation: 7, gateway: JournalCSVSource(query, pages)) { data in
            chunks.withLock { $0.append(data) }
        }
        let parts = chunks.withLock { $0 }
        #expect(parts.count == 2)
        #expect(String(decoding: parts.joined(), as: UTF8.self) == expected)
        await #expect(throws: StoreFailure.unsupported) {
            try await JournalCSV.export(query: query, generation: 7, gateway: JournalCSVSource(query, pages)) { bytes in
                if bytes == parts.last { throw StoreFailure.unsupported }
            }
        }
        let task = Task {
            try await JournalCSV.export(query: query, generation: 7, gateway: JournalCSVSource(query, pages)) { bytes in
                if bytes == parts.last { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func downtimeShorterThanOneTickKeepsItsPositiveDuration() async throws {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        var draft = JournalDraft(occurred: start, zone: "UTC", text: "Short")
        try draft.setDowntime(start: start, seconds: 0.0004)
        let span = try #require(draft.downtime)
        let row = try JournalRecord(id: UUID(), draft: draft, now: start, in: JournalContext(profile: owner))
        let csv = try await export(JournalQuery(profile: owner), [end([row]), end([row])])
        let stamp = try CSVRows.timestamp(start)
        #expect(csv.contains("\"downtime_seconds\""))
        #expect(csv.contains("\"\(span.seconds)\",\"\(stamp)\",\"\(stamp)\",0,"))
    }

    @Test func streamedExportAlsoRejectsAnOversizeHeaderBeforeExpandingIt() async throws {
        let query = JournalQuery(profile: owner)
        let row = try oversizeRecord()
        let source = JournalCSVSource(query, [end([row]), end([row])])
        await #expect(throws: StoreFailure.tooLarge) {
            try await JournalCSV.export(query: query, generation: 7, gateway: source) { _ in
                Issue.record("Oversized layout reached the writer")
            }
        }
        #expect(await source.reads == 1)
    }

    private func oversizeRecord() throws -> JournalRecord {
        let fields = (0..<1025).map { _ in FormField(label: "x", kind: .flag) }
        let schema = FormDraft(title: String(repeating: "T", count: 32_768), fields: fields)
        let template = try FormTemplate(profileID: owner, schema: schema)
        let context = JournalContext(profile: owner, templates: [template.id: template])
        let entry = try template.makeEntry([], basedOn: template.current.id)
        let draft = JournalDraft(occurred: now, zone: "UTC", form: entry)
        return try JournalRecord(id: UUID(), draft: draft, now: now, in: context)
    }

    @Test func bufferedExportRejectsAnOversizeHeaderBeforeExpandingIt() async throws {
        let record = try oversizeRecord()
        await #expect(throws: StoreFailure.tooLarge) {
            try await export(JournalQuery(profile: owner), [end([record])])
        }
    }
}
