import Foundation

/// A single list occurrence. Item state belongs to this run, never to its template.
/// Completion is explicit, so an all-optional list does not start pre-completed.
struct ChecklistRun: Identifiable, Equatable, Sendable, Codable {
    enum Action: Equatable, Sendable {
        case set(UUID, checked: Bool)
        case complete
        case reopen
    }

    let version: ChecklistVersion
    let source: ChecklistSource
    let created: Date
    private(set) var modified: Date
    private(set) var revision = 0
    private(set) var checked = Set<UUID>()
    private(set) var completed = false

    var id: ChecklistKey {
        ChecklistKey(profile: version.profile, template: version.template, source: source)
    }

    var remainingRequired: [ChecklistDraft.Item] {
        version.schema.items.filter { $0.required && !checked.contains($0.id) }
    }

    var progress: (done: Int, total: Int) { (checked.count, version.schema.items.count) }

    init(version: ChecklistVersion, source: ChecklistSource, created: Date) throws {
        try version.check(source, created: created)
        self.version = version
        self.source = source
        self.created = created
        modified = created
    }

    /// Commands specify the desired state, not a toggle. The durable repository
    /// must record its delivery keys alongside these revision checks.
    @discardableResult
    mutating func apply(_ action: Action, to key: ChecklistKey, revision expected: Int, at now: Date) throws -> Bool {
        guard key == id else { throw ChecklistIssue.wrongTarget }
        guard expected == revision else { throw ChecklistIssue.stale }
        guard revision < Int.max, now >= modified, WorkCalendar(timeZone: .gmt).localDay(containing: now) != nil
        else { throw ChecklistIssue.malformed }
        switch action {
        case .set(let item, let on):
            guard !completed else { throw ChecklistIssue.alreadyClosed }
            guard version.schema.items.contains(where: { $0.id == item }) else { throw ChecklistIssue.unknownItem }
            guard on != checked.contains(item) else { return false }
            if on { checked.insert(item) } else { checked.remove(item) }
        case .complete:
            guard !completed else { return false }
            guard remainingRequired.isEmpty else { throw ChecklistIssue.missingRequired }
            completed = true
        case .reopen:
            guard completed else { return false }
            completed = false
        }
        revision += 1
        modified = now
        return true
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(version: c.decode(ChecklistVersion.self, forKey: .version),
                      source: c.decode(ChecklistSource.self, forKey: .source),
                      created: c.decode(Date.self, forKey: .created))
        let items = try c.decode([UUID].self, forKey: .checked)
        let keys = Set(items)
        guard keys.count == items.count else { throw ChecklistIssue.duplicate }
        guard keys.isSubset(of: Set(version.schema.items.map(\.id))) else { throw ChecklistIssue.unknownItem }
        checked = keys
        completed = try c.decode(Bool.self, forKey: .completed)
        revision = try c.decode(Int.self, forKey: .revision)
        modified = try c.decode(Date.self, forKey: .modified)
        guard modified >= created, WorkCalendar(timeZone: .gmt).localDay(containing: modified) != nil,
              revision >= checked.count, revision > 0 || modified == created,
              (revision - checked.count).isMultiple(of: 2) != completed,
              !completed || (remainingRequired.isEmpty && revision > checked.count)
        else { throw ChecklistIssue.malformed }
    }
}
