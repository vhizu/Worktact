import Foundation

/// One row per matching journal head. File cells hold archive UUIDs, never paths or image data.
struct JournalCSV {
    private typealias Field = CSVRows.Field
    private static let columns = [
        "record_id", "profile_id", "record_revision", "occurred_utc", "zone", "created_utc", "modified_utc",
        "shift_id", "category_id", "category_revision", "category_title",
        "object_code", "object_kind", "object_id", "object_revision", "object_title", "title", "text",
        "downtime_seconds", "downtime_start_utc", "downtime_end_exclusive_utc", "downtime_ms", "attachment_ids",
        "entry_id", "template_id", "template_title", "version_id", "version_number"
    ]

    /// The convenience API is for small reports. Larger files can be streamed to a staging file.
    static let maximumBytes = 32 * 1024 * 1024

    @concurrent static func export(
        query: JournalQuery, generation: Int, gateway: any WorkspaceGateway
    ) async throws -> Data {
        var buffer = Data()
        try await write(query, generation: generation, gateway: gateway, limit: maximumBytes) { chunk in
            guard chunk.count <= maximumBytes - buffer.count else { throw StoreFailure.tooLarge }
            buffer.append(chunk)
        }
        return buffer
    }

    /// Appends a UTF-8 header followed by complete records. Retains only a bounded gateway page,
    /// distinct form schemas and a compact ID-to-revision index across reads. Publish the staging
    /// file only on successful return. Discard it on any error, including a stale generation.
    @concurrent static func export(
        query: JournalQuery, generation: Int, gateway: any WorkspaceGateway,
        append: @Sendable (Data) throws -> Void
    ) async throws {
        try await write(query, generation: generation, gateway: gateway, limit: nil, append: append)
    }

    private static func write(
        _ query: JournalQuery, generation: Int, gateway: any WorkspaceGateway,
        limit: Int?, append: (Data) throws -> Void
    ) async throws {
        guard generation >= 0 else { throw JournalIssue.invalid }
        var layout = Layout()
        var pending = [UUID: Int]()
        try await scan(query, generation: generation, gateway: gateway) { record in
            guard pending.updateValue(record.revision, forKey: record.id) == nil else {
                throw JournalIssue.invalidOrder
            }
            try layout.include(record, limit: limit)
        }
        try Task.checkCancellation()
        if let limit, !pending.isEmpty {
            // Every row needs a delimiter even for each absent version-specific field.
            guard layout.columnCount <= (limit - layout.minimumBytes) / pending.count else {
                throw StoreFailure.tooLarge
            }
        }
        let table = try FormTable(versions: layout.versions)
        let rows = try CSVRows(columns: columns + table.columns.map(\.heading))
        try Task.checkCancellation()
        try append(rows.header)

        // Each (record ID, revision) is immutable. Consume every selected head exactly once
        // even if the gateway splits the second pass into differently sized pages.
        try await scan(query, generation: generation, gateway: gateway) { record in
            guard pending.removeValue(forKey: record.id) == record.revision else { throw JournalIssue.stale }
            let fields = try fields(for: record, table: table, locale: query.locale)
            let bytes = try rows.record(fields)
            try Task.checkCancellation()
            try append(bytes)
        }
        try Task.checkCancellation()
        guard pending.isEmpty else { throw JournalIssue.stale }
    }

    private struct Layout {
        private(set) var versions = [FormVersion]()
        private(set) var columnCount = 0
        private(set) var minimumBytes = 0
        // A single header expands the title once per column before any
        // streaming callback can run. Bound its escaped size in both modes.
        private var headingBudget = 8 * 1024 * 1024
        private var indices = [UUID: Int]()

