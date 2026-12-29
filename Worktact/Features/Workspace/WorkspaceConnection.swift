import SwiftUI

@MainActor final class WorkspaceConnection: WorkspaceGateway, WorkspaceDraftReading {
    let storage: any WorkspaceStorage
    let photos: WorkspacePhotoSession
    let commit: @MainActor (WorkspaceChange, UUID, Int, [UUID: Data]) async throws -> WorkspaceSaved

    init(owner: UUID, storage: any WorkspaceStorage,
         commit: @escaping @MainActor (WorkspaceChange, UUID, Int, [UUID: Data]) async throws -> WorkspaceSaved) {
        self.storage = storage
        self.commit = commit
        self.photos = WorkspacePhotoSession(profile: owner) { profile, id in
            try await storage.photo(profile, id: id)
        }
    }

    func page(_ query: JournalQuery, after cursor: JournalQuery.Cursor?,
              generation: Int) async throws -> JournalQuery.Page {
        guard query.profile == photos.profile else { throw JournalIssue.wrongProfile }
        try Task.checkCancellation()
        return try await storage.journal(query, after: cursor, generation: generation)
    }

    func reviewDraft(_ owner: UUID, launch: WorkspaceLaunch, record: UUID?) async throws -> WorkspaceDraftReview {
        guard owner == photos.profile else { throw JournalIssue.wrongProfile }
        guard let reader = storage as? any WorkspaceDraftReading else { throw JournalIssue.stale }
        try Task.checkCancellation()
        return try await reader.reviewDraft(owner, launch: launch, record: record)
    }

    func save(_ change: WorkspaceChange, profile: UUID, generation: Int) async throws -> WorkspaceSnapshot {
        guard profile == photos.profile else { throw JournalIssue.wrongProfile }
        try Task.checkCancellation()
        let requested = WorkspaceWriter.Links(change).files
        let submitted = photos.staged.filter { requested.contains($0.key) }
        let result = try await commit(change, profile, generation, submitted)
        guard result.snapshot.profile == profile else { throw JournalIssue.wrongProfile }
        guard result.snapshot.generation > generation, result.added == Set(submitted.keys) else {
            throw JournalIssue.stale
        }
        photos.markSaved(result.added)
        return result.snapshot
    }
}

extension EnvironmentValues {
    @Entry var workspaceExportRead: @MainActor @Sendable () -> WorkspaceRead? = { nil }
}

struct WorkspaceSurface: View {
    @Environment(Session.self) private var session
    let owner: UUID
    let generation: Int
    let launch: WorkspaceLaunch
    let showProfiles: Bool
    private let storage: any WorkspaceStorage
    private let commit: @MainActor (WorkspaceChange, UUID, Int, [UUID: Data]) async throws -> WorkspaceSaved
    @State private var connection: WorkspaceConnection
    @State private var snapshot: WorkspaceSnapshot?
    @State private var failed = false
    @State private var retry = UUID()
    @State private var loaded: WorkspaceRead?

    init(owner: UUID, generation: Int, storage: any WorkspaceStorage,
         launch: WorkspaceLaunch = .journal, showProfiles: Bool = true,
         commit: @escaping @MainActor (WorkspaceChange, UUID, Int, [UUID: Data]) async throws -> WorkspaceSaved) {
        self.owner = owner
        self.generation = generation
        self.launch = launch
        self.showProfiles = showProfiles
        self.storage = storage
        self.commit = commit
        _connection = State(initialValue: WorkspaceConnection(owner: owner, storage: storage, commit: commit))
    }

    var body: some View {
        let request = WorkspaceRead(generation: generation, retry: retry, profile: owner, store: session.storeIdentity)
        Group {
            if let snapshot, snapshot.profile == owner, connection.photos.profile == owner {
                Group {
                    if snapshot.archived {
                        ArchivedWorkspaceHome(snapshot: snapshot, storage: storage)
                            .id(snapshot.profile)
                    } else {
                        WorkspaceHome(snapshot: snapshot, gateway: connection, attachments: connection.photos.access,
                                      launch: launch, showProfiles: showProfiles, onClosed: connection.photos.discardDrafts)
                            .workspacePhotoHost(connection.photos)
                    }
                }
                .refreshable { retry = UUID() }
                .safeAreaInset(edge: .top) {
                    if failed {
                        Button("Данные устарели. Повторить загрузку") { retry = UUID() }
                            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget)
                            .background(.bar)
                    }
                }
            } else if failed {
                List {
                    MonoWarning("Не удалось загрузить рабочие записи.")
                    Button("Повторить загрузку") { retry = UUID() }
                }
                .navigationTitle("Работа")
            } else {
                ProgressView()
            }
        }
        .environment(\.workspaceHistory, storage as? any WorkspaceHistory)
        .environment(\.workspaceExportRead, { [session] in
            // An alert can keep a closure from an earlier render. Read the
            // live session and refresh state again at the point of approval.
            guard loaded == request, session.loaded, !session.busy else { return nil }
            return request.current(revision: session.state.revision, store: session.storeIdentity,
                                   retry: retry, failed: failed)
        })
        .task(id: request) {
            loaded = nil
            if owner != connection.photos.profile {
                connection.photos.clear()
                snapshot = nil
                connection = WorkspaceConnection(owner: owner, storage: storage, commit: commit)
            }
            do {
                let value = try await connection.storage.workspace(owner, launch: launch)
                try Task.checkCancellation()
                guard value.profile == owner, owner == connection.photos.profile else { throw JournalIssue.wrongProfile }
                if value.archived {
                    connection.photos.clear()
                } else if snapshot?.archived == true {
                    connection = WorkspaceConnection(owner: owner, storage: storage, commit: commit)
                }
                // Keep the retry action visible until storage and the
                // active session agree on the same published revision.
                let current = value.generation == request.generation
                failed = !current
                snapshot = value
                loaded = current ? request : nil
            } catch {
                if !Task.isCancelled {
                    failed = true
                }
            }
        }
    }
}
