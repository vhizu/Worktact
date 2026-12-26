import SwiftUI

@Observable @MainActor
final class Session {
    private let repository: any FoundationRepository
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

    init(repository: any FoundationRepository) {
        self.repository = repository
        state = FoundationState()
    }

    func load() async {
        guard !loaded, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.open()
            failure = nil
            loaded = true
            await refreshCopies()
        } catch {
            failure = "Не удалось открыть данные. Хранилище сохранено."
        }
    }

    func save(_ change: FoundationChange, revision: Int) async -> LocalizedStringKey? {
        guard !busy else { return "Дождитесь завершения операции" }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.commit(change, revision: revision)
            successfulWrites += 1
            return nil
        } catch StoreFailure.tooLarge {
            return "Размер копии превысит 16 МБ. Сократите текст перед сохранением."
        } catch StoreFailure.stale {
            return "Данные изменились. Проверьте черновик перед повторным сохранением."
        } catch {
            return "Не удалось сохранить изменения"
        }
    }

    func send(_ change: FoundationChange) {
        let revision = state.revision
        Task { failure = await save(change, revision: revision) }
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
            let snapshot = try await repository.preview(data)
            incoming = IncomingSnapshot(data: data, count: snapshot.profiles.count, revision: state.revision)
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
            let snapshot = try await repository.preview(data)
            incoming = IncomingSnapshot(data: data, count: snapshot.profiles.count, revision: state.revision)
        } catch { failure = "Не удалось проверить копию. Данные не изменены." }
    }

    func restore(_ snapshot: IncomingSnapshot) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.restore(snapshot.data, revision: snapshot.revision)
            successfulWrites += 1
            await refreshCopies()
        } catch { failure = "Не удалось восстановить копию. Данные не изменены." }
    }
}

struct IncomingSnapshot: Identifiable {
    let id = UUID()
    let data: Data
    let count: Int
    let revision: Int
}
