import Foundation

/// The same ordered item can be renamed or moved in a future revision.
/// Past runs retain their exact revision, even after a template is archived.
struct ChecklistDraft: Codable, Equatable, Sendable {
    struct Item: Codable, Identifiable, Equatable, Sendable {
        let id: UUID
        var title: String
        var required: Bool
    }

    var title: String
    var items: [Item]
    var atShiftStart = false
    var schedule: ChecklistSchedule?

    func validate() throws {
        guard title.isFormLabel, !items.isEmpty, items.allSatisfy({ $0.title.isFormLabel })
        else { throw ChecklistIssue.malformed }
        guard Set(items.map(\.id)).count == items.count else { throw ChecklistIssue.duplicate }
        try schedule?.validate()
    }
}

struct ChecklistVersion: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let profile: UUID
    let template: UUID
    let sequence: Int
    let schema: ChecklistDraft

    fileprivate init(id: UUID, profile: UUID, template: UUID, sequence: Int, schema: ChecklistDraft) throws {
        guard sequence > 0 else { throw ChecklistIssue.malformed }
        try schema.validate()
        self.id = id
        self.profile = profile
        self.template = template
        self.sequence = sequence
        self.schema = schema
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), profile: c.decode(UUID.self, forKey: .profile),
                      template: c.decode(UUID.self, forKey: .template), sequence: c.decode(Int.self, forKey: .sequence),
                      schema: c.decode(ChecklistDraft.self, forKey: .schema))
    }

    func check(_ source: ChecklistSource, created: Date) throws {
        guard WorkCalendar(timeZone: .gmt).localDay(containing: created) != nil else { throw ChecklistIssue.malformed }
        switch source {
        case .manual: break
        case .prompted:
            guard !schema.atShiftStart else { throw ChecklistIssue.inactive }
        case .shift:
            guard schema.atShiftStart else { throw ChecklistIssue.inactive }
        case .scheduled(_, let day):
            guard let plan = schema.schedule,
                  let due = try plan.due(on: day).first(where: { $0.source == source })?.resolution
            else { throw ChecklistIssue.inactive }
            guard created >= due.date else { throw ChecklistIssue.tooEarly }
        }
    }
}

struct ChecklistTemplate: Identifiable, Codable, Equatable, Sendable {
    var id: UUID { current.template }
    private(set) var current: ChecklistVersion
    private(set) var archived = false

    init(profile: UUID, schema: ChecklistDraft) throws {
        current = try ChecklistVersion(id: UUID(), profile: profile, template: UUID(), sequence: 1, schema: schema)
    }

    mutating func setArchived(_ state: Bool) { archived = state }

    mutating func publish(_ schema: ChecklistDraft, basedOn expected: UUID) throws {
        guard !archived else { throw ChecklistIssue.archived }
        guard current.id == expected else { throw ChecklistIssue.stale }
        guard current.schema != schema else { return }
        guard current.sequence < Int.max else { throw ChecklistIssue.malformed }
        current = try ChecklistVersion(id: UUID(), profile: current.profile, template: id,
                                       sequence: current.sequence + 1, schema: schema)
    }

    /// Call in a transaction with a unique (profile, template, source) constraint.
    /// A delivery retry reads the existing run, even after a template change.
    func start(_ key: ChecklistKey, at instant: Date, basedOn version: UUID,
               existing: ChecklistRun?) throws -> ChecklistRun {
        guard key.template == id, key.profile == current.profile else { throw ChecklistIssue.wrongTarget }
        if let existing {
            guard existing.id == key else { throw ChecklistIssue.wrongTarget }
            return existing
        }
        guard !archived else { throw ChecklistIssue.archived }
        guard version == current.id else { throw ChecklistIssue.stale }
        return try ChecklistRun(version: current, source: key.source, created: instant)
    }
}
