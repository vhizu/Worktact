import Foundation

/// The store streams current heads in (occurred, UUID) order, starting strictly
/// after the cursor. Search and pagination operate on the same read generation.
struct JournalQuery: Equatable, Sendable {
    enum Order: Sendable { case newest, oldest }
    enum Shift: Equatable, Sendable { case any, outside, linked(UUID) }
    enum ObjectFilter: Equatable, Sendable { case any, none, free(String), linked(UUID) }

    let profile: UUID
    var order = Order.newest
    var shift = Shift.any
    var range: IntervalSet?
    var category: UUID?
    var object = ObjectFilter.any
    var template: UUID?
    var text = ""
    var locale = Locale(identifier: "ru_RU")

    struct Position: Comparable, Sendable {
        let occurred: Date
        let id: UUID
        init(_ record: JournalRecord) { occurred = record.draft.occurred; id = record.id }
        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.occurred != rhs.occurred { return lhs.occurred < rhs.occurred }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    struct Cursor: Equatable, Sendable {
        let position: Position
        fileprivate let generation: Int
        fileprivate let query: JournalQuery
    }

    struct Page: Equatable, Sendable {
        let records: [JournalRecord]
        let next: Cursor?
    }

    private func folded(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: locale)
            .precomposedStringWithCanonicalMapping
    }

    private func matches(_ item: JournalRecord, needle: String) throws -> Bool {
        let value = item.draft
        guard !item.deleted, range?.contains(value.occurred) != false else { return false }
        if let category, category != value.category?.id { return false }
        if let template, template != value.form?.version.templateID { return false }
        switch shift {
        case .any: break
        case .outside: if value.shift != nil { return false }
        case .linked(let id): if value.shift != id { return false }
        }
        switch object {
        case .any: break
        case .none: if value.object != nil { return false }
        case .linked(let id): if value.object?.reference?.id != id { return false }
        case .free(let text):
            guard case .free(let name) = value.object, folded(name) == folded(text) else { return false }
        }
        if needle.isEmpty { return true }
        let names = [value.title, value.text, value.category?.title, value.object?.title,
                     value.object?.reference?.assetCode, value.form?.version.schema.title]
        // A short query like "a" must not match most UUIDs.
        if names.compactMap({ $0 }).contains(where: { folded($0).contains(needle) }) { return true }
        for linked in [value.object?.reference, value.category].compactMap({ $0 }) {
            let caption = folded(linked.caption)
            if caption.contains(needle) { return true }
            let prefix = needle.hasPrefix("#") ? String(needle.dropFirst()) : needle
            if prefix.utf8.count >= 8 {
                let full = folded(linked.id.uuidString)
                if full.hasPrefix(prefix) { return true }
                if prefix.hasPrefix(String(full.prefix(8))),
                   prefix == folded(full + " · " + linked.caption) ||
                    prefix == folded(String(full.prefix(8)) + " · " + linked.caption) { return true }
            }
        }
        if let entry = value.form {
            let values = try FormTable.searchValues(for: entry, locale: locale)
            for value in values where folded(value).contains(needle) { return true }
        }
        return false
    }

    /// A bounded scan can return an empty page with a continuation. The caller
    /// must keep the continuation until the source is exhausted or cancelled.
    func page<S: Sequence>(from stream: S, generation: Int, after cursor: Cursor? = nil,
                           limit: Int, scanLimit: Int) throws -> Page where S.Element == JournalRecord {
        guard limit > 0, scanLimit > 0, generation >= 0 else { throw JournalIssue.invalid }
        if let cursor, cursor.query != self || cursor.generation != generation { throw JournalIssue.stale }
        let needle = folded(text)
        var position = cursor?.position
        var rows = [JournalRecord]()
        var scanned = 0
        for record in stream {
            try Task.checkCancellation()
            guard record.profile == profile else { throw JournalIssue.wrongProfile }
            let current = Position(record)
            if let position {
                guard order == .oldest ? current > position : current < position else { throw JournalIssue.invalidOrder }
            }
            if let position, scanned == scanLimit || rows.count == limit {
                return Page(records: rows, next: Cursor(position: position, generation: generation, query: self))
            }
            scanned += 1
            position = current
            if try matches(record, needle: needle) { rows.append(record) }
        }
        return Page(records: rows, next: nil)
    }
}
