import SwiftUI

@Observable @MainActor
final class Session {
    private let repository: any FoundationRepository & TrackingRepository & PayStorage & WorkspaceStorage
    var tracker: any TrackingRepository { repository }
    var modules: any PayStorage & WorkspaceStorage { repository }
    private(set) var storeIdentity = UUID()
    private(set) var tracking: TrackingSnapshot?
    private(set) var reminderIssue = false
    private let reminders = LocalReminders()
    private(set) var state: FoundationState
    private(set) var loaded = false
    private(set) var busy = false
    var failure: LocalizedStringKey?
    var editor: WorkProfile?
    var importing = false
    var exporting = false
    var exportFile: BackupDocument?
    var incoming: IncomingSnapshot?
    private(set) var localCopies: [LocalSnapshot] = []
    private(set) var backupIssue = false
    private(set) var successfulWrites = 0

    init(repository: any FoundationRepository & TrackingRepository & PayStorage & WorkspaceStorage) {
        self.repository = repository
        state = FoundationState()
    }

    func load() async {
        guard !loaded, !busy else { return }
        busy = true
        do {
            state = try await repository.open()
            #if DEBUG && targetEnvironment(simulator)
            try await SimulatorScenarios.seed(repository, initial: state)
            #endif
            adopt(try await tracker.refreshTracking())
            failure = nil
            loaded = true
            busy = false
            await refreshCopies()
        } catch {
            busy = false
            failure = "Не удалось открыть данные. Хранилище сохранено."
        }
    }

    private func adopt(_ result: TrackingResult) {
        state = result.state
        tracking = result.snapshot
        let desired = result.snapshot.reminders
        Task { reminderIssue = await reminders.apply(desired) }
    }

    func refreshWork() async {
        guard loaded, !busy else { return }
        do {
            let refreshed = try await tracker.refreshTracking()
            guard !busy, refreshed.state.revision >= state.revision else { return }
            adopt(refreshed)
        } catch is CancellationError {
            return
        } catch { failure = trackingMessage(error) }
    }

    func submit(_ operation: TrackingOperation, policy: TrackingPolicy, acceptingConflicts: Bool = false) async throws {
        guard loaded, !busy else { throw StoreFailure.stale }
        busy = true
        defer { busy = false }
        let command = TrackingCommand(policy: policy, operation: operation, conflictsAccepted: acceptingConflicts)
        do {
            adopt(try await tracker.perform(command, revision: state.revision))
            successfulWrites += 1
        } catch {
            if let latest = try? await tracker.refreshTracking() { adopt(latest) }
            throw error
        }
    }

    private func reloadProjection() async {
        do { adopt(try await tracker.refreshTracking()) }
        catch {
            tracking = nil
            failure = trackingMessage(error)
        }
    }

    func save(_ change: FoundationChange, revision: Int) async -> LocalizedStringKey? {
        guard !busy else { return "Дождитесь завершения операции" }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.commit(change, revision: revision)
            successfulWrites += 1
            await reloadProjection()
            return nil
        } catch StoreFailure.tooLarge {
            return "Размер копии превысит 16 МБ. Сократите текст перед сохранением."
        } catch StoreFailure.stale {
            return "Данные изменились. Проверьте черновик перед повторным сохранением."
        } catch { return trackingMessage(error) }
    }

    func savePay(_ event: PayEvent, _ expected: PayRevision) async -> LocalizedStringKey? {
        guard loaded, !busy, state.selected == expected.profile else { return PayEntryCopy.conflict }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.savePay(event, expected: expected)
            successfulWrites += 1
            return nil
        } catch StoreFailure.tooLarge {
            return "Не хватает места в резервной копии. Изменения не сохранены."
        } catch StoreFailure.stale {
            return PayEntryCopy.conflict
        } catch {
            return "Не удалось сохранить расчёт. Проверьте данные и повторите попытку."
        }
    }

    func saveWorkspace(_ change: WorkspaceChange, _ owner: UUID, _ generation: Int,
                       _ staged: [UUID: Data]) async throws -> WorkspaceSaved {
        guard loaded, !busy, state.active.contains(where: { $0.id == owner }),
              state.revision == generation else { throw JournalIssue.stale }
        busy = true
        defer { busy = false }
        let saved = try await repository.saveWorkspace(change, owner: owner, generation: generation, staged: staged)
        state = saved.state
        successfulWrites += 1
        return saved
    }

    func send(_ change: FoundationChange) {
        let revision = state.revision
        Task { if let message = await save(change, revision: revision) { failure = message } }
    }

    func configure(_ edit: (inout Preferences) -> Void) {
        var next = state.preferences
        edit(&next)
        send(.configure(next))
    }

    func binding<T>(_ path: WritableKeyPath<Preferences, T>) -> Binding<T> {
        Binding(get: { self.state.preferences[keyPath: path] },
                set: { value in self.configure { $0[keyPath: path] = value } })
    }

    func prepareExport() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            exportFile = try await BackupDocument(data: repository.export())
            exporting = true
        } catch { failure = "Не удалось подготовить копию" }
    }

    func inspect(_ url: URL) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await Task.detached { try SnapshotFiles.load(url) }.value
            let report = try await repository.report(data)
            incoming = IncomingSnapshot(data: data, report: report, revision: state.revision)
        } catch { failure = "Не удалось проверить копию. Данные не изменены." }
    }

    func refreshCopies() async {
        guard loaded else { return }
        do {
            try await repository.maintainBackups()
            backupIssue = false
        } catch { backupIssue = true }
        do { localCopies = try await repository.snapshots() }
        catch { backupIssue = true }
    }

    func inspect(_ local: LocalSnapshot) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await repository.data(for: local)
            let report = try await repository.report(data)
            incoming = IncomingSnapshot(data: data, report: report, revision: state.revision)
        } catch { failure = "Не удалось проверить копию. Данные не изменены." }
    }

    func restore(_ snapshot: IncomingSnapshot) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.restore(snapshot.data, revision: snapshot.revision)
            storeIdentity = UUID()
            successfulWrites += 1
            await reloadProjection()
            await refreshCopies()
        } catch { failure = "Не удалось восстановить копию. Данные не изменены." }
    }
}

struct IncomingSnapshot: Identifiable {
    let id = UUID()
    let data: Data
    let report: BackupReport
    let revision: Int
}
