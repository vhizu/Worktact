import Foundation
import GRDB
import Testing
@testable import Worktact

struct ModuleChecklistEngineTests {
    private let zero = Date(timeIntervalSinceReferenceDate: 0) // Monday, 2001-01-01 UTC
    private let day = 86_400

    private func instant(_ seconds: Int) -> Date { zero.addingTimeInterval(Double(seconds)) }

    private func database(path: String = ":memory:") throws -> (DatabaseQueue, FoundationState) {
        let queue = try DatabaseQueue(path: path)
        try FoundationDatabase.prepare(queue)
        var a = WorkProfile(name: "Fixture A", zone: "UTC")
        var b = WorkProfile(name: "Fixture B", zone: "UTC")
        a.revision = 1
        b.revision = 1
        let state = FoundationState(profiles: [a, b], selected: a.id, preferred: a.id,
                                    preferences: Preferences(modules: [.workspace]), revision: 5)
        try queue.write { try FoundationDatabase.save(state, in: $0) }
        return (queue, state)
    }

    private func template(_ owner: WorkProfile, shifts: Bool = false,
                          schedule: ChecklistSchedule? = nil) throws -> ChecklistTemplate {
        let task = ChecklistDraft.Item(id: UUID(), title: "Fixture", required: false)
        let schema = ChecklistDraft(title: "Synthetic list", items: [task], atShiftStart: shifts, schedule: schedule)
        return try ChecklistTemplate(profile: owner.id, schema: schema)
    }

