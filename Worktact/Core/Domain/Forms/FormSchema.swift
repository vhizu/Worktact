import Foundation

enum FormProblem: Error, Equatable, Sendable {
    case invalidTemplate, duplicateField(UUID), invalidField(UUID)
    case unknownField(UUID), duplicateAnswer(UUID), required(UUID), invalidAnswer(UUID)
    case archived, staleVersion, incompatibleField(UUID), conflictingVersion
}

struct FormChoice: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var label: String

    init(id: UUID = UUID(), label: String) {
        self.id = id
        self.label = label
    }
}

enum FormValue: Codable, Equatable, Sendable {
    case text(String)
    case number(FormNumber)
    case flag(Bool)
    case choice(UUID)
    case date(year: Int, month: Int, day: Int)
    case time(hour: Int, minute: Int, second: Int)
    case dateTime(unixSeconds: Int64, zone: String)
    case photo(UUID)
}

enum FormGregorian {
    static let instants: ClosedRange<Int64> = -62_135_596_800...253_402_300_799

    static func monthLengths(_ year: Int) -> [Int] {
        let leap = year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
        return [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
    }
}

struct FormAnswer: Identifiable, Codable, Equatable, Sendable {
    let fieldID: UUID
    var value: FormValue
    var id: UUID { fieldID }
}

struct FormField: Identifiable, Codable, Equatable, Sendable {
    enum Kind: Codable, Equatable, Sendable {
        case line, paragraph, number(FormNumberRule), flag, choice([FormChoice]), date, time, dateTime, photo
    }

    let id: UUID
    var label: String
    var kind: Kind
    var required: Bool
    var hint: String
    var initial: FormValue?

    init(
        id: UUID = UUID(), label: String, kind: Kind, required: Bool = false,
        hint: String = "", initial: FormValue? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.required = required
        self.hint = hint
        self.initial = initial
    }

    fileprivate func validate() throws {
        guard label.isFormLabel, !hint.utf8.contains(0) else { throw FormProblem.invalidField(id) }
        switch kind {
        case .number(let rule):
            do { try rule.validate() } catch { throw FormProblem.invalidField(id) }
        case .choice(let choices):
            let labels = choices.map { $0.label.formChoiceKey }
            guard !choices.isEmpty, choices.allSatisfy({ $0.label.isFormLabel }),
                  Set(choices.map(\.id)).count == choices.count, Set(labels).count == labels.count
            else { throw FormProblem.invalidField(id) }
        default: break
        }
        if let initial { try validate(initial) }
    }

    func validate(_ value: FormValue) throws {
        switch (kind, value) {
        case (.line, .text(let text)), (.paragraph, .text(let text)):
            if text.utf8.contains(0) || (kind == .line && text.rangeOfCharacter(from: .newlines) != nil) {
                throw FormProblem.invalidAnswer(id)
            }
            if required && !text.hasFormContent {
                throw FormProblem.required(id)
            }
        case (.number(let rule), .number(let number)):
            do { try rule.check(number) } catch { throw FormProblem.invalidAnswer(id) }
        case (.flag, .flag), (.photo, .photo): break
        case (.choice(let choices), .choice(let selected)):
            guard choices.contains(where: { $0.id == selected }) else { throw FormProblem.invalidAnswer(id) }
        case (.date, .date(let year, let month, let day)):
            guard (1...9999).contains(year), (1...12).contains(month) else { throw FormProblem.invalidAnswer(id) }
            let limit = FormGregorian.monthLengths(year)[month - 1]
            guard (1...limit).contains(day) else { throw FormProblem.invalidAnswer(id) }
        case (.time, .time(let hour, let minute, let second)):
            guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second)
            else { throw FormProblem.invalidAnswer(id) }
        case (.dateTime, .dateTime(let seconds, let zone)):
            // Whole UTC seconds for Gregorian years 1 through 9999, plus the original display zone.
            guard FormGregorian.instants.contains(seconds), Self.validZone(zone)
            else { throw FormProblem.invalidAnswer(id) }
        default: throw FormProblem.invalidAnswer(id)
        }
    }

