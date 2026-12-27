import Foundation

/// The read-only presenter has no commit closure, attachment staging or media picker.
struct ArchivedWorkspaceReader: WorkspaceGateway {
    private let storage: any WorkspaceStorage
    let profile: UUID
    private let archived: Bool

    init(snapshot: WorkspaceSnapshot, storage: any WorkspaceStorage) {
        self.storage = storage
        profile = snapshot.profile
        archived = snapshot.archived
    }

    func page(_ query: JournalQuery, after cursor: JournalQuery.Cursor?,
              generation: Int) async throws -> JournalQuery.Page {
        guard archived, query.profile == profile else { throw JournalIssue.wrongProfile }
        try Task.checkCancellation()
        let page = try await storage.journal(query, after: cursor, generation: generation)
        try Task.checkCancellation()
        guard page.records.allSatisfy({ $0.profile == profile && !$0.deleted }) else { throw JournalIssue.invalid }
        return page
    }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
        throw JournalIssue.archived
    }

    func photo(_ id: UUID) async throws -> Data {
        guard archived else { throw JournalIssue.wrongProfile }
        try Task.checkCancellation()
        guard let data = try await storage.photo(profile, id: id) else { throw JournalIssue.missingLink }
        try Task.checkCancellation()
        try WorkspaceJPEGEnvelope.check(data)
        return data
    }
}

/// Only inspect the selected template when the user opens its version history.
/// A current version may also be present in history. Conflicting duplicates are invalid.
enum ArchivedWorkspaceHistory {
    @concurrent static func forms(for template: FormTemplate, in snapshot: WorkspaceSnapshot) async throws -> [FormVersion] {
        guard snapshot.archived, template.current.profileID == snapshot.profile else { throw JournalIssue.wrongProfile }
        guard snapshot.forms.contains(template) else { throw JournalIssue.stale }
        return try older(than: template.current, in: snapshot.formHistory,
                         number: \.number, owner: \.profileID, template: \.templateID)
    }

    @concurrent static func checklists(for template: ChecklistTemplate,
                                       in snapshot: WorkspaceSnapshot) async throws -> [ChecklistVersion] {
        guard snapshot.archived, template.current.profile == snapshot.profile else { throw JournalIssue.wrongProfile }
        guard snapshot.checklists.contains(template) else { throw JournalIssue.stale }
        return try older(than: template.current, in: snapshot.checklistHistory,
                         number: \.sequence, owner: \.profile, template: \.template)
    }

    private static func older<V: Identifiable & Equatable>(
        than current: V, in history: [V], number: KeyPath<V, Int>, owner: KeyPath<V, UUID>, template: KeyPath<V, UUID>
    ) throws -> [V] {
        let newest = current[keyPath: number]
        let profile = current[keyPath: owner]
        let target = current[keyPath: template]
        var seen = Set([current.id])
        var previous = [Int: V]()
        for version in history {
            try Task.checkCancellation()
            guard version[keyPath: owner] == profile else { throw JournalIssue.wrongProfile }
            guard version[keyPath: template] == target, version != current else { continue }
            let sequence = version[keyPath: number]
            if let known = previous[sequence] {
                guard known == version else { throw JournalIssue.invalid }
                continue
            }
            guard sequence < newest, seen.insert(version.id).inserted else { throw JournalIssue.invalid }
            previous[sequence] = version
        }
        return previous.values.sorted { $0[keyPath: number] > $1[keyPath: number] }
    }
}
