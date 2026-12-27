import Foundation

/// Collect distinct snapshots for the selected range, then render one journal entry at a time.
/// Cells are untrusted text. A downstream CSV writer must guard both headings and values.
struct FormTable: Equatable, Sendable {
    struct Column: Codable, Equatable, Sendable {
        let templateID: UUID
        let versionID: UUID
        let fieldID: UUID
        let heading: String
    }

    private struct Revision: Hashable {
        let templateID: UUID
        let number: Int
    }

    private let versions: [UUID: FormVersion]
    private let indexes: [UUID: [UUID: Int]]
    let columns: [Column]

    init<S: Sequence>(versions snapshots: S) throws where S.Element == FormVersion {
        var versions = [UUID: FormVersion]()
        var revisions = Set<Revision>()
        var profiles = [UUID: UUID]()
        var indexes = [UUID: [UUID: Int]]()
        var columns = [Column]()
        for snapshot in snapshots {
            if let known = versions[snapshot.id] {
                guard known == snapshot else { throw FormProblem.conflictingVersion }
                continue
            }
            let key = Revision(templateID: snapshot.templateID, number: snapshot.number)
            if let profile = profiles[key.templateID], profile != snapshot.profileID {
                throw FormProblem.conflictingVersion
            }
            guard revisions.insert(key).inserted else { throw FormProblem.conflictingVersion }
            versions[snapshot.id] = snapshot
            profiles[key.templateID] = snapshot.profileID
            var positions = [UUID: Int]()
            for field in snapshot.schema.fields {
                positions[field.id] = columns.count
                var title = "\(snapshot.schema.title) v\(snapshot.number) · \(field.label)"
                if case .number(let rule) = field.kind, !rule.unit.isEmpty { title += " (\(rule.unit))" }
                title += " [\(snapshot.id.uuidString)/\(field.id.uuidString)]"
                columns.append(Column(
                    templateID: key.templateID, versionID: snapshot.id, fieldID: field.id, heading: title
                ))
            }
            indexes[snapshot.id] = positions
        }
        self.versions = versions
        self.indexes = indexes
        self.columns = columns
    }

    /// Caller supplies localized headings for the common journal columns, including entry ID.
    func cells(for entry: FormEntry, locale: Locale) throws -> [String?] {
        let version = entry.version
        guard versions[version.id] == version, let positions = indexes[version.id]
        else { throw FormProblem.conflictingVersion }
        var result = [String?](repeating: nil, count: columns.count)
        var answers = entry.answers.makeIterator()
        var next = answers.next()
        for field in version.schema.fields {
            guard let answer = next, answer.fieldID == field.id else { continue }
            guard let index = positions[field.id] else { throw FormProblem.conflictingVersion }
            result[index] = try Self.render(answer.value, field: field, locale: locale)
            next = answers.next()
        }
        guard next == nil else { throw FormProblem.conflictingVersion }
        return result
    }

    /// Search user-facing answers. Photo handles and the IDs retained by
    /// CSV to disambiguate choices are not human-entered content.
    static func searchValues(for entry: FormEntry, locale: Locale) throws -> [String] {
        let fields = Dictionary(uniqueKeysWithValues: entry.version.schema.fields.map { ($0.id, $0) })
        return try entry.answers.compactMap { answer in
            guard let field = fields[answer.fieldID] else { throw FormProblem.unknownField(answer.fieldID) }
            switch answer.value {
            case .photo: return nil
            case .flag(let value):
                // Keep machine-readable booleans in CSV only.
                if locale.language.languageCode?.identifier == "en" { return value ? "Yes" : "No" }
                return value ? "Да" : "Нет"
            case .choice(let id):
                guard case .choice(let choices) = field.kind, let option = choices.first(where: { $0.id == id })
                else { throw FormProblem.invalidAnswer(field.id) }
                return option.label
            default: return try render(answer.value, field: field, locale: locale)
            }
        }
    }

    private static func render(_ value: FormValue, field: FormField, locale: Locale) throws -> String {
        switch value {
        case .text(let string): return string
        case .number(let number): return number.display(in: locale)
        case .flag(let flag): return flag ? "true" : "false"
        case .choice(let id):
            guard case .choice(let options) = field.kind, let choice = options.first(where: { $0.id == id })
            else { throw FormProblem.invalidAnswer(field.id) }
            return "\(choice.label) [\(choice.id.uuidString)]"
        case .date(let year, let month, let day):
            return String(format: "%04d-%02d-%02d", year, month, day)
        case .time(let hour, let minute, let second):
            return String(format: "%02d:%02d:%02d", hour, minute, second)
        case .dateTime(let seconds, let zone):
            return "\(try utcLabel(seconds, fieldID: field.id)) [\(zone)]"
        case .photo(let id): return id.uuidString
        }
    }

    /// Some Foundation formatters switch to Julian dates before 1582.
    /// Format the absolute UTC stamp in the same proleptic Gregorian calendar as date fields.
    private static func utcLabel(_ seconds: Int64, fieldID: UUID) throws -> String {
        guard FormGregorian.instants.contains(seconds) else { throw FormProblem.invalidAnswer(fieldID) }
        let elapsed = seconds - FormGregorian.instants.lowerBound
        let days = Int(elapsed / 86_400)
        let time = Int(elapsed % 86_400)
        func start(_ year: Int) -> Int {
            let n = year - 1
            return 365 * n + n / 4 - n / 100 + n / 400
        }
        var year = 1
        var end = 10_000
        while year + 1 < end {
            let middle = (year + end) / 2
            if start(middle) <= days { year = middle } else { end = middle }
        }
        var index = days - start(year)
        for (month, length) in FormGregorian.monthLengths(year).enumerated() {
            if index < length {
                return String(
                    format: "%04d-%02d-%02dT%02d:%02d:%02dZ",
                    year, month + 1, index + 1, time / 3600, time / 60 % 60, time % 60
                )
            }
            index -= length
        }
        throw FormProblem.invalidAnswer(fieldID)
    }
}
