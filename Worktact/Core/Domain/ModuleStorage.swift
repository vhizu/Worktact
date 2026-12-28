import Foundation

/// All reads are scoped to an explicit profile. The presenter owns the
/// short-lived drafts and hands the repository only the final choice.
protocol WorkspaceStorage: Sendable {
    func workspace(_ owner: UUID) async throws -> WorkspaceSnapshot
    func workspace(_ owner: UUID, launch: WorkspaceLaunch) async throws -> WorkspaceSnapshot
    func journal(_ query: JournalQuery, after: JournalQuery.Cursor?, generation: Int) async throws -> JournalQuery.Page
    func photo(_ owner: UUID, id: UUID) async throws -> Data?
    func saveWorkspace(_ change: WorkspaceChange, owner: UUID, generation: Int,
                       staged: [UUID: Data]) async throws -> WorkspaceSaved
}

struct WorkspaceSaved: Sendable {
    let state: FoundationState
    let snapshot: WorkspaceSnapshot
    let added: Set<UUID>
}

protocol PayStorage: Sendable {
    func payOperations(_ revision: PayRevision, bucket: PayBucket, before: Int?) async throws -> PayOperations
    func payPage(_ owner: UUID, request: PayRequest) async throws -> PayPage
    func savePay(_ event: PayEvent, expected: PayRevision) async throws -> FoundationState
}

struct PayOperations: Sendable {
    let events: [PayEvent]
    let before: Int?
}
