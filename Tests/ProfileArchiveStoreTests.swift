import Foundation
import Testing
@testable import Worktact

struct ProfileArchiveStoreTests {
    private struct Fixed: WorkClock {
        let hour: Int
        func now() -> Date { Date(timeIntervalSinceReferenceDate: Double(hour * 3600)) }
    }

    private let owner = WorkProfile(name: "Example", zone: "UTC")
    private let first = LocalDay(year: 2001, month: 1, day: 1)!
    private func at(_ hour: Int) -> Date { Fixed(hour: hour).now() }

    private func open(_ folder: URL, _ hour: Int) async throws -> LocalRepository {
        let repository = LocalRepository(root: folder, clock: Fixed(hour: hour))
        _ = try await repository.open()
        return repository
    }

    private func setup(_ folder: URL, credit: PayCredit) async throws {
        let db = try await open(folder, 0)
        let saved = try await db.commit(.save(owner), revision: 0)
        var prefs = saved.preferences
        prefs.modules = [.earnings, .schedule]
        let ready = try await db.commit(.configure(prefs), revision: saved.revision)
        let editor = try await db.editor(for: owner.id)
        let wall = WallPeriod(id: UUID(), start: WallTime(hour: 8)!, end: WallTime(hour: 16)!, endDayOffset: 0)
        let kind = ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: "Daily", colorRGB: 0, periods: [wall])
        let rule = PlanVersion(id: UUID(), effective: first, pattern: .cycle(anchor: first,
                                                                         days: [[DaySlot(id: UUID(), type: kind)]]))
        let plan = TrackingCommand(policy: editor.policy, operation: .schedule(.insert(rule), types: [kind]))
        let scheduled = try await db.perform(plan, revision: ready.revision)
        let policy = try #require(scheduled.snapshot.policies[owner.id])
        let enable = TrackingCommand(policy: policy, operation: .enable(firstStart: nil, history: nil))
        _ = try await db.perform(enable, revision: scheduled.state.revision)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: owner.zone,
                                             scheme: .repeatingDays(anchor: first, length: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: owner.id, recorded: at(0), entry: .calendar(calendar, credit: credit))
        let empty = try await db.payPage(owner.id, request: .init())
        _ = try await db.savePay(start, expected: empty.revision)
        let selected = try await db.payPage(owner.id, request: .init())
        let currency = try PayCurrency("RUB")
        let hour = try PayMoney(amount: PayNumber("350"), currency: currency)
        let salary = try PayMoney(amount: PayNumber("10"), currency: currency)
        let base = UUID(), extra = UUID()
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven), overlap: .reject,
            bases: [.init(id: base, formula: .hourly(hour)), .init(id: extra, formula: .salary(salary, basis: .full))],
            additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: at(0), rules: rules, zone: owner.zone, night: nil,
            specialDays: [], labels: [.init(component: base, text: "Hourly"), .init(component: extra, text: "Salary")])
        let price = PayTimeline.Change(id: UUID(), recorded: at(0), retiring: nil,
                                       replacement: version, historicalReason: nil)
        let change = PayEvent(id: price.id, profile: owner.id, recorded: at(0), entry: .change(price))
        _ = try await db.savePay(change, expected: selected.revision)
    }

    @Test(arguments: [PayCredit.beginning, .end])
    func archiveAtFiveFreezeRestartRestoreAndReactivate(_ credit: PayCredit) async throws {
        let source = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: destination)
        }
        try await setup(source, credit: credit)
        let db = try await open(source, 5)
        let tracking = try await db.refreshTracking()
        let policy = try #require(tracking.snapshot.policies[owner.id])
        let fact = try #require(WorkInterval(start: at(1), end: at(3)))
        let worked = try await db.perform(.init(policy: policy, operation: .add(fact)), revision: tracking.state.revision)
        let archived = try await db.commit(.archive(owner.id, true), revision: worked.state.revision)
        let firstGap = ProfileArchiveGap(start: at(5), end: nil)
        #expect(archived.archiveGaps?[owner.id] == [firstGap])
        for hour in [5, 12, 49] {
            let check = try await open(source, hour)
            let page = try await check.payPage(owner.id, request: .init(day: first))
            let value = try page.projection()
            let expected: Decimal = credit == .beginning ? 710 : 700
            #expect(value.actual.settlement.gross?.amount.decimal == expected)
            #expect(value.combined == nil && value.remainingGross == nil)
            var csv = Data()
            try page.report().csv { csv.append($0) }
            #expect(!String(decoding: csv, as: UTF8.self).contains("Daily"))
        }

        let backup = try await db.export()
        let target = try await open(destination, 49)
        let preview = try await target.report(backup)
        #expect(preview.state == archived && preview.tracking.shifts == 1)
        let restored = try await target.restore(backup, revision: 0)
        let again = try await target.restore(backup, revision: restored.revision)
        #expect(again == restored)
        #expect(restored.archiveGaps?[owner.id] == [firstGap])
        let dayTwo = PayRequest(day: first.adding(days: 1))
        let inactive = try await target.payPage(owner.id, request: dayTwo)
        #expect(try inactive.projection().actual.settlement.gross?.amount.decimal == 0)
        #expect(try inactive.report().rows.allSatisfy { $0.stage == .actual })

        let resumed = try await target.commit(.archive(owner.id, false), revision: restored.revision)
        #expect(resumed.archiveGaps?[owner.id] == [.init(start: at(5), end: at(49))])
        let dayAfter = try await target.payPage(owner.id, request: dayTwo)
        #expect(try dayAfter.projection().actual.settlement.gross?.amount.decimal == 0)
        #expect(dayAfter.work.plans.isEmpty)
        let current = try await target.refreshTracking()
        let reactivated = try #require(current.snapshot.policies[owner.id])
        #expect(reactivated.consent == nil)
        let enable = TrackingCommand(policy: reactivated, operation: .enable(firstStart: nil, history: nil))
        let earlier = try await open(destination, 47)
        await #expect(throws: StoreFailure.invalid) {
            try await earlier.perform(enable, revision: current.state.revision)
        }
        _ = try await target.perform(enable, revision: current.state.revision)

        let later = try await open(destination, 67)
        let replayed = try await later.refreshTracking()
        let whole = try #require(WorkInterval(start: at(0), end: at(67)))
        let page = try await later.page(for: [owner.id], range: whole)
        #expect(page.shifts.compactMap(\.phase.start) == [at(1), at(56)])
        let second = try await later.commit(.archive(owner.id, true), revision: replayed.state.revision)
        let copy = try await later.export()
        let final = try await open(source, 75)
        let saved = try await final.restore(copy, revision: archived.revision)
        #expect(saved.archiveGaps == second.archiveGaps)
        let active = try await final.commit(.archive(owner.id, false), revision: saved.revision)
        #expect(active.archiveGaps?[owner.id] == [
            .init(start: at(5), end: at(49)), .init(start: at(67), end: at(75))
        ])
        let old = try await final.payPage(owner.id, request: dayTwo)
        #expect(try old.projection().actual.settlement.gross?.amount.decimal == 0)
        #expect(old.work.plans.isEmpty)
    }

    @Test func oldArchiveWithoutHistoryAndRejectedBackwardsClockSurviveRestart() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        var legacy = FoundationState()
        try legacy.apply(.save(owner))
        legacy.profiles[0].archived = true
        legacy.selected = nil
        legacy.preferred = nil
        let raw = try JSONEncoder().encode(legacy)
        #expect(!String(decoding: raw, as: UTF8.self).contains("archiveGaps"))
        let data = try FoundationArchive.encode(legacy)
        let db = try await open(folder, 12)
        let old = try await db.restore(data, revision: 0)
        #expect(old.archiveGaps == nil)
        let live = try await db.commit(.archive(owner.id, false), revision: old.revision)
        #expect(live.archiveGaps?[owner.id] == [.init(start: nil, end: at(12))])
        let early = try await open(folder, 8)
        await #expect(throws: StoreFailure.invalid) {
            try await early.commit(.archive(owner.id, true), revision: live.revision)
        }
        let unchanged = try await early.open()
        #expect(unchanged == live)
        let encoded = try await early.export()
        let report = try await early.report(encoded)
        #expect(report.state == live)
    }

    @Test func backupCannotReactivateAnAutomaticDecisionFromBeforeArchiving() async throws {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let db = try await open(folder, 14)
        var state = FoundationState()
        try state.apply(.save(owner))
        var settings = Preferences()
        settings.modules = [.schedule]
        try state.apply(.configure(settings))
        try state.apply(.archive(owner.id, true), at: at(5))
        try state.apply(.archive(owner.id, false), at: at(12))
        func data(consentAt hour: Int) throws -> Data {
            let kind = BreakKind(id: UUID(), name: "Rest", paid: false, countsTowardLimit: true)
            var policy = TrackingPolicy(profile: owner.id, zone: owner.zone, revision: 1,
                                        breaks: .init(kinds: [kind], defaultKind: kind.id))
            try policy.setConsent(firstStart: at(hour), now: at(hour))
            return try WorkArchive.encode(state) { emit in try emit(.policy(policy)) }
        }
        let good = try data(consentAt: 12)
        let old = try data(consentAt: 1)
        let preview = try await db.report(good)
        #expect(preview.state == state)
        await #expect(throws: StoreFailure.invalid) { try await db.restore(old, revision: 0) }
        let unchanged = try await db.open()
        #expect(unchanged == FoundationState())
    }
}
