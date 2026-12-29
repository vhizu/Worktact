#if DEBUG && targetEnvironment(simulator)
import Foundation

/// Only used inside a fresh, UUID-scoped simulator test container.
enum SimulatorScenarios {
    static func seed(_ repository: any FoundationRepository & TrackingRepository & WorkspaceStorage & PayStorage,
                     initial: FoundationState) async throws {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-SyntheticUITest"), initial == FoundationState(),
              let raw = UserDefaults.standard.string(forKey: "SyntheticScenario"), UUID(uuidString: raw) != nil,
              args.contains("-OverlappingSamples") || args.contains("-EmptyCalendar") || args.contains("-Editors")
                || args.contains("-JournalScenario") || args.contains("-PayScenario") || args.contains("-ArchiveScenario")
        else { return }
        let numbered = args.contains("-OverlappingSamples") && args.contains("-NumberedOwners")
        var a = WorkProfile(name: numbered ? "Sample" : "Sample A", zone: "UTC")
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
            if !journal && args.contains("-ProductionScenario") {
                try await productionFixture(repository, profile: a.id)
            } else if !journal && args.contains("-HourlyScenario") {
                try await hourlyFixture(repository, profile: a.id)
            }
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
        let b = WorkProfile(name: numbered ? "Sample" : "Sample B", zone: "UTC")
        let second = try await repository.commit(.save(b), revision: saved.revision)
        var owners = [a.id, b.id]
        if numbered {
            let c = WorkProfile(name: "Sample · № 1", zone: "UTC")
            let third = try await repository.commit(.save(c), revision: second.revision)
            var preferences = third.preferences
            guard let index = preferences.cards.firstIndex(where: { $0.id == .progress }) else {
                throw StoreFailure.invalid
            }
            preferences.cards[index].visible = false
            preferences.modules.insert(.workspace)
            _ = try await repository.commit(.configure(preferences), revision: third.revision)
            owners.append(c.id)
        }
        let now = Date.now
        var result = try await repository.refreshTracking()
        for (index, id) in owners.enumerated() {
            guard let policy = result.snapshot.policies[id] else { throw StoreFailure.invalid }
            let start = now.addingTimeInterval(numbered || index == 0 ? -3600 : -1800)
            let until = now.addingTimeInterval(numbered || index == 0 ? 18000 : 28800)
            let command = TrackingCommand(policy: policy, operation: .start(plan: nil, at: start, until: until),
                                          conflictsAccepted: index > 0)
            result = try await repository.perform(command, revision: result.state.revision)
        }
    }

    /// Create the same posted rule, calendar and running shift a user
    /// would have before opening the separate production inputs screen.
    static func productionFixture(_ repository: any PayStorage & TrackingRepository, profile: UUID) async throws {
        let first = try await repository.payPage(profile, request: .init())
        guard let day = WorkCalendar(timeZone: .gmt).localDay(containing: first.now) else { throw StoreFailure.invalid }
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .repeatingDays(anchor: day, length: 7),
                                             payments: [])
        let period = PayEvent(id: calendar.id, profile: profile, recorded: first.now, entry: .calendar(calendar, credit: .end))
        _ = try await repository.savePay(period, expected: first.revision)
        let page = try await repository.payPage(profile, request: .init())
        let currency = try PayCurrency("RUB")
        let price = try PayMoney(amount: PayNumber("5"), currency: currency)
        let line = try PayComponent<PayBase>(id: UUID(), formula: .piece(price, unit: "Q"))
        // Distinct gross and net values expose swapped rows in the consent sheet.
        let tax = try PayComponent<PayDeduction>(id: UUID(), formula: .percent(PayNumber("10"), of: .gross))
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [], deductions: [tax])
        let version = PayTimeline.Version(id: UUID(), effective: page.now, rules: rules, zone: "UTC", night: nil,
                                          specialDays: [], labels: [.init(component: line.id, text: "Sample Q"),
                                                                     .init(component: tax.id, text: "Sample tax")])
        let change = PayTimeline.Change(id: UUID(), recorded: page.now, retiring: nil, replacement: version, historicalReason: nil)
        let event = PayEvent(id: change.id, profile: profile, recorded: page.now, entry: .change(change))
        _ = try await repository.savePay(event, expected: page.revision)
        let state = try await repository.refreshTracking()
        guard let policy = state.snapshot.policies[profile] else { throw StoreFailure.invalid }
        let operation = TrackingOperation.start(plan: nil, at: state.snapshot.asOf, until: nil)
        _ = try await repository.perform(TrackingCommand(policy: policy, operation: operation), revision: state.state.revision)
    }

    /// Two earlier hours and one running hour at one unit per hour.
    /// Whole-unit rounding keeps the distinct totals stable during UI checks.
    static func hourlyFixture(_ repository: any PayStorage & TrackingRepository, profile: UUID) async throws {
        let first = try await repository.payPage(profile, request: .init())
        let start = first.now.addingTimeInterval(-3600)
        guard let earlier = WorkInterval(start: start.addingTimeInterval(-10_800), end: start.addingTimeInterval(-3600)),
              let anchor = WorkCalendar(timeZone: .gmt).localDay(containing: earlier.start)
        else { throw StoreFailure.invalid }
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                              scheme: .repeatingDays(anchor: anchor, length: 7), payments: [])
        let period = PayEvent(id: calendar.id, profile: profile, recorded: first.now, entry: .calendar(calendar, credit: .end))
        _ = try await repository.savePay(period, expected: first.revision)
        let page = try await repository.payPage(profile, request: .init())
        let rate = try PayMoney(amount: PayNumber("1"), currency: PayCurrency("RUB"))
        let base = PayComponent<PayBase>(id: UUID(), formula: .hourly(rate))
        let rules = try PayRules(currency: rate.currency, rounding: .init(scale: 0, mode: .down),
                                 overlap: .reject, bases: [base], additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: earlier.start, rules: rules, zone: "UTC", night: nil,
                                          specialDays: [], labels: [.init(component: base.id, text: "Sample rate")])
        let change = PayTimeline.Change(id: UUID(), recorded: page.now, retiring: nil,
                                        replacement: version, historicalReason: "Sample")
        let event = PayEvent(id: change.id, profile: profile, recorded: page.now, entry: .change(change))
        _ = try await repository.savePay(event, expected: page.revision)
        let initial = try await repository.refreshTracking()
        guard let prior = initial.snapshot.policies[profile] else { throw StoreFailure.invalid }
        let state = try await repository.perform(TrackingCommand(policy: prior, operation: .add(earlier)),
                                                 revision: initial.state.revision)
        guard let policy = state.snapshot.policies[profile] else { throw StoreFailure.invalid }
        let operation = TrackingOperation.start(plan: nil, at: start, until: nil)
        _ = try await repository.perform(TrackingCommand(policy: policy, operation: operation), revision: state.state.revision)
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
