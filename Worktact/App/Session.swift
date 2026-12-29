import SwiftUI

@Observable @MainActor
final class Session {
    private let repository: any FoundationRepository & TrackingRepository & PayStorage & WorkspaceStorage & ModuleReminderStorage
    var tracker: any TrackingRepository { repository }
    var modules: any PayStorage & WorkspaceStorage { repository }
    private(set) var storeIdentity = UUID()
    private(set) var tracking: TrackingSnapshot?
    private(set) var reminderIssue = false
    var startReminderNotice = false
    private let reminders = LocalReminders()
    private(set) var state: FoundationState
    private(set) var loaded = false
    private(set) var busy = false
    var failure: LocalizedStringKey?
    var editor: WorkProfile?
    var importing = false
    private(set) var exportFile: BackupDocument?
    // The system dismisses the exporter on cancellation without necessarily
    // delivering a completion result. Tie the document to that presentation.
    var exporting: Bool {
        get { exportFile != nil }
        set { if !newValue { exportFile = nil } }
    }
    var incoming: IncomingSnapshot?
    private(set) var localCopies: [LocalSnapshot] = []
    private var maintenanceIssue = false
    var backupIssue: Bool { maintenanceIssue || backupListUnavailable || !rejectedCopies.isEmpty }
    private(set) var backupListUnavailable = false
    private(set) var refreshingCopies = false
    private var refreshRequested = false
    private(set) var rejectedCopies = Set<UUID>()
    private(set) var successfulWrites = 0

    init(repository: any FoundationRepository & TrackingRepository & PayStorage & WorkspaceStorage & ModuleReminderStorage) {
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

    private var reminderVersion = UUID()
    private var moduleRefresh: Date?
    private var checklistRefresh: Date?
    private(set) var checklistIssue = false
    private(set) var checklistClockWarning = false
    private(set) var reminderWarnings = [ModuleReminders.Warning]()
    private(set) var pendingReminders = [ModuleReminderTap]()
    var reminderDestination: ReminderDestination?

    var refreshAt: Date? {
        [tracking?.refreshAt, moduleRefresh, checklistRefresh].compactMap { $0 }.min()
    }

    func receive(_ tap: ModuleReminderTap) {
        guard !pendingReminders.contains(tap) else { return }
        pendingReminders.append(tap)
    }

    func discardReminder() {
        if !pendingReminders.isEmpty { pendingReminders.removeFirst() }
    }

    func followReminder() async {
        guard let tap = pendingReminders.first, loaded, !busy, reminderDestination == nil else { return }
        busy = true
        defer { busy = false }
        do {
            let current = try await tracker.refreshTracking()
            adopt(current)
            let plan = try await repository.reminderPlan(current, respondingTo: tap)
            guard pendingReminders.first == tap else { return }
            discardReminder()
            guard let route = plan.route else {
                failure = "Напоминание больше не актуально."
                return
            }
            reminderDestination = ReminderDestination(route: route)
        } catch {
            failure = "Не удалось открыть напоминание. Повторите попытку."
        }
    }

    @discardableResult
    private func adopt(_ result: TrackingResult) -> Task<Void, Never> {
        state = result.state
        tracking = result.snapshot
        let version = UUID()
        reminderVersion = version
        moduleRefresh = nil
        checklistRefresh = result.checklistDeadline
        checklistIssue = result.checklistIssue
        checklistClockWarning = result.checklistClockWarning
        return Task {
            do {
                let plan = try await repository.reminderPlan(result, respondingTo: nil)
                guard version == reminderVersion, state.revision == result.state.revision else { return }
                let requests = plan.batch.requests
                reminderWarnings = plan.batch.warnings
                let upcoming = result.snapshot.reminders.map(\.fire).min()
                let next = requests.first { !$0.immediate }?.tap.fire
                moduleRefresh = [next, upcoming].compactMap { $0 }.min()
                let issue = await reminders.apply(result.snapshot.reminders, modules: requests)
                if version == reminderVersion {
                    reminderIssue = issue.retry
                    if plan.batch.startOverflow || issue.missedStart { startReminderNotice = true }
                }
            } catch {
                guard version == reminderVersion, state.revision == result.state.revision else { return }
                reminderIssue = true
                if result.state.preferences.modules.contains(.workspace),
                   let shift = result.startedShift,
                   let owner = result.snapshot.shifts.first(where: { $0.id == shift })?.profile,
                   let options = result.snapshot.policies[owner]?.reminders.modules,
                   options.tasks || options.checklists {
                    startReminderNotice = true
                }
                await reminders.revokeDisabled(in: state)
            }
        }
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
            let result = try await tracker.perform(command, revision: state.revision)
            let delivery = adopt(result)
            successfulWrites += 1
            // A newer projection must not replace the one-time start alert.
            if result.startedShift != nil { await delivery.value }
        } catch {
            if let latest = try? await tracker.refreshTracking() { adopt(latest) }
            throw error
        }
    }

