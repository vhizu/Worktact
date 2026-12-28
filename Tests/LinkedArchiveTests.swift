import Foundation
import GRDB
import Testing
@testable import Worktact

// Repeatable synthetic repository-level check. No direct writes to SQL.
private extension LocalRepository {
    func linkedArchiveHistory(for owner: UUID) throws -> [WorkspaceEvent] {
        try access().read { db in
            try WorkspaceLedger(db: db).history(profile: owner, after: 0, limit: 32)
        }
    }
}

struct LinkedArchiveTests {
    private struct Clock: WorkClock {
        let hour: Double
        func now() -> Date { Date(timeIntervalSinceReferenceDate: hour * 3600) }
    }

    private func at(_ hour: Double) -> Date { Clock(hour: hour).now() }
    private func hours(_ a: Double, _ b: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: at(a), end: at(b)))
    }
    private func connect(_ root: URL, hour: Double = 36) async throws -> LocalRepository {
        let store = LocalRepository(root: root, clock: Clock(hour: hour))
        _ = try await store.open()
        return store
    }

    // Constant gray, complete single-scan baseline JPEG, 7x8 or 8x8.
    private func sample(width: UInt8) throws -> Data {
        var bytes = Data([0xff,0xd8,0xff,0xdb,0,67,0])
        bytes.append(Data(repeating: 1, count: 64))
        bytes.append(contentsOf: [0xff,0xc0,0,17,8,0,8,0,width,3,1,0x11,0,2,0x11,0,3,0x11,0])
        for kind: UInt8 in [0,16] {
            bytes.append(contentsOf: [0xff,0xc4,0,20,kind,1])
            bytes.append(Data(repeating: 0, count: 16))
        }
        bytes.append(contentsOf: [0xff,0xda,0,12,3,1,0,2,0,3,0,0,63,0,3,0xff,0xd9])
        try WorkspaceJPEGEnvelope.check(bytes)
        return bytes
    }

    private struct Case: Sendable {
        let archived: Bool
        let id = UUID()
        let file = UUID()
        let record = UUID()
        var profile: WorkProfile {
            var profile = WorkProfile(id: id, name: "Example", zone: "UTC")
            profile.currency = "RUB"
            return profile
        }
        var start: Double { archived ? 10 : 20 }
        var end: Double { archived ? 12 : 32 }
        var rate: String { archived ? "225" : "350" }
        var value: String { archived ? "42.08" : "-1,25" }
        var gross: Decimal { archived ? 450 : 4550 }
        var milliseconds: Int64 { archived ? 7_200_000 : 41_400_000 }
        var payment: String { archived ? "250.75" : "1005.25" }
        var paid: String { archived ? "250.25" : "1000.25" }
        var unallocated: String { archived ? "0.50" : "5.00" }
        var balance: String { archived ? "199.75" : "3549.75" }
    }
    private struct Proof: Sendable {
        let owner: Case
        let command: TrackingCommand
        let shift: ActualShift
        let original: FormEntry
        let moved: FormEntry
        let journal: JournalRecord
        let history: [WorkspaceEvent]
        let receipt: PayEvent
        let pay: PayBook
        let image: Data
    }

    private func price(_ owner: Case, in repo: LocalRepository) async throws {
        let initial = try await repo.payPage(owner.id, request: .init())
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let opened = PayEvent(id: calendar.id, profile: owner.id, recorded: initial.now, entry: .calendar(calendar, credit: .end))
        _ = try await repo.savePay(opened, expected: initial.revision)
        let current = try await repo.payPage(owner.id, request: .init())
        let currency = try PayCurrency("RUB")
        let amount = try PayMoney(amount: PayNumber(owner.rate), currency: currency)
        let base = PayComponent<PayBase>(id: UUID(), formula: .hourly(amount))
        let premium = PayComponent<PayAddition>(id: UUID(), formula: .premium(requiring: [.night],
            rate: .percent(try PayNumber("20"), hourlyBase: base.id)))
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [base], additions: [premium], deductions: [])
        let night = try NightBand(start: #require(WallTime(hour: 22)), end: #require(WallTime(hour: 6)))
        let version = PayTimeline.Version(id: UUID(), effective: initial.now, rules: rules, zone: "UTC",
            night: night, specialDays: [], labels: [.init(component: base.id, text: "Rate"),
                                                  .init(component: premium.id, text: "Night")])
        let change = PayTimeline.Change(id: UUID(), recorded: initial.now, retiring: nil,
                                        replacement: version, historicalReason: nil)
        let event = PayEvent(id: change.id, profile: owner.id, recorded: initial.now, entry: .change(change))
        _ = try await repo.savePay(event, expected: current.revision)
    }

    private func receipt(_ owner: Case, on page: PayPage) throws -> PayEvent {
        let bucket = try #require(page.window.bucket)
        let amount = try PayMoney(amount: PayNumber(owner.payment), currency: bucket.currency)
        let payment = try PaySettlement.Payment(id: UUID(), amount: amount, allocations: [bucket.id: PayNumber(owner.paid)])
        return try page.receipt(payment, received: page.now, purpose: "Partial", recorded: page.now)
    }

    private func record(_ owner: Case, in repo: LocalRepository) async throws -> Proof {
        let tracking = try await repo.refreshTracking()
        let policy = try #require(tracking.snapshot.policies[owner.id])
        let work = try hours(owner.start, owner.end)
        let command = TrackingCommand(policy: policy, operation: .add(work))
        var result = try await repo.perform(command, revision: tracking.state.revision)
        let originalWork = try await repo.page(for: [owner.id], range: work)
        let fact = try #require(originalWork.shifts.first)
        if !owner.archived {
            let kind = try #require(fact.rest.policy.defaultKind)
            let command = TrackingCommand(policy: policy,
                operation: .edit(ShiftTarget(fact), .addBreak(kind, try hours(26, 26.5))))
            result = try await repo.perform(command, revision: result.state.revision)
        }
        let details = try await repo.page(for: [owner.id], range: work)
        let shift = try #require(details.shifts.first)
        #expect(shift.phase == .finished(work))
        let measure = FormField(label: "Reading", kind: .number(.init(precision: 2, signed: true)), required: true)
        let photo = FormField(label: "Photo", kind: .photo, required: true)
        let original = try FormTemplate(profileID: owner.id, schema: .init(title: "Check", fields: [measure, photo]))
        let published = try await repo.saveWorkspace(.form(previous: nil, value: original),
            owner: owner.id, generation: result.state.revision, staged: [:])
        let number = try FormAnswer(fieldID: measure.id, value: .number(FormNumber(owner.value)))
        let image = try sample(width: owner.archived ? 7 : 8)
        let entry = try original.makeEntry([number, FormAnswer(fieldID: photo.id, value: .photo(owner.file))],
                                           basedOn: original.current.id)
        let draft = JournalDraft(occurred: at(owner.start + 1), zone: "UTC", shift: shift.id,
                                 title: "Check", form: entry)
        let saved = try await repo.saveWorkspace(.record(id: owner.record, previous: nil, draft: draft),
            owner: owner.id, generation: published.snapshot.generation, staged: [owner.file: image])
        #expect(saved.added == [owner.file])
        let pending = try await repo.payPage(owner.id, request: .init(inventory: .destinations))
        let pendingEvent = try receipt(owner, on: pending)
        let query = JournalQuery(profile: owner.id, shift: .linked(shift.id))
        let rows = try await repo.journal(query, after: nil, generation: saved.state.revision)
        let head = try #require(rows.records.first)
        #expect(head.draft == draft && head.revision == 1)
        var updated = original
        var schema = original.current.schema
        schema.fields[0].label = "Measurement"
        try updated.publish(schema, basedOn: original.current.id)
        let next = try await repo.saveWorkspace(.form(previous: original, value: updated),
            owner: owner.id, generation: saved.state.revision, staged: [:])
        var transfer = try WorkspaceFormTransfer(previous: head, target: updated)
        transfer.confirm(true)
        let command2 = try transfer.change()
        let migrated = try await repo.saveWorkspace(command2, owner: owner.id, generation: next.state.revision, staged: [:])
        await #expect(throws: StoreFailure.stale) {
            try await repo.savePay(pendingEvent, expected: pending.revision)
        }
        let latest = try await repo.payPage(owner.id, request: .init(inventory: .destinations))
        #expect(latest.book.receipts.isEmpty)
        let payment = try receipt(owner, on: latest)
        let final = try await repo.savePay(payment, expected: latest.revision)
        await #expect(throws: JournalIssue.stale) {
            try await repo.journal(query, after: nil, generation: migrated.state.revision)
        }
        let audit = try await repo.linkedArchiveHistory(for: owner.id)
        try #require(audit.count == 4)
        let read = try await repo.journal(query, after: nil, generation: final.revision)
        let record = try #require(read.records.first)
        let expected = try entry.migrating(to: updated, confirmedVersion: updated.current.id)
        #expect(audit[1].value == .record(head) && audit[3].value == .record(record))
        #expect(audit[3].migration == .init(from: original.current.id, to: updated.current.id))
        #expect(record.id == owner.record && record.revision == 2 && record.draft.shift == shift.id)
        #expect(record.draft.form == expected && expected.id == entry.id)
        let after = try await repo.payPage(owner.id, request: .init())
        return Proof(owner: owner, command: command, shift: shift, original: entry, moved: expected, journal: record,
                     history: audit, receipt: payment, pay: after.book, image: image)
    }

    private func verify(_ p: Proof, excluding other: Proof, in repo: LocalRepository, state: FoundationState) async throws {
        let o = p.owner
        let workspace = try await repo.workspace(o.id)
        #expect(workspace.profile == o.id && workspace.archived == o.archived)
        #expect(workspace.generation == state.revision && workspace.suggestedShift == nil)
        #expect(workspace.shifts.map(\.id) == [p.shift.id])
        #expect(workspace.forms.map(\.current) == [p.moved.version])
        let audit = try await repo.linkedArchiveHistory(for: o.id)
        #expect(audit == p.history)
        #expect(audit.allSatisfy { $0.profile == o.id })
        let query = JournalQuery(profile: o.id, shift: .linked(p.shift.id), template: p.moved.version.templateID)
        let page = try await repo.journal(query, after: nil, generation: state.revision)
        #expect(page.records == [p.journal] && page.next == nil)
        let all = try await repo.journal(.init(profile: o.id), after: nil, generation: state.revision)
        #expect(all == page)
        let moved = try #require(page.records.first?.draft.form)
        #expect(moved == p.moved && moved.answers == p.original.answers && moved.version.number == 2)
        #expect(moved.version.profileID == o.id && moved.id == p.original.id)
        let bytes = try await repo.photo(o.id, id: o.file)
        let foreign = try await repo.photo(o.id, id: other.owner.file)
        #expect(bytes == p.image && foreign == nil)
        let wrong = JournalQuery(profile: o.id, shift: .linked(other.shift.id))
        await #expect(throws: JournalIssue.missingLink) {
            try await repo.journal(wrong, after: nil, generation: state.revision)
        }
        let work = try await repo.page(for: [o.id], range: hours(0, 36))
        #expect(work.shifts == [p.shift])
        let finance = try await repo.payPage(o.id, request: .init())
        #expect(finance.profile.id == o.id && finance.profile.archived == o.archived)
        #expect(finance.work.facts.map(\.id) == [p.shift.id])
        #expect(finance.book == p.pay)
        #expect(finance.book.decisionCount == 3 && finance.book.receipts.count == 1)
        #expect(finance.book.history.last == p.receipt)
        #expect(finance.book.history.allSatisfy { $0.profile == o.id })
        let projection = try finance.projection()
        let paid = try PayNumber(o.paid)
        let unallocated = try PayNumber(o.unallocated)
        let balance = try PayNumber(o.balance)
        let settlement = projection.actual.settlement
        #expect(projection.actual.milliseconds == o.milliseconds)
        #expect(settlement.gross?.amount.decimal == o.gross)
        #expect(settlement.net?.amount.decimal == o.gross)
        #expect(settlement.paid.amount == paid && settlement.unallocated.amount.decimal == unallocated.decimal)
        #expect(settlement.balance?.amount == balance)
        if o.archived {
            #expect(workspace.formHistory == [p.original.version, p.moved.version])
            #expect(projection.forecastIssue == .archived && projection.combined == nil)
            await #expect(throws: TrackingIssue.inactiveProfile) {
                try await repo.savePay(p.receipt, expected: finance.revision)
            }
            let edit = WorkspaceChange.record(id: o.record, previous: p.journal, draft: p.journal.draft)
            await #expect(throws: TrackingIssue.inactiveProfile) {
                try await repo.saveWorkspace(edit, owner: o.id, generation: state.revision, staged: [:])
            }
        }
    }

    private func verifyCombined(_ p: Proof, _ frozen: Proof, in repo: LocalRepository, state: FoundationState) async throws {
        let before = try await repo.open()
        #expect(before == state)
        #expect(state.active.map(\.id) == [p.owner.id] && state.profiles.count == 2)
        try await verify(p, excluding: frozen, in: repo, state: state)
        try await verify(frozen, excluding: p, in: repo, state: state)
        let current = try await repo.payPage(p.owner.id, request: .init())
        let replay = try await repo.savePay(p.receipt, expected: current.revision)
        #expect(replay == state)
        let again = try await repo.perform(p.command, revision: state.revision)
        #expect(again.state == state)
        guard case .receipt(let item) = p.receipt.entry else { Issue.record("Missing receipt"); return }
        let changed = try current.receipt(item.payment, received: item.received, purpose: "Different", recorded: p.receipt.recorded)
        await #expect(throws: PayBook.Issue.duplicate) {
            try await repo.savePay(changed, expected: current.revision)
        }
        let confirmed = try await repo.open()
        let final = try await repo.payPage(p.owner.id, request: .init())
        #expect(confirmed == state && final.book == p.pay)
    }

    private struct Branch: Sendable {
        let row: JournalRecord
        let audit: [WorkspaceEvent]
        let payment: PayEvent
        let paid: PayNumber
        let book: PayBook
    }

    /// Two legitimate continuations of the same archive. Both advance the
    /// shared revision twice and produce the same counts and profile state.
    private func advance(_ repo: LocalRepository, base p: Proof, text: String) async throws -> Branch {
        let state = try await repo.open()
        let field = try #require(p.moved.version.schema.fields.first)
        let edited = try p.moved.editing(field.id, to: .number(FormNumber(text)))
        var draft = p.journal.draft
        draft.form = edited
        let change = WorkspaceChange.record(id: p.owner.record, previous: p.journal, draft: draft)
        let first = try await repo.saveWorkspace(change, owner: p.owner.id, generation: state.revision, staged: [:])
        let page = try await repo.payPage(p.owner.id, request: .init(inventory: .destinations))
        let bucket = try #require(page.window.bucket)
        let amount = try PayMoney(amount: PayNumber(text), currency: bucket.currency)
        let payment = PaySettlement.Payment(id: UUID(), amount: amount, allocations: [bucket.id: amount.amount])
        let event = try page.receipt(payment, received: page.now, purpose: "Second", recorded: page.now)
        let posted = try await repo.savePay(event, expected: page.revision)
        #expect(posted.revision == first.state.revision + 1 && posted.revision == state.revision + 2)
        let all = try await repo.journal(.init(profile: p.owner.id), after: nil, generation: posted.revision)
        let row = try #require(all.records.first)
        #expect(row.revision == 3 && row.draft == draft && row.id == p.journal.id)
        let audit = try await repo.linkedArchiveHistory(for: p.owner.id)
        #expect(audit.count == 5 && audit.last?.value == .record(row))
        let issued = try await repo.payPage(p.owner.id, request: .init())
        let paid = try PayNumber(p.owner.paid).adding(amount.amount)
        return Branch(row: row, audit: audit, payment: event, paid: paid, book: issued.book)
    }

    private func verifyBranch(_ result: Branch, base p: Proof, other: Proof, in repo: LocalRepository) async throws {
        let state = try await repo.open()
        try await verify(other, excluding: p, in: repo, state: state)
        let expected = result.row
        let query = JournalQuery(profile: p.owner.id, shift: .linked(p.shift.id))
        let current = try await repo.journal(query, after: nil, generation: state.revision)
        #expect(current.records == [expected] && current.next == nil)
        let history = try await repo.linkedArchiveHistory(for: p.owner.id)
        #expect(history == result.audit && Array(history.prefix(4)) == p.history)
        let data = try await repo.photo(p.owner.id, id: p.owner.file)
        #expect(data == p.image)
        let page = try await repo.payPage(p.owner.id, request: .init())
        #expect(page.book == result.book && page.book.history.last == result.payment)
        #expect(page.book.receipts.count == 2 && page.book.decisionCount == 4)
        #expect(page.work.facts.map(\.id) == [p.shift.id])
        let money = try page.projection().actual.settlement
        #expect(money.gross?.amount.decimal == 4550 && money.paid.amount == result.paid)
        #expect(money.balance?.amount.decimal == 4550 - result.paid.decimal)
        #expect(money.unallocated.amount.decimal == 5)
    }

    private func compareBranches(_ active: Proof, frozen: Proof, target: URL, archive: Data, origin: FoundationState) async throws {
        let clone = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: clone) }
        let left = try await connect(target, hour: 38)
        let right = try await connect(clone, hour: 38)
        let recovered = try await right.restore(archive, revision: 0)
        #expect(recovered == origin)
        let earlier = try await advance(left, base: active, text: "10.10")
        let later = try await advance(right, base: active, text: "20.20")
        let a = try await left.export()
        let b = try await right.export()
        let first = try await left.report(a)
        let second = try await right.report(b)
        #expect(first == second && earlier.row != later.row && earlier.paid != later.paid)
        #expect(first.tracking.workspaceRevisions == 9 && first.tracking.payDecisions == 7)
        let before = try await left.snapshots()
        await #expect(throws: StoreFailure.stale) {
            try await left.restore(b, revision: origin.revision)
        }
        try await verifyBranch(earlier, base: active, other: frozen, in: left)
        let replaced = try await left.restore(b, revision: first.state.revision)
        #expect(replaced.revision == first.state.revision + 1)
        let reopened = try await connect(target, hour: 38)
        try await verifyBranch(later, base: active, other: frozen, in: reopened)
        let repeated = try await reopened.restore(b, revision: replaced.revision)
        #expect(repeated == replaced)
        let copies = try await reopened.snapshots()
        #expect(copies.count == before.count + 1)
        let safety = try #require(copies.first { !before.contains($0) && $0.kind == .safety })
        let previous = try await reopened.data(for: safety)
        let reverted = try await reopened.restore(previous, revision: repeated.revision)
        #expect(reverted.revision == repeated.revision + 1)
        let rollback = try await connect(target, hour: 38)
        try await verifyBranch(earlier, base: active, other: frozen, in: rollback)
    }

    @Test(arguments: [false, true])
    func closedShiftsLinkedFormsPartialPaymentsAndArchivedOwnerSurviveRepeatedImport(replace: Bool) async throws {
        let staging = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let destination = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let recovery = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(at: destination)
            try? FileManager.default.removeItem(at: recovery)
        }
        let a = Case(archived: false), b = Case(archived: true)
        let setup = try await connect(staging, hour: 0)
        let first = try await setup.commit(.save(a.profile), revision: 0)
        let second = try await setup.commit(.save(b.profile), revision: first.revision)
        var options = second.preferences
        options.modules = [.workspace, .earnings]
        options.hideTodayEarnings = true
        _ = try await setup.commit(.configure(options), revision: second.revision)
        try await price(a, in: setup)
        try await price(b, in: setup)
        let writer = try await connect(staging, hour: 34)
        let older = try await record(b, in: writer)
        let active = try await record(a, in: writer)
        let beforeArchive = try await writer.open()
        let source = try await connect(staging, hour: 35)
        let state = try await source.commit(.archive(b.id, true), revision: beforeArchive.revision)
        #expect(state.preferences.hideTodayEarnings)
        try await verifyCombined(active, older, in: source, state: state)
        let reopened = try await connect(staging)
        try await verifyCombined(active, older, in: reopened, state: state)
        let archive = try await reopened.export()
        #expect(archive.starts(with: ArchiveFrames.extended))
        let target = try await connect(destination)
        let initial: FoundationState
        if replace {
            initial = try await target.commit(.save(WorkProfile(name: "Previous", zone: "UTC")), revision: 0)
        } else { initial = try await target.open() }
        let preview = try await target.report(archive)
        #expect(preview.state == state)
        #expect(preview.tracking.shifts == 2 && preview.tracking.breaks == 1)
        #expect(preview.tracking.payDecisions == 6 && preview.tracking.workspaceRevisions == 8 && preview.tracking.photos == 2)
        let before = try await target.open()
        #expect(before == initial)
        let applied = try await target.restore(archive, revision: before.revision)
        var expected = state
        expected.revision = before.revision + 1
        #expect(applied == expected)
        let copies = try await target.snapshots()
        try #require(copies.count == 1 && copies[0].kind == .safety)
        let prior = try await target.data(for: copies[0])
        let safety = try await target.report(prior)
        #expect(safety.state == before)
        try await verifyCombined(active, older, in: target, state: applied)
        let reader = try await connect(destination)
        try await verifyCombined(active, older, in: reader, state: applied)
        let repeated = try await reader.restore(archive, revision: applied.revision)
        #expect(repeated == applied)
        let after = try await reader.snapshots()
        #expect(after == copies)
        let next = try await connect(destination)
        try await verifyCombined(active, older, in: next, state: applied)
        let exported = try await next.export()
        let rerun = try await next.report(exported)
        #expect(rerun.state == applied && rerun.tracking == preview.tracking)
        let reapply = try await next.restore(exported, revision: repeated.revision)
        #expect(reapply == applied)
        let end = try await next.snapshots()
        #expect(end == copies)
        let fallback = try await connect(recovery)
        let oldState = try await fallback.restore(prior, revision: 0)
        var previous = initial
        previous.revision = oldState.revision
        #expect(oldState == previous)
        if !replace {
            try await compareBranches(active, frozen: older, target: destination, archive: archive, origin: applied)
        }
    }
}
