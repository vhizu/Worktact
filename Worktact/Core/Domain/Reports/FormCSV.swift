import Foundation

/// Build the column layout once for the chosen journal query. Feed entries
/// from the very same read snapshot. Files and access permissions stay outside.
struct FormCSV {
    private let table: FormTable
    private let rows: CSVRows
    private let locale: Locale

    init<S: Sequence>(versions: S, locale: Locale) throws where S.Element == FormVersion {
        let table = try FormTable(versions: versions)
        self.table = table
        self.locale = locale
        rows = try CSVRows(columns: [
            "entry_id", "profile_id", "template_id", "version_id", "revision", "recorded_utc"
        ] + table.columns.map(\.heading))
    }

    var header: Data { rows.header }

    func record(_ entry: FormEntry, recorded: Date) throws -> Data {
        try Task.checkCancellation()
        let version = entry.version
        guard WorkCalendar(timeZone: .gmt).localDay(containing: recorded) != nil else { throw StoreFailure.invalid }
        let stamp = recorded.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        var fields: [CSVRows.Field] = [
            .text(entry.id.uuidString), .text(version.profileID.uuidString), .text(version.templateID.uuidString),
            .text(version.id.uuidString), .integer(Int64(version.number)), .text(stamp)
        ]
        let values = try table.cells(for: entry, locale: locale)
        fields.reserveCapacity(fields.count + values.count)
        for value in values {
            if let value { fields.append(.text(value)) }
            else { fields.append(.empty) }
        }
        return try rows.record(fields)
    }
}