    private func reloadProjection() async {
        do { adopt(try await tracker.refreshTracking()) }
        catch {
            reminderVersion = UUID()
            reminderIssue = true
            tracking = nil
            failure = trackingMessage(error)
            await reminders.revokeDisabled(in: state)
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
        guard let owner = state.selected else { return PayEntryCopy.conflict }
        return await saveLinkedPay(event, expected, owner: owner)
    }

    func saveLinkedPay(_ event: PayEvent, _ expected: PayRevision, owner: UUID) async -> LocalizedStringKey? {
        guard !busy else { return "Выполняется другая операция. Дождитесь её завершения и повторите попытку." }
        guard loaded, owner == expected.profile, event.profile == owner,
              state.active.contains(where: { $0.id == owner }) else { return PayEntryCopy.conflict }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.savePay(event, expected: expected)
            successfulWrites += 1
            await reloadProjection()
            return nil
        } catch StoreFailure.tooLarge {
            return "Не хватает места в резервной копии. Изменения не сохранены."
        } catch PayCorrectionIssue.stale {
            return "Влияние на начисления изменилось. Проверьте расчёт заново и подтвердите новые суммы."
        } catch PayError.precisionLimit {
            return "Сумма превышает допустимую точность. Проверьте сумму и распределение по периодам."
        } catch PayError.overlappingPremiums {
            return "С начала проверки надбавки пересеклись. Изменения не сохранены. Обновите период и проверьте условия доплат."
        } catch StoreFailure.stale {
            return PayEntryCopy.conflict
        } catch {
            return "Не удалось сохранить расчёт. Проверьте данные и повторите попытку."
        }
    }

    func saveWorkspace(_ change: WorkspaceChange, _ owner: UUID, _ generation: Int,
                       _ staged: [UUID: Data]) async throws -> WorkspaceSaved {
        guard loaded, state.active.contains(where: { $0.id == owner }) else { throw JournalIssue.wrongProfile }
        guard state.revision == generation else { throw JournalIssue.stale }
        guard !busy else { throw WorkspaceProblem.busy }
        busy = true
        defer { busy = false }
        let saved = try await repository.saveWorkspace(change, owner: owner, generation: generation, staged: staged)
        state = saved.state
        successfulWrites += 1
        await reloadProjection()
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
        guard !busy, !exporting else { return }
        busy = true
        defer { busy = false }
        do {
            exportFile = try await BackupDocument(data: repository.export())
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
        // A restore can finish while the previous listing is suspended.
        // Coalesce concurrent requests but still observe the final state.
        guard !refreshingCopies else { refreshRequested = true; return }
        refreshingCopies = true
        defer { refreshingCopies = false }
        repeat {
            refreshRequested = false
            do {
                try await repository.maintainBackups()
                maintenanceIssue = false
            } catch { maintenanceIssue = true }
            do {
                localCopies = try await repository.snapshots()
                backupListUnavailable = false
            } catch {
                localCopies = []
                backupListUnavailable = true
            }
            if !backupListUnavailable {
                // A valid digest alone cannot clear a failed full preview.
                rejectedCopies.formIntersection(localCopies.map(\.id))
                for copy in localCopies where rejectedCopies.contains(copy.id) {
                    do {
                        let bytes = try await repository.data(for: copy)
                        _ = try await repository.report(bytes)
                        rejectedCopies.remove(copy.id)
                    } catch {
                        // A direct successful preview can clear this flag
                        // without hiding a separate maintenance failure.
                        rejectedCopies.insert(copy.id)
                    }
                }
            }
        } while refreshRequested
    }

    func inspect(_ local: LocalSnapshot) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let data = try await repository.data(for: local)
            let report = try await repository.report(data)
            rejectedCopies.remove(local.id)
            incoming = IncomingSnapshot(data: data, report: report, revision: state.revision)
        } catch {
            rejectedCopies.insert(local.id)
            failure = "Не удалось проверить копию. Данные не изменены."
        }
    }

    func restore(_ snapshot: IncomingSnapshot) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            state = try await repository.restore(snapshot.data, revision: snapshot.revision)
            storeIdentity = UUID()
            pendingReminders.removeAll()
            reminderDestination = nil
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
