import Foundation

extension FormEntry {
    /// Rebuild from the saved value rather than trusting replacements for
    /// answered fields. Only previously empty fields may bring new answers.
    func checkedTransfer(to target: FormTemplate, confirmedVersion: UUID, proposed: FormEntry) throws -> Self {
        guard proposed.id == id, proposed.version == target.current else { throw JournalIssue.stale }
        let existing = Set(answers.map(\.fieldID))
        let additions = proposed.answers.filter { !existing.contains($0.fieldID) }
        let result = try migrating(to: target, confirmedVersion: confirmedVersion, additions: additions)
        guard result == proposed else { throw JournalIssue.stale }
        return result
    }
}

/// A transfer is independent of the ordinary record editor. Reusing a field
/// label never moves an answer. New defaults, including photos, are not answers.
struct WorkspaceFormTransfer: Identifiable, Sendable {
    let previous: JournalRecord
    let source: FormEntry
    let target: FormTemplate
    let originals: [UUID: FormField]
    let retained: [UUID: FormValue]
    let incompatible: [FormField]
    private let destinations: [UUID: FormField]
    private var inputs = [UUID: FormInputValue]()
    private(set) var issues = [UUID: FormInputIssue]()
    private(set) var confirmedVersion: UUID?

    var id: UUID { target.current.id }
    var canConfirm: Bool { incompatible.isEmpty && issues.isEmpty }
    var ready: Bool { canConfirm && confirmedVersion == id }
    var modified: Bool { !inputs.isEmpty || confirmedVersion != nil }

    init(previous: JournalRecord, target: FormTemplate) throws {
        guard let entry = previous.draft.form, !previous.deleted, !target.archived,
              entry.version.profileID == previous.profile, previous.profile == target.current.profileID,
              entry.version.templateID == target.id, entry.version.number < target.current.number,
              entry.version.id != target.current.id else { throw JournalIssue.stale }
        self.previous = previous
        self.source = entry
        self.target = target
        originals = Dictionary(uniqueKeysWithValues: entry.version.schema.fields.map { ($0.id, $0) })
        let answers = Dictionary(uniqueKeysWithValues: entry.answers.map { ($0.fieldID, $0.value) })
        retained = answers
        let fields = Dictionary(uniqueKeysWithValues: target.current.schema.fields.map { ($0.id, $0) })
        destinations = fields
        incompatible = entry.version.schema.fields.filter { old in
            guard let answer = answers[old.id] else { return false }
            guard let next = fields[old.id], next.canReceiveValues(from: old) else { return true }
            do { try next.validate(answer); return false }
            catch { return true }
        }
        for field in target.current.schema.fields where field.required && answers[field.id] == nil {
            issues[field.id] = .missing
        }
    }

    subscript(_ id: UUID) -> FormInputValue {
        get { inputs[id] ?? .missing }
        set {
            guard let field = destinations[id], retained[id] == nil, inputs[id] ?? .missing != newValue else { return }
            confirmedVersion = nil
            inputs[id] = newValue == .missing ? nil : newValue
            do {
                _ = try newValue.answer(for: field)
                issues[id] = nil
            } catch let issue as FormInputIssue { issues[id] = issue }
            catch { issues[id] = .mismatch }
        }
    }

    mutating func confirm(_ value: Bool) {
        confirmedVersion = value && canConfirm ? id : nil
    }

    func change() throws -> WorkspaceChange {
        guard ready, let confirmedVersion else { throw JournalIssue.needsConfirmation }
        var additions = [FormAnswer]()
        for field in target.current.schema.fields where retained[field.id] == nil {
            try Task.checkCancellation()
            if let value = try self[field.id].answer(for: field) {
                additions.append(FormAnswer(fieldID: field.id, value: value))
            }
        }
        let entry = try source.migrating(to: target, confirmedVersion: confirmedVersion, additions: additions)
        return .migrate(previous: previous, confirmedVersion: confirmedVersion, entry: entry)
    }
}
