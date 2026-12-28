import Foundation

/// A schema snapshot stays attached to each entry even after archiving or revising the template.
struct FormVersion: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let templateID: UUID
    let profileID: UUID
    let number: Int
    let schema: FormDraft

    fileprivate init(
        id: UUID = UUID(), templateID: UUID, profileID: UUID, number: Int, schema: FormDraft
    ) throws {
        guard number > 0 else { throw FormProblem.invalidTemplate }
        try schema.validate()
        self.id = id
        self.templateID = templateID
        self.profileID = profileID
        self.number = number
        self.schema = schema
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: box.decode(UUID.self, forKey: .id),
            templateID: box.decode(UUID.self, forKey: .templateID),
            profileID: box.decode(UUID.self, forKey: .profileID),
            number: box.decode(Int.self, forKey: .number),
            schema: box.decode(FormDraft.self, forKey: .schema)
        )
    }
}

struct FormTemplate: Identifiable, Codable, Equatable, Sendable {
    var id: UUID { current.templateID }
    private(set) var current: FormVersion
    private(set) var archived = false

    init(profileID: UUID, schema: FormDraft) throws {
        current = try FormVersion(templateID: UUID(), profileID: profileID, number: 1, schema: schema)
    }

    func duplicate(titled name: String) throws -> Self {
        try Self(profileID: current.profileID, schema: current.schema.duplicate(titled: name))
    }

    mutating func setArchived(_ value: Bool) {
        archived = value
    }

    mutating func publish(_ draft: FormDraft, basedOn versionID: UUID) throws {
        try check(versionID)
        if draft == current.schema { return }
        guard current.number < Int.max else { throw FormProblem.invalidTemplate }
        current = try FormVersion(
            templateID: id, profileID: current.profileID, number: current.number + 1, schema: draft
        )
    }

    func makeEntry(_ answers: [FormAnswer], basedOn versionID: UUID) throws -> FormEntry {
        try check(versionID)
        return try FormEntry(id: UUID(), version: current, answers: answers)
    }

    fileprivate func check(_ versionID: UUID) throws {
        guard !archived else { throw FormProblem.archived }
        guard current.id == versionID else { throw FormProblem.staleVersion }
    }
}

struct FormEntry: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let version: FormVersion
    let answers: [FormAnswer]

    fileprivate init(id: UUID, version: FormVersion, answers: [FormAnswer]) throws {
        self.id = id
        self.version = version
        self.answers = try version.schema.validatedAnswers(answers)
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: box.decode(UUID.self, forKey: .id),
            version: box.decode(FormVersion.self, forKey: .version),
            answers: box.decode([FormAnswer].self, forKey: .answers)
        )
    }

    /// Validate the entire proposed answer set once, without constructing
    /// transient partial answers or changing the frozen schema.
    func replacingAnswers(_ values: [FormAnswer]) throws -> Self {
        try Self(id: id, version: version, answers: values)
    }

    /// Clearing a value is an explicit edit. Other values, including archived choices, survive.
    func editing(_ fieldID: UUID, to value: FormValue?) throws -> Self {
        guard version.schema.fields.contains(where: { $0.id == fieldID }) else { throw FormProblem.unknownField(fieldID) }
        var changed = answers.filter { $0.fieldID != fieldID }
        if let value { changed.append(FormAnswer(fieldID: fieldID, value: value)) }
        return try replacingAnswers(changed)
    }

    /// Explicit migration preserves every answer, never silently filling new required fields.
    func migrating(
        to template: FormTemplate, confirmedVersion: UUID, additions: [FormAnswer] = []
    ) throws -> Self {
        try template.check(confirmedVersion)
        let next = template.current
        guard version.profileID == next.profileID, version.templateID == next.templateID,
              version.number < next.number, version.id != next.id else { throw FormProblem.staleVersion }
        let target = Dictionary(uniqueKeysWithValues: next.schema.fields.map { ($0.id, $0) })
        let answered = Set(answers.map(\.fieldID))
        for field in version.schema.fields where answered.contains(field.id) {
            guard let proposed = target[field.id], proposed.canReceiveValues(from: field)
            else { throw FormProblem.incompatibleField(field.id) }
        }
        return try Self(id: id, version: next, answers: answers + additions)
    }
}