        mutating func include(_ record: JournalRecord, limit: Int?) throws {
            let draft = record.draft
            if let limit {
                // Reject oversized selections before building an in-memory report or
                // expanding a long template title once for every heading.
                minimumBytes += 2 * 36 + 3 * 24 + draft.title.utf8.count + draft.text.utf8.count
                minimumBytes += (draft.category?.title.utf8.count ?? 0) + (draft.object?.title.utf8.count ?? 0)
                minimumBytes += 36 * draft.files.count
                minimumBytes += draft.object?.reference?.assetCode?.utf8.count ?? 0
                if let form = draft.form {
                    minimumBytes += form.version.schema.title.utf8.count
                    for answer in form.answers {
                        if case .text(let value) = answer.value { minimumBytes += value.utf8.count }
                        if case .number(let value) = answer.value { minimumBytes += value.spelling.utf8.count }
                    }
                }
                guard minimumBytes <= limit else { throw StoreFailure.tooLarge }
            }
            guard let version = draft.form?.version else { return }
            if let index = indices[version.id] {
                guard versions[index] == version else { throw FormProblem.conflictingVersion }
                return
            }
            let titleBytes = version.schema.title.utf8.count
            for field in version.schema.fields {
                try Task.checkCancellation()
                var size = titleBytes + field.label.utf8.count
                if case .number(let rule) = field.kind { size += rule.unit.utf8.count }
                // Worst case every input character is quoted. The rest is
                // two UUIDs, the version number, punctuation and separators.
                guard size <= (headingBudget - 128) / 2, headingBudget >= 128 else { throw StoreFailure.tooLarge }
                headingBudget -= 2 * size + 128
                if let limit {
                    minimumBytes += size + 2 * 36
                    guard minimumBytes <= limit else { throw StoreFailure.tooLarge }
                }
            }
            indices[version.id] = versions.count
            columnCount += version.schema.fields.count
            versions.append(version)
        }
    }

    /// Reapply the query to returned rows. An empty match set can still advance the scan.
    /// Validate each continuation before handing it back, without retaining a page history.
    private static func scan(
        _ query: JournalQuery, generation: Int, gateway: any WorkspaceGateway,
        visit: (JournalRecord) throws -> Void
    ) async throws {
        var cursor: JournalQuery.Cursor?
        repeat {
            try Task.checkCancellation()
            let page = try await gateway.page(query, after: cursor, generation: generation)
            try Task.checkCancellation()
            let checked = try query.page(from: page.records, generation: generation, after: cursor,
                                         limit: .max, scanLimit: .max)
            guard checked.records.count == page.records.count else { throw JournalIssue.invalid }
            if let next = page.next {
                _ = try query.page(from: [JournalRecord](), generation: generation, after: next, limit: 1, scanLimit: 1)
                if let prior = cursor?.position {
                    guard query.order == .oldest ? next.position > prior : next.position < prior else {
                        throw JournalIssue.invalidOrder
                    }
                }
                if let last = page.records.last {
                    let position = JournalQuery.Position(last)
                    guard query.order == .oldest ? next.position >= position : next.position <= position else {
                        throw JournalIssue.invalidOrder
                    }
                }
            }
            for record in page.records {
                try Task.checkCancellation()
                try visit(record)
            }
            cursor = page.next
        } while cursor != nil
    }

    private static func fields(for record: JournalRecord, table: FormTable, locale: Locale) throws -> [Field] {
        func id(_ value: UUID?) -> Field { value.map { .text($0.uuidString) } ?? .empty }
        func revision(_ value: Int?) -> Field { value.map { .integer(Int64($0)) } ?? .empty }
        let draft = record.draft
        let category = draft.category
        let object = draft.object?.reference
        let kind: Field = switch draft.object {
        case .selected: .text("selected")
        case .free: .text("free")
        case nil: .empty
        }
        var result: [Field] = [
            id(record.id), id(record.profile), revision(record.revision),
            .text(try CSVRows.timestamp(draft.occurred)), .text(draft.zone),
            .text(try CSVRows.timestamp(record.created)), .text(try CSVRows.timestamp(record.modified)),
            id(draft.shift), id(category?.id), revision(category?.revision), category.map { .text($0.title) } ?? .empty,
            object?.assetCode.map(Field.text) ?? .empty,
            kind, id(object?.id), revision(object?.revision), draft.object.map { .text($0.title) } ?? .empty,
            .text(draft.title), .text(draft.text)
        ]
        if let span = draft.downtime {
            let duration = try PayClock.instant(span.end) - PayClock.instant(span.start)
            guard duration >= 0 else { throw JournalIssue.invalid }
            // Keep the original positive duration even when both endpoints
            // fall on the same millisecond in the UTC reporting grid.
            result += [.text(String(span.seconds)), .text(try CSVRows.timestamp(span.start)),
                       .text(try CSVRows.timestamp(span.end)), .integer(duration)]
        } else {
            result += [.empty, .empty, .empty, .empty]
        }
        result.append(draft.files.isEmpty ? .empty : .text(draft.files.map(\.uuidString).joined(separator: ";")))
        if let entry = draft.form {
            let version = entry.version
            result += [id(entry.id), id(version.templateID), .text(version.schema.title),
                       id(version.id), revision(version.number)]
            let cells = try table.cells(for: entry, locale: locale)
            for value in cells { result.append(value.map(Field.text) ?? .empty) }
        } else {
            result += Array(repeating: .empty, count: 5 + table.columns.count)
        }
        return result
    }
}