    @discardableResult
    private func publish(_ value: ChecklistTemplate, previous: ChecklistTemplate? = nil,
                         owner: WorkProfile, at date: Date, in db: Database) throws -> WorkspaceEvent {
        let ledger = WorkspaceLedger(db: db)
        let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: date)
        return try writer.save(.checklist(previous: previous, value: value),
                               generation: ledger.generation(owner.id), staged: [:], shift: { _ in nil },
                               validate: { _ in throw StoreFailure.invalid }) { event, _ in
            try TrackingBudget.reserve(.module(.workspace(event)), in: db)
        }
    }

    private enum Fact { case automatic, working, skipped }

    @discardableResult
    private func fact(_ owner: WorkProfile, at start: Int, kind: Fact, in db: Database) throws -> UUID {
        let span = try #require(WorkInterval(start: instant(start), end: instant(start + 5)))
        let plan = PlannedPeriod(id: OccurrenceKey(profile: owner.id, origin: .extra(UUID())), title: "Fixture",
                                 colorRGB: 0, span: span, zone: owner.zone, typeVersion: nil, source: .extra,
                                 repeatedStart: nil, repeatedEnd: nil)
        let phase: ActualShift.Phase
        switch kind {
        case .working: phase = .working(start: span.start, deadline: nil)
        case .automatic: phase = .finished(span)
        case .skipped: phase = .skipped
        }
        let row = try ActualShift(id: UUID(), profile: owner.id, zone: owner.zone,
                                  planned: kind == .working ? nil : plan,
                                  source: kind == .working ? .manual : .automatic, phase: phase,
                                  policy: BreakPolicy(kinds: []), now: span.end)
        try ShiftDatabase.write(row, in: db)
        return row.id
    }

    private func runs(_ owner: WorkProfile, in db: Database) throws -> [ChecklistRun] {
        let ledger = WorkspaceLedger(db: db)
        let generation = try ledger.generation(owner.id)
        var result: [ChecklistRun] = []
        var cursor: WorkspaceHistoryPosition?
        repeat {
            let page = try ledger.runPage(owner.id, generation: generation, group: .all, after: cursor)
            result += page.rows
            cursor = page.next
        } while cursor != nil
        return result
    }

    private func plan(_ hour: Int, minute: Int = 0, zone: String = "UTC",
                      first: LocalDay? = nil, rhythm: ChecklistSchedule.Rhythm = .every(days: 1)) throws -> ChecklistSchedule {
        let time = try #require(WallTime(hour: hour, minute: minute))
        let origin = try #require(first ?? LocalDay(year: 2001, month: 1, day: 1))
        return ChecklistSchedule(zone: zone, first: origin, rhythm: rhythm, slots: [.init(id: UUID(), time: time)])
    }

    @Test func archiveIntervalsExcludeAutomaticRunsBeforeBatchLimitsAndAllowReopeningBoundary() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        var times = try plan(1)
        times.slots = try (1...5).map { hour in
            ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: hour)))
        }
        let list = try template(owner, shifts: true, schedule: times)
        try queue.write { db in
            try publish(list, owner: owner, at: zero, in: db)
            let first = ChecklistEngine(db: db, now: instant(3600))
            #expect(try first.reconcile(state).changed)
            var reopened = state
            try reopened.apply(.archive(owner.id, true), at: instant(7200))
            try reopened.apply(.archive(owner.id, false), at: instant(14400))
            try FoundationDatabase.save(reopened, in: db)
            for index in 0..<22 {
                try fact(owner, at: 7200 + 10 * index, kind: .automatic, in: db)
            }
            let valid = try fact(owner, at: 14400, kind: .automatic, in: db)
            let engine = ChecklistEngine(db: db, now: instant(14400))
            let result = try engine.reconcile(reopened)
            #expect(result.changed && result.next == instant(18000))
            let created = try runs(owner, in: db)
            #expect(created.map(\.created).sorted() == [instant(3600), instant(14400), instant(14400)])
            #expect(created.contains { $0.source == .shift(valid) })
            #expect(try !engine.reconcile(reopened).changed)
        }
    }

    @Test func pausedWorkspaceNeverCreatesScheduledOrShiftRunsBeforeReactivation() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        var times = try plan(1)
        times.slots = try (1...5).map { hour in
            ChecklistSchedule.Slot(id: UUID(), time: try #require(WallTime(hour: hour)))
        }
        let list = try template(owner, shifts: true, schedule: times)
        try queue.write { db in
            try publish(list, owner: owner, at: zero, in: db)
            var off = state
            try off.apply(.configure(Preferences()), at: instant(7200))
            try FoundationDatabase.save(off, in: db)
            try fact(owner, at: 9000, kind: .automatic, in: db)
            let data = try FoundationArchive.encode(FoundationDatabase.read(db))
            var reopened = try FoundationArchive.decode(data)
            #expect(reopened == off)
            try reopened.apply(.configure(state.preferences), at: instant(14400))
            try reopened.apply(.configure(Preferences()), at: instant(15000))
            try reopened.apply(.configure(state.preferences), at: instant(18001))
            try FoundationDatabase.save(reopened, in: db)
            let saved = try FoundationDatabase.read(db)
            #expect(saved.workspacePauses?.count == 2)
            let engine = ChecklistEngine(db: db, now: instant(18002))
            let result = try engine.reconcile(saved)
            #expect(result.changed && result.next == instant(day + 3600))
            let created = try runs(owner, in: db)
            #expect(created.map(\.created).sorted() == [instant(3600), instant(14400)])
            #expect(try !engine.reconcile(saved).changed)
        }
    }

    @Test func automaticHistoryAndOpenFactsAreScopedAndIdempotent() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let list = try template(owner, shifts: true)
        try queue.write { db in
            try publish(list, owner: owner, at: instant(100), in: db)
            try fact(owner, at: 80, kind: .automatic, in: db)
            try fact(state.profiles[1], at: 110, kind: .automatic, in: db)
            try fact(owner, at: 120, kind: .skipped, in: db)
            let auto = try fact(owner, at: 100, kind: .automatic, in: db)
            let live = try fact(owner, at: 150, kind: .working, in: db)
            let engine = ChecklistEngine(db: db, now: instant(200))
            var off = state
            off.preferences.modules = []
            #expect(try !engine.reconcile(off).changed)
            var archived = state
            try archived.apply(.archive(owner.id, true), at: instant(200))
            #expect(try !engine.reconcile(archived).changed)
            #expect(try runs(owner, in: db).isEmpty)
            let created = try engine.reconcile(state)
            #expect(created.changed && created.next == nil)
            #expect(try !engine.reconcile(state).changed)
            let values = try runs(owner, in: db)
            #expect(values.map(\.source) == [.shift(live), .shift(auto)])
            #expect(values.map(\.created) == [instant(150), instant(100)])
            #expect(try runs(state.profiles[1], in: db).isEmpty)
            let backdated = try fact(owner, at: 130, kind: .automatic, in: db)
            #expect(try engine.reconcile(state).changed)
            let expanded = try runs(owner, in: db)
            #expect(expanded.map(\.source) == [.shift(live), .shift(backdated), .shift(auto)])
            #expect(try FoundationDatabase.read(db).revision == state.revision)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM archiveSize WHERE record LIKE 'journal/%'") == 4)
        }
    }

    @Test func closedPromptedRunExcludesShiftRunAcrossRepublishing() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let original = try template(owner)
        try queue.write { db in
            let ledger = WorkspaceLedger(db: db)
            try publish(original, owner: owner, at: zero, in: db)
            let id = try fact(owner, at: 100, kind: .working, in: db)
            let date = instant(100)
            var run = try ChecklistRun(version: original.current, source: .prompted(id), created: date)
            try run.apply(.complete, to: run.id, revision: 0, at: date)
            let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: date)
            _ = try writer.save(.run(previous: nil, value: run), generation: 1, staged: [:], shift: { key in
                guard id == key else { throw JournalIssue.wrongProfile }
                return WorkspaceShift(id: key, profile: owner.id, title: "Fixture")
            }, validate: { _ in throw StoreFailure.invalid }) { event, _ in
                try TrackingBudget.reserve(.module(.workspace(event)), in: db)
            }
            var updated = original
            var draft = original.current.schema
            draft.atShiftStart = true
            try updated.publish(draft, basedOn: original.current.id)
            try publish(updated, previous: original, owner: owner, at: date, in: db)
            let result = try ChecklistEngine(db: db, now: instant(500)).reconcile(state)
            #expect(!result.changed)
            #expect(try runs(owner, in: db) == [run])
        }
    }

    @Test func weekdaysPublicationAndSlotEditsUseCivilIdentity() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let schedule = try plan(9, rhythm: .weekdays([1, 3]))
        let original = try template(owner, schedule: schedule)
        try queue.write { db in
            try publish(original, owner: owner, at: instant(10 * 3600), in: db)
            let now = instant(2 * day + 10 * 3600)
            let first = try ChecklistEngine(db: db, now: now).reconcile(state)
            #expect(first.changed)
            #expect(first.next == instant(7 * day + 9 * 3600))
            let values = try runs(owner, in: db)
            #expect(values.map(\.created) == [instant(2 * day + 9 * 3600)])
            var updated = original
            var draft = original.current.schema
            draft.schedule?.slots[0].time = try #require(WallTime(hour: 11))
            try updated.publish(draft, basedOn: original.current.id)
            try publish(updated, previous: original, owner: owner, at: now, in: db)
            let revised = try ChecklistEngine(db: db, now: now).reconcile(state)
            #expect(!revised.changed)
            #expect(revised.next == instant(7 * day + 11 * 3600))
            #expect(try runs(owner, in: db) == values)
            var hidden = updated
            hidden.setArchived(true)
            try publish(hidden, previous: updated, owner: owner, at: now, in: db)
            let inactive = try ChecklistEngine(db: db, now: instant(20 * day)).reconcile(state)
            #expect(!inactive.changed && inactive.next == nil)
            var restored = hidden
            restored.setArchived(false)
            try publish(restored, previous: hidden, owner: owner, at: instant(20 * day), in: db)
            let resumed = try ChecklistEngine(db: db, now: instant(20 * day)).reconcile(state)
            #expect(!resumed.changed)
            #expect(resumed.next == instant(21 * day + 11 * 3600))
        }
    }

    @Test func gapIsSkippedAndRepeatedTimeUsesFirstInstantOnly() throws {
        let (queue, state) = try database()
        let zone = "America/New_York"
        let clock = WorkCalendar(timeZone: try #require(TimeZone(identifier: zone)))
        let spring = try #require(LocalDay(year: 2025, month: 3, day: 8))
        let autumn = try #require(LocalDay(year: 2025, month: 11, day: 2))
        let gap = try plan(2, minute: 30, zone: zone, first: spring)
        let fold = try plan(1, minute: 30, zone: zone, first: autumn)
        let repeated = try clock.resolve(fold.slots[0].time, on: autumn)
        let late = try #require(repeated.secondOccurrence)
        let owner = state.profiles[0]
        try queue.write { db in
            let before = try clock.dayInterval(on: spring).end.addingTimeInterval(-1)
            let nextDay = try #require(spring.adding(days: 2))
            let due = try clock.resolve(gap.slots[0].time, on: nextDay).date
            try publish(template(owner, schedule: gap), owner: owner, at: before, in: db)
            let result = try ChecklistEngine(db: db, now: due.addingTimeInterval(-1)).reconcile(state)
            #expect(!result.changed && result.clockWarning)
            #expect(result.next == due)
            let springRun = try ChecklistEngine(db: db, now: due).reconcile(state)
            #expect(springRun.changed)
            #expect(try runs(owner, in: db).map(\.created) == [due])
        }
        let other = state.profiles[1]
        try queue.write { db in
            var fallState = state
            try fallState.apply(.archive(owner.id, true), at: repeated.date)
            try publish(template(other, schedule: fold), owner: other, at: repeated.date, in: db)
            let first = try ChecklistEngine(db: db, now: repeated.date).reconcile(fallState)
            #expect(first.changed && first.clockWarning)
            let retry = try ChecklistEngine(db: db, now: late).reconcile(fallState)
            #expect(!retry.changed)
            #expect(try runs(other, in: db).map(\.created) == [repeated.date])
        }
    }

    @Test func boundedCatchupResumesAndRestoreRescansSamePublication() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let list = try template(owner, schedule: plan(1, rhythm: .every(days: 3)))
        let last = instant(72 * day + 3600)
        let event = try queue.write { try publish(list, owner: owner, at: zero, in: $0) }
        for expected in [12, 24, 25] {
            try queue.write { db in
                let result = try ChecklistEngine(db: db, now: last).reconcile(state)
                #expect(result.changed)
                #expect(result.next == (expected == 25 ? instant(75 * day + 3600) : last.addingTimeInterval(1)))
                let values = try runs(owner, in: db)
                #expect(values.count == expected)
                #expect(Set(values.map(\.id)).count == expected)
            }
        }
        try queue.write { db in
            #expect(try !ChecklistEngine(db: db, now: last).reconcile(state).changed)
            try ModuleSchema.clearForReplacement(in: db)
            try TrackingArchive.clearForReplacement(in: db)
            let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db), profile: owner, now: event.recorded)
            try TrackingBudget.reserve(.module(.workspace(event)), in: db)
            try writer.replay(event, shift: { _ in nil })
            let again = try ChecklistEngine(db: db, now: instant(3 * day + 3600)).reconcile(state)
            #expect(again.changed)
            #expect(try runs(owner, in: db).map(\.created) == [instant(3 * day + 3600), instant(3600)])
        }
    }

    @Test func budgetFailureRollsBackPositionAndEveryWrite() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let list = try template(owner, schedule: plan(0))
        try queue.write { db in
            try publish(list, owner: owner, at: zero, in: db)
            _ = try ChecklistEngine(db: db, now: zero).reconcile(state)
        }
        #expect(throws: StoreFailure.tooLarge) {
            try queue.write { db in
                try db.execute(sql: "UPDATE archiveTotal SET bytes=? WHERE id=1", arguments: [TrackingBudget.limit])
                _ = try ChecklistEngine(db: db, now: instant(day)).reconcile(state)
            }
        }
        #expect(throws: StoreFailure.stale) {
            try queue.write { db -> Void in
                let pending = try ChecklistEngine(db: db, now: instant(day)).reconcile(state)
                #expect(pending.changed)
                // Simulate a later failure in the owning transaction.
                throw StoreFailure.stale
            }
        }
        try queue.write { db in
            let before = try runs(owner, in: db)
            #expect(before.count == 1)
            let retry = try ChecklistEngine(db: db, now: instant(day)).reconcile(state)
            #expect(retry.changed)
            #expect(try runs(owner, in: db).count == 2)
        }
    }

    @Test func multipleClocksAndPublicationUseTheEarliestOutstandingTimer() throws {
        let (queue, state) = try database()
        let owner = state.profiles[0]
        let other = state.profiles[1]
        var schedule = try plan(22, rhythm: .every(days: 7))
        let earlier = try #require(WallTime(hour: 5, minute: 0, second: 1))
        schedule.slots.append(.init(id: UUID(), time: earlier))
        let start = instant(7 * day + 5 * 3600 + 1)
        let publication = instant(6 * day)
        try queue.write { db in
            try publish(template(owner, schedule: schedule), owner: owner, at: publication, in: db)
            try publish(template(other, schedule: plan(8)), owner: other, at: instant(7 * day), in: db)
            let before = try ChecklistEngine(db: db, now: instant(7 * day)).reconcile(state)
            #expect(!before.changed && before.next == start)
            let first = try ChecklistEngine(db: db, now: start).reconcile(state)
            #expect(first.changed && first.next == instant(7 * day + 8 * 3600))
            let second = try ChecklistEngine(db: db, now: instant(7 * day + 8 * 3600)).reconcile(state)
            #expect(second.changed && second.next == instant(7 * day + 22 * 3600))
            #expect(try runs(owner, in: db).map(\.created) == [start])
            #expect(try runs(other, in: db).map(\.created) == [instant(7 * day + 8 * 3600)])
        }
    }

    @Test func coldScanProgressesWithNoNewWritesAndFillsEarlierHoles() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appending(path: "synthetic.sqlite").path
        let (first, state) = try database(path: path)
        let owner = state.profiles[0]
        let schedule = try plan(0)
        let list = try template(owner, schedule: schedule)
        try first.write { db in
            try publish(list, owner: owner, at: zero, in: db)
            let ledger = WorkspaceLedger(db: db)
            for n in 0...193 where n != 192 {
                let date = try #require(schedule.first.adding(days: n))
                let key = ChecklistKey(profile: owner.id, template: list.id,
                                       source: .scheduled(slot: schedule.slots[0].id, day: date))
                let snapshot = try WorkspaceSnapshot(profile: owner.id, profileName: owner.name, zone: .gmt,
                                                     generation: ledger.generation(owner.id), checklists: [list])
                let tx = WorkspaceTransaction(snapshot: snapshot, head: nil, shifts: [], files: [])
                let event = try #require(try tx.automatic(key, at: instant(n * day)))
                try TrackingBudget.reserve(.module(.workspace(event)), in: db)
                try ledger.insert(event, checkedBy: tx)
            }
            let preflight = try ChecklistEngine(db: db, now: instant(191 * day)).reconcile(state)
            #expect(!preflight.changed)
        }
        let next = try DatabaseQueue(path: path)
        try FoundationDatabase.prepare(next)
        let now = instant(194 * day)
        let scan = try next.write { try ChecklistEngine(db: $0, now: now).reconcile(state) }
        #expect(!scan.changed)
        #expect(scan.next == now.addingTimeInterval(1))
        try next.write { db in
            let more = try ChecklistEngine(db: db, now: now).reconcile(state)
            #expect(more.changed)
            #expect(more.next == instant(195 * day))
            let values = try runs(owner, in: db)
            #expect(values.count == 195)
            #expect(Set(values.map(\.id)).count == 195)
            #expect(values.prefix(3).map(\.created) == [instant(194 * day), instant(193 * day), instant(192 * day)])
        }
    }
}