    /// Foundation may silently carry minute 99 into the next hour.
    /// Check explicit offsets before accepting the source identifier for export.
    private static func validZone(_ identifier: String) -> Bool {
        guard !identifier.utf8.contains(0) else { return false }
        let prefix = identifier.prefix(4).uppercased()
        guard ["UTC+", "UTC-", "GMT+", "GMT-"].contains(prefix) else {
            return !identifier.contains(":") && TimeZone(identifier: identifier) != nil
        }
        let offset = identifier.dropFirst(4)
        guard (1...5).contains(offset.utf8.count) else { return false }
        let parts = offset.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return false }
        let hours: Substring
        let minutes: Substring
        if parts.count == 2, parts[1].count == 2 {
            hours = parts[0]
            minutes = parts[1]
        } else if parts.count == 1 {
            hours = offset.count <= 2 ? offset : offset.dropLast(2)
            minutes = offset.count <= 2 ? "00" : offset.suffix(2)
        } else { return false }
        guard (1...2).contains(hours.count), let h = Int(hours), let m = Int(minutes), m < 60,
              h * 60 + m <= 18 * 60, let zone = TimeZone(identifier: identifier) else { return false }
        let seconds = (h * 60 + m) * (prefix.last == "-" ? -60 : 60)
        return zone.secondsFromGMT(for: Date(timeIntervalSince1970: 0)) == seconds
    }

    /// A revision may rename a choice without changing the option's stable identifier.
    func canReceiveValues(from source: FormField) -> Bool {
        guard id == source.id else { return false }
        switch (source.kind, kind) {
        case (.number(let before), .number(let after)): return before.unit == after.unit
        case (.choice, .choice): return true
        default: return source.kind == kind
        }
    }

    fileprivate func duplicate() -> FormField {
        var copy = FormField(label: label, kind: kind, required: required, hint: hint, initial: initial)
        if case .choice(let options) = kind {
            copy.kind = .choice(options.map { option in
                let new = FormChoice(label: option.label)
                if initial == .choice(option.id) { copy.initial = .choice(new.id) }
                return new
            })
        }
        return copy
    }
}

/// Only the draft is mutable. Validation and preview never allocate a journal record.
struct FormDraft: Codable, Equatable, Sendable {
    var title: String
    var notes = ""
    var fields: [FormField]

    var defaults: [FormAnswer] {
        fields.compactMap { field in field.initial.map { FormAnswer(fieldID: field.id, value: $0) } }
    }

    func validate() throws {
        guard title.isFormLabel, !notes.utf8.contains(0), !fields.isEmpty else { throw FormProblem.invalidTemplate }
        var seen = Set<UUID>()
        for field in fields {
            guard seen.insert(field.id).inserted else { throw FormProblem.duplicateField(field.id) }
            try field.validate()
        }
    }

    /// Preserves schema order and rejects duplicate keys even for values decoded from a file.
    func validatedAnswers(_ answers: [FormAnswer]) throws -> [FormAnswer] {
        try validate()
        var indexed = [UUID: FormAnswer]()
        for answer in answers {
            guard indexed.updateValue(answer, forKey: answer.fieldID) == nil
            else { throw FormProblem.duplicateAnswer(answer.fieldID) }
        }
        var ordered = [FormAnswer]()
        for field in fields {
            if let answer = indexed.removeValue(forKey: field.id) {
                try field.validate(answer.value)
                ordered.append(answer)
            } else if field.required {
                throw FormProblem.required(field.id)
            }
        }
        if let unknown = indexed.keys.first { throw FormProblem.unknownField(unknown) }
        return ordered
    }

    func duplicate(titled name: String) -> Self {
        Self(title: name, notes: notes, fields: fields.map { $0.duplicate() })
    }
}

private extension Unicode.Scalar {
    var isFormPadding: Bool {
        if properties.isWhitespace || properties.isDefaultIgnorableCodePoint || value == 0x2800 { return true }
        switch properties.generalCategory {
        case .control, .format, .unassigned: return true
        default: return false
        }
    }
}

extension String {
    var isFormLabel: Bool {
        hasFormContent && !utf8.contains(0) && rangeOfCharacter(from: .newlines) == nil
    }

    fileprivate var hasFormContent: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .enclosingMark, .spacingMark: return false
            default: return !scalar.isFormPadding
            }
        }
    }

    /// Trim scalars rather than graphemes. A trailing joiner may share a grapheme
    /// with a visible letter. Internal emoji sequences and accents must stay intact.
    fileprivate var formChoiceKey: String {
        let scalars = unicodeScalars
        guard let first = scalars.firstIndex(where: { !$0.isFormPadding }),
              let last = scalars.lastIndex(where: { !$0.isFormPadding }) else { return "" }
        return String(scalars[first...last])
    }
}
