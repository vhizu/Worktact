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
                let running = try await repository.perform(TrackingCommand(policy: policy, operation: operation),
                                                           revision: result.state.revision)
                if args.contains("-TransferScenario") {
                    guard let shift = running.snapshot.shifts.first, running.snapshot.shifts.count == 1
                    else { throw StoreFailure.invalid }
                    try await transferFixture(repository, profile: a.id, shift: shift.id, revision: running.state.revision)
                }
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

    private static func transferFixture(_ repository: any WorkspaceStorage, profile: UUID,
                                        shift: UUID, revision: Int) async throws {
        let weight = FormField(label: "Mass", kind: .number(.init(precision: 2, signed: true, unit: "kg")),
                               required: true)
        let first = try FormTemplate(profileID: profile, schema: .init(title: "Weighing", fields: [weight]))
        let created = try await repository.saveWorkspace(.form(previous: nil, value: first), owner: profile,
                                                         generation: revision, staged: [:])
        let reading = try first.makeEntry([.init(fieldID: weight.id, value: .number(FormNumber("+0.50")))],
                                          basedOn: first.current.id)
        let entry = JournalDraft(occurred: Date.now.addingTimeInterval(-30), zone: "UTC", shift: shift, form: reading)
        let added = try await repository.saveWorkspace(.record(id: UUID(), previous: nil, draft: entry),
                                                       owner: profile, generation: created.snapshot.generation, staged: [:])
        var next = first
        var schema = first.current.schema
        schema.title = "Balance"
        schema.fields[0].label = "Weight"
        schema.fields.append(FormField(label: "Batch", kind: .line, required: true))
        try next.publish(schema, basedOn: first.current.id)
        _ = try await repository.saveWorkspace(.form(previous: first, value: next), owner: profile,
                                                generation: added.snapshot.generation, staged: [:])
    }
}
#endif
