#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Only used inside a fresh, UUID-scoped simulator test container.
enum SimulatorScenarios {
    static func seed(_ repository: any FoundationRepository & TrackingRepository & WorkspaceStorage,
                     initial: FoundationState) async throws {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-SyntheticUITest"), initial == FoundationState(),
              let raw = UserDefaults.standard.string(forKey: "SyntheticScenario"), UUID(uuidString: raw) != nil,
              args.contains("-OverlappingSamples") || args.contains("-EmptyCalendar") || args.contains("-Editors")
                || args.contains("-JournalScenario") || args.contains("-PayScenario") || args.contains("-ArchiveScenario")
        else { return }
        var a = WorkProfile(name: "Sample A", zone: "UTC")
        if args.contains("-PayScenario") { a.currency = "RUB" }
        let saved = try await repository.commit(.save(a), revision: initial.revision)
        if args.contains("-ArchiveScenario") {
            var preferences = saved.preferences
            preferences.modules = [.workspace]
            let enabled = try await repository.commit(.configure(preferences), revision: saved.revision)
            let draft = JournalDraft(occurred: .now, zone: "UTC", title: "Archive sample", text: "Sample detail")
            let record = WorkspaceChange.record(id: UUID(), previous: nil, draft: draft)
            let committed = try await repository.saveWorkspace(record, owner: a.id, generation: enabled.revision, staged: [:])
            let frozen = try await repository.commit(.archive(a.id, true), revision: committed.state.revision)
            _ = try await repository.commit(.save(WorkProfile(name: "Sample B", zone: "UTC")), revision: frozen.revision)
            return
        }
        if args.contains("-JournalScenario") || args.contains("-PayScenario") {
            let journal = args.contains("-JournalScenario")
            var preferences = saved.preferences
            preferences.modules = journal ? [.workspace] : [.earnings]
            _ = try await repository.commit(.configure(preferences), revision: saved.revision)
            if journal {
                let result = try await repository.refreshTracking()
                guard let policy = result.snapshot.policies[a.id] else { throw StoreFailure.invalid }
                let operation = TrackingOperation.start(plan: nil, at: Date.now.addingTimeInterval(-600), until: nil)
                _ = try await repository.perform(TrackingCommand(policy: policy, operation: operation),
                                                 revision: result.state.revision)
            }
            return
        }
        if args.contains("-EmptyCalendar") || args.contains("-Editors") {
            var preferences = saved.preferences
            preferences.modules = args.contains("-Editors") ? [.earnings, .workspace] : [.schedule]
            _ = try await repository.commit(.configure(preferences), revision: saved.revision)
            return
        }
        let b = WorkProfile(name: "Sample B", zone: "UTC")
        _ = try await repository.commit(.save(b), revision: saved.revision)
        let now = Date.now
        var result = try await repository.refreshTracking()
        for (index, id) in [a.id,b.id].enumerated() {
            guard let policy = result.snapshot.policies[id] else { throw StoreFailure.invalid }
            let start = now.addingTimeInterval(index == 0 ? -3600 : -1800)
            let until = now.addingTimeInterval(index == 0 ? 18000 : 28800)
            let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: start, until: until),
                                          conflictsAccepted: index == 1)
            result = try await repository.perform(command, revision: result.state.revision)
        }
    }
}
#endif
