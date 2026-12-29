import Foundation
import GRDB
import Testing
@testable import Worktact

struct ModuleLedgerTests {
    private let profile = UUID()
    private let other = UUID()
    private let now = Date(timeIntervalSinceReferenceDate: 500)

    private func database() throws -> DatabaseQueue {
        let queue = try DatabaseQueue(path: ":memory:")
        try queue.write { db in
            try db.execute(sql: "CREATE TABLE profile(id BLOB PRIMARY KEY NOT NULL)")
            try db.execute(sql: "INSERT INTO profile(id) VALUES(?),(?)", arguments: [profile, other])
            try ModuleSchema.install(in: db)
            try ModuleSchema.installBalances(in: db)
            try ModuleSchema.installFactors(in: db)
        }
        return queue
    }

    @Test func scheduleRevisionKeepsOneWindowTwoPostingsAndCompleteAudit() throws {
        let queue = try database()
        let f = try PayScheduleFixture(owner: profile)
        let revision = try f.edit(f.page(f.book))
        let saved = try queue.write { db in
            let ledger = PayLedger(db: db)
            var book = PayBook(profile: f.profile.id)
            for event in f.book.history { book = try ledger.insert(event, after: book) }
            let updated = try ledger.insert(revision, after: book)
            #expect(try ledger.insert(revision, after: updated) == updated)
            return updated
        }
        try queue.read { db in
            let ledger = PayLedger(db: db)
            let replay = try ledger.read(profile: f.profile.id)
            #expect(replay == saved && replay.history == f.book.history + [revision])
            #expect(try ledger.read(profile: f.profile.id, from: f.book) == replay)
            #expect(try f.csv(replay) == f.csv(f.book))
            let updated = try f.page(replay)
            #expect(updated.window.bucket == f.bucket && updated.window.calendar?.id == f.calendar.id)
            let settlement = try updated.projection().actual.settlement
            #expect(settlement.gross?.amount.decimal == 720 && settlement.paid.amount.decimal == 350)
            #expect(settlement.balance?.amount.decimal == 370)
            #expect(try updated.report().rows.filter { $0.kind == .receipt }.count == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payWindow") == 1)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payPosting") == 2)
            #expect(try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM payDecision WHERE kind='calendar'") == 2)
            var audit = ModuleAudit(db: db)
            var inspected = [PayEvent]()
            try audit.pay(profile: f.profile.id) { if case .pay(let event) = $0 { inspected.append(event) } }
            try audit.verifyCounts()
            #expect(inspected == replay.history)
        }
    }

    @Test func scopedPreviewChecksReactivatedUnitsAndRetainsOnlyLatestInputs() throws {
        let owner = WorkProfile(id: profile, name: "Test", zone: "UTC")
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .repeatingDays(anchor: day, length: 1), payments: [])
        let price = try PayMoney(amount: PayNumber("10"), currency: PayCurrency("EUR"))
        let line = PayComponent<PayBase>(id: UUID(), formula: .fixed(price, basis: .perUnit("Q")))
        let rules = try PayRules(currency: price.currency, rounding: .init(scale: 2, mode: .nearestEven), overlap: .reject,
                                 bases: [line], additions: [], deductions: [])
        func rate(_ hour: Int) -> PayTimeline.Version {
            .init(id: UUID(), effective: Date(timeIntervalSinceReferenceDate: Double(hour * 3600)),
                  rules: rules, zone: "UTC", night: nil, specialDays: [], labels: [.init(component: line.id, text: "Base")])
        }
        func event(_ value: PayTimeline.Version) -> PayEvent {
            let change = PayTimeline.Change(id: UUID(), recorded: now, retiring: nil, replacement: value, historicalReason: nil)
            return PayEvent(id: change.id, profile: profile, recorded: now, entry: .change(change))
        }
        let first = rate(1), target = rate(20), last = rate(48)
        let unit = UUID()
        func input(_ rate: PayTimeline.Version, _ bucket: PayBucket, _ units: [UUID], after id: UUID? = nil) -> PayEvent {
            let fields = PayInputs(version: rate.id, fields: [.units("Q", earned: [], remaining: units)])
            return PayEvent(id: UUID(), profile: profile, recorded: now, entry: .factors(fields, destination: bucket, replacing: id))
        }
        let a = try PayBucket(id: UUID(), calendar: calendar.id, first: #require(day.adding(days: 1)), currency: price.currency)
        let b = try PayBucket(id: UUID(), calendar: calendar.id, first: #require(day.adding(days: 2)), currency: price.currency)
        let assignment = input(last, b, [unit])
        let queue = try database()
        try queue.write { db in
            let ledger = PayLedger(db: db)
            let start = PayEvent(id: calendar.id, profile: profile, recorded: now, entry: .calendar(calendar, credit: .end))
            for item in [start, event(first), input(first, a, [unit]), event(target), event(last), assignment] {
                _ = try ledger.insert(item, after: ledger.forWrite(item))
            }
            let request = PayRequest(day: day, currency: "EUR", inventory: .future)
            func preview() throws -> PayPage {
                let book = try ledger.statement(owner, request: request, now: now)
                return try PayPage(profile: owner, book: book, workRevision: 1, request: request, now: now) { _ in
                    (PayWorkSource(profile: profile, plans: [], facts: []), [:])
                }
            }
            let proposal = PayFutureChange(target: target, replacement: nil)
            let full = try ledger.read(profile: profile)
            #expect(full.history.count == 6)
            #expect(try preview().book.history.count == 4)
            #expect(throws: PayFutureIssue.conflictingInputs) { try proposal.candidate(page: preview(), id: UUID()) }
            let release = input(last, b, [], after: assignment.id)
            let prior = try ledger.forWrite(release)
            #expect(prior.history.count == 4 && prior.inputs.count == 1)
            _ = try ledger.insert(release, after: prior)
            let stale = input(last, b, [unit], after: assignment.id)
            #expect(throws: PayBook.Issue.stale) { try ledger.insert(stale, after: ledger.forWrite(stale)) }
            try db.execute(sql: "DROP TABLE payFactorHead")
            try ModuleSchema.installFactors(in: db)
            let withdrawal = try proposal.candidate(page: preview(), id: UUID()).event
            _ = try ledger.insert(withdrawal, after: ledger.forWrite(withdrawal))
            let duplicate = input(last, b, [unit], after: release.id)
            #expect(throws: PayBook.Issue.duplicate) { try ledger.insert(duplicate, after: ledger.forWrite(duplicate)) }
            let result = try ledger.read(profile: profile)
            #expect(result.history == full.history + [release, withdrawal])
            var audit = ModuleAudit(db: db)
            try audit.pay(profile: profile) { _ in }
            try audit.verifyCounts()
        }
    }

    @Test func writingQuantityDoesNotReplayUnrelatedPeriodsOrOldAnswers() throws {
        let owner = WorkProfile(id: profile, name: "Test", zone: "UTC")
        let first = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .repeatingDays(anchor: first, length: 1), payments: [])
        let price = try PayMoney(amount: PayNumber("10"), currency: PayCurrency("EUR"))
        let line = PayComponent<PayBase>(id: UUID(), formula: .piece(price, unit: "Q"))
        let rules = try PayRules(currency: price.currency, rounding: .init(scale: 2, mode: .nearestEven), overlap: .reject,
                                 bases: [line], additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: now, rules: rules, zone: "UTC", night: nil, specialDays: [],
                                          labels: [.init(component: line.id, text: "Rate")])
        let change = PayTimeline.Change(id: UUID(), recorded: now, retiring: nil, replacement: version, historicalReason: nil)
        let start = PayEvent(id: calendar.id, profile: profile, recorded: now, entry: .calendar(calendar, credit: .end))
        let rate = PayEvent(id: change.id, profile: profile, recorded: now, entry: .change(change))
        let input = try PayInputs(version: version.id, fields: [.quantity("Q", earned: PayNumber("1"), remaining: nil)])
        let queue = try database()
        try queue.write { db in
            let ledger = PayLedger(db: db)
            var book = try ledger.insert(start, after: PayBook(profile: profile))
            book = try ledger.insert(rate, after: book)
            for i in 0...288 {
                let day = try #require(first.adding(days: i * 30))
                let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: day, currency: price.currency)
                let stamp = now.addingTimeInterval(Double(86400 * i * 30))
                let item = PayEvent(id: UUID(), profile: profile, recorded: stamp,
                                    entry: .factors(input, destination: bucket, replacing: nil))
                if i < 288 { book = try ledger.insert(item, after: book); continue }
                let request = PayRequest(day: day, currency: "EUR")
                let current = try ledger.statement(owner, request: request, now: stamp)
                let prior = try ledger.forWrite(item)
                #expect(current.history == [start, rate] && prior.history == [start, rate])
                #expect(prior.inputs.isEmpty && prior.decisionCount == 290)
                _ = try ledger.insert(item, after: prior)
                let revised = PayEvent(id: UUID(), profile: profile, recorded: stamp,
                                       entry: .factors(input, destination: bucket, replacing: item.id))
                let edit = try ledger.forWrite(revised)
                #expect(edit.inputs.count == 1 && edit.history == [start, rate])
                _ = try ledger.insert(revised, after: edit)
                let full = try ledger.read(profile: profile)
                #expect(full.history == book.history + [item, revised])
                #expect(full.factors(for: bucket, version: version.id)?.id == revised.id)
            }
        }
    }

    @Test func oneDayReadKeepsOnlyItsOwnPostingsAndPagesTheProfileHistory() throws {
        let queue = try database()
        let owner = WorkProfile(id: profile, name: "Test", zone: "UTC")
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
            scheme: .repeatingDays(anchor: day, length: 1), payments: [])
        let currency = try PayCurrency("EUR")
        try queue.write { db in
            let ledger = PayLedger(db: db)
            var book = PayBook(profile: profile)
            let start = PayEvent(id: calendar.id, profile: profile, recorded: now, entry: .calendar(calendar, credit: .end))
            book = try ledger.insert(start, after: book)
            let chosen = PayBucket(id: UUID(), calendar: calendar.id, first: day, currency: currency)
            var ids = [UUID]()
            let amount = try PayMoney(amount: PayNumber("10.25"), currency: currency)
            for index in 0..<288 {
                let first = try #require(day.adding(days: -index * 30))
                let bucket = index == 0 ? chosen : PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency)
                let payment = try PaySettlement.Payment(id: UUID(), amount: amount, allocations: [bucket.id: PayNumber("10")])
                let receipt = PayEvent.Receipt(payment: payment, received: now, purpose: "Test", destinations: [bucket])
                let event = PayEvent(id: payment.id, profile: profile, recorded: now, entry: .receipt(receipt))
                book = try ledger.insert(event, after: book)
                ids.append(payment.id)
            }
            let request = PayRequest(day: day, currency: "EUR")
            let current = try ledger.statement(owner, request: request, now: now)
            #expect(current.decisionCount == 289 && current.latest == ids.last)
            #expect(current.history.count == 2 && current.receipts.count == 1)
            #expect(current.buckets.count == 1 && current.buckets[chosen.id] == chosen)
            #expect(try ledger.reminderCalendars(profile).history == [start])
            let source = PayWorkSource(profile: profile, plans: [], facts: [])
            let projection = try PayProjection(book: current, bucket: chosen, source: source, asOf: now)
            let full = try PayProjection(book: book, bucket: chosen, source: source, asOf: now)
            #expect(projection.actual.settlement == full.actual.settlement)
            #expect(projection.actual.settlement.paid.amount.decimal == 10)
            #expect(projection.actual.settlement.unallocated.amount.decimal == 72)
            let selected = try ledger.statement(owner, request: .init(day: day, currency: "EUR", inventory: .destinations), now: now)
            #expect(selected.buckets.count == 288 && selected.receipts.count == 1 && selected.sameSource(as: current))
            let revision = PayRevision(profile: profile, profileRevision: owner.revision, lastEvent: current.latest, workRevision: 1)
            var before: Int?
            var listed = [UUID]()
            repeat {
                let page = try ledger.operations(revision, bucket: chosen, before: before)
                #expect(page.events.count <= 32)
                listed.append(contentsOf: page.events.map(\.id))
                before = page.before
            } while before != nil
            #expect(listed == Array(ids.reversed()))
            let payment = try PaySettlement.Payment(id: UUID(), amount: amount, allocations: [chosen.id: PayNumber("5")])
            let value = PayEvent.Receipt(payment: payment, received: now, purpose: "Test", destinations: [chosen])
            let extra = PayEvent(id: payment.id, profile: profile, recorded: now, entry: .receipt(value))
            let prior = try ledger.forWrite(extra)
            #expect(prior.history == [start] && prior.latest == current.latest)
            _ = try ledger.insert(extra, after: prior)
            #expect(throws: StoreFailure.stale) { try ledger.operations(revision, bucket: chosen, before: nil) }
            let complete = try ledger.read(profile: profile)
            #expect(complete.history.count == 290 && complete.history.last == extra)
            #expect(try ledger.remainders(profile) == complete.unmatched)
            let retry = try ledger.forWrite(extra)
            #expect(try ledger.insert(extra, after: retry) == retry)
            try db.execute(sql: "DROP TABLE payRemainder; DROP INDEX pay_history")
            try ModuleSchema.installBalances(in: db)
            #expect(try ledger.remainders(profile) == complete.unmatched)
        }
    }

    @Test func historicalAdjustmentOverflowRemainsReadableAfterRestoreAndRepair() throws {
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let fixture = try PayScheduleFixture(owner: profile)
        let current = try fixture.page(fixture.book)
        func delta(_ direction: PaySettlement.Adjustment.Direction, _ amount: String) throws -> PayEvent {
            let money = try PayMoney(amount: PayNumber(amount), currency: fixture.bucket.currency)
            let value = PaySettlement.Adjustment(id: UUID(), period: fixture.bucket.id, amount: money,
                                                 direction: direction, reason: "Test")
            return try current.adjustment(value, date: fixture.now, recorded: fixture.now)
        }
        let initial = try delta(.increaseGross, "999999999999999279.99999999")
        let crossing = try delta(.increaseGross, "0.00000001")
        let original = try database()
        try original.write { db in
            var book = PayBook(profile: profile)
            for item in fixture.book.history + [initial, crossing] {
                book = try PayLedger(db: db).insert(item, after: book, restoring: true)
            }
        }
        let data = try original.read { try exported($0, files: files) }
        let copy = try database()
        try copy.write { db in
            try imported(data, db: db, files: files, shift: backupShift)
            #expect(try exported(db, files: files) == data)
            let ledger = PayLedger(db: db)
            let statement = try ledger.statement(fixture.profile, request: .init(), now: fixture.now)
            let page = try fixture.page(statement)
            let exact = "1000000000000000000"
            #expect(try page.projection().actual.settlement.gross?.amount.decimal.description == exact)
            let rows = try page.report().rows
            #expect(rows.first { $0.kind == .gross }?.amount?.decimal.description == exact)
            let repair = try delta(.reduceGross, "0.00000001")
            _ = try ledger.insert(repair, after: ledger.forWrite(repair))
            let next = try fixture.page(ledger.read(profile: profile))
            #expect(try next.projection().actual.settlement.gross?.amount.decimal.description == "999999999999999999.99999999")
            _ = try next.report()
        }
    }

    @Test func legacyTotalsSurviveMigrationScopedReadsAndArchiveWithoutWeakeningNewWrites() throws {
        let owner = WorkProfile(id: profile, name: "Test", zone: "UTC")
        let day = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let bucket = try PayBucket(id: UUID(), calendar: calendar.id, first: day, currency: PayCurrency("EUR"))
        let amount = try PayNumber("999999999999999999.00000001")
        let small = try PayNumber("1")
        func receipt(_ value: PayNumber, allocated: Bool) -> PayEvent {
            let money = PayMoney(amount: value, currency: bucket.currency)
            let payment = PaySettlement.Payment(id: UUID(), amount: money, allocations: allocated ? [bucket.id: value] : [:])
            let data = PayEvent.Receipt(payment: payment, received: now, purpose: "Test", destinations: allocated ? [bucket] : [])
            return PayEvent(id: payment.id, profile: profile, recorded: now, entry: .receipt(data))
        }
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let queue = try database()
        let events = [PayEvent(id: calendar.id, profile: profile, recorded: now, entry: .calendar(calendar, credit: .end)),
                      receipt(amount, allocated: false), receipt(small, allocated: false),
                      receipt(amount, allocated: true), receipt(small, allocated: true)]
        let expected = try PayReceiptTotal(stored: "1000000000000000000.00000001")
        try queue.write { db in
            let ledger = PayLedger(db: db)
            var book = PayBook(profile: profile)
            for event in events { book = try ledger.insert(event, after: book, restoring: true) }
            try db.execute(sql: "DROP TABLE payFactorHead; DROP TABLE payRemainder; DROP INDEX pay_history")
            try ModuleSchema.installBalances(in: db)
            try ModuleSchema.installFactors(in: db)
            #expect(try ledger.read(profile: profile) == book)
            #expect(try ledger.remainders(profile)["EUR"] == expected)
            let current = try ledger.statement(owner, request: .init(day: day, currency: "EUR"), now: now)
            #expect(current.receipts.count == 2 && current.unmatched["EUR"] == expected)
            let work = PayWorkSource(profile: profile, plans: [], facts: [])
            let projection = try PayProjection(book: current, bucket: bucket, source: work, asOf: now)
            let actual = projection.actual.settlement
            #expect(actual.paid.amount.decimal == expected.decimal)
            #expect(actual.net == nil && actual.balance == nil)
            let zero = PayMoney(amount: .zero, currency: bucket.currency)
            let known = PayEstimate(appliedVersion: nil, lines: [], base: zero, gross: zero, deducted: zero, net: zero)
            let priced = try PaySettlement(period: bucket.id, currency: bucket.currency, actual: known,
                                           adjustments: [], payments: current.receipts.map(\.payment))
            #expect(priced.balance?.amount.decimal == -expected.decimal)
            #expect(throws: PayError.precisionLimit) { try JSONEncoder().encode(actual.paid) }
            let report = try PayStatement(book: current, bucket: bucket, name: owner.name, source: work, labels: [:], asOf: now)
            #expect(report.rows.first { $0.kind == .paid }?.amount?.decimal == expected.decimal)
            let next = try #require(day.adding(days: 31))
            let request = PayRequest(day: next, currency: "EUR")
            let other = try ledger.statement(owner, request: request, now: now)
            let page = try PayPage(profile: owner, book: other, workRevision: 1, request: request, now: now) { _ in
                (PayWorkSource(profile: profile, plans: [], facts: []), [:])
            }
            #expect(try page.projection().actual.settlement.unallocated.amount == expected)
            for allocated in [false, true] {
                let extra = receipt(small, allocated: allocated)
                #expect(throws: PayError.precisionLimit) { try ledger.insert(extra, after: ledger.forWrite(extra)) }
            }
            #expect(try ledger.read(profile: profile) == book)
        }
        let data = try queue.read { try exported($0, files: files) }
        #expect(data == events.map(ModuleRecord.pay))
        let copy = try database()
        try copy.write { db in
            try imported(data, db: db, files: files, shift: backupShift)
            #expect(try exported(db, files: files) == data)
            #expect(try PayLedger(db: db).remainders(profile)["EUR"] == expected)
        }
        for invalid in ["", "-1", "01", "1.", "1e18", "1.000000001", "10000000000000000000000000000"] {
            #expect(throws: PayError.invalidNumber) { try PayReceiptTotal(stored: invalid) }
        }
    }

    @Test func scopedWriteRefusesOverflowWithoutMutatingTheReceiptIndex() throws {
        let queue = try database()
        let currency = try PayCurrency("EUR")
        func receipt(_ text: String) throws -> PayEvent {
            let amount = try PayMoney(amount: PayNumber(text), currency: currency)
            let payment = PaySettlement.Payment(id: UUID(), amount: amount, allocations: [:])
            let value = PayEvent.Receipt(payment: payment, received: now, purpose: "Test", destinations: [])
            return PayEvent(id: payment.id, profile: profile, recorded: now, entry: .receipt(value))
        }
        let initial = try receipt("999999999999999999")
        let overflow = try receipt("1")
        try queue.write { db in
            let ledger = PayLedger(db: db)
            _ = try ledger.insert(initial, after: ledger.forWrite(initial))
        }
        #expect(throws: PayError.precisionLimit) {
            try queue.write { db in
                let ledger = PayLedger(db: db)
                _ = try ledger.insert(overflow, after: ledger.forWrite(overflow))
            }
        }
        try queue.read { db in
            let ledger = PayLedger(db: db)
            let result = try ledger.read(profile: profile)
            #expect(result.history == [initial])
            #expect(try ledger.remainders(profile) == result.unmatched)
        }
    }

    @Test func scopedPaymentHistorySurvivesReplayAndRejectsAnOldPreview() throws {
        let queue = try database()
        let empty = PayBook(profile: profile)
        let day = LocalDay(year: 2001, month: 1, day: 1)!
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: profile, recorded: now, entry: .calendar(calendar, credit: .end))
        let after = try queue.write { try PayLedger(db: $0).insert(start, after: empty) }
        let key = try PayBucket(id: UUID(), calendar: calendar.id, first: day, currency: PayCurrency("EUR"))
        let amount = try PayNumber("10000000000000001.00000045")
        let money = PayMoney(amount: amount, currency: key.currency)
        let value = PaySettlement.Payment(id: UUID(), amount: money, allocations: [key.id: amount])
        let receipt = PayEvent.Receipt(payment: value, received: now, purpose: "A", destinations: [key])
        let posted = PayEvent(id: value.id, profile: profile, recorded: now, entry: .receipt(receipt))
        let full = try queue.write { try PayLedger(db: $0).insert(posted, after: after) }
        #expect(throws: StoreFailure.stale) {
            try queue.write { try PayLedger(db: $0).insert(posted, after: after) }
        }
        try queue.write { db in
            let ledger = PayLedger(db: db)
            let retry = try ledger.insert(posted, after: full)
            #expect(retry == full)
            #expect(try ledger.read(profile: profile) == full)
            #expect(try ledger.read(profile: profile, from: after) == full)
            #expect(try ledger.history(profile: other, after: 0, limit: 16).isEmpty)
            let exact = try String.fetchOne(db, sql: "SELECT amount FROM payPosting WHERE period=?", arguments: [key.id])
            #expect(exact == amount.decimal.description)
            try ModuleSchema.clearForReplacement(in: db)
            #expect(try ledger.read(profile: profile).history.isEmpty)
        }
    }

    @Test func sparseJournalTraversesBothDirectionsAndRejectsStaleCursors() throws {
        let queue = try database()
        let ids = try queue.write { db in
            let ledger = WorkspaceLedger(db: db)
            var keys = [UUID]()
            for index in 0..<75 {
                let key = UUID()
                let draft = JournalDraft(occurred: now, zone: "UTC", title: index % 5 == 0 ? "Match" : "Other")
                let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: index)
                let frame = WorkspaceTransaction(snapshot: source, head: nil, shifts: [], files: [])
                let event = try frame.prepare(.record(id: key, previous: nil, draft: draft), at: now)
                try ledger.insert(event, checkedBy: frame)
                if index % 5 == 0 { keys.append(key) }
            }
            return keys.sorted { $0.uuidString < $1.uuidString }
        }
        try queue.read { db in
            let ledger = WorkspaceLedger(db: db)
            for order in [JournalQuery.Order.oldest, .newest] {
                var query = JournalQuery(profile: profile)
                query.order = order
                query.text = "match"
                var seen = [UUID]()
                var cursor: JournalQuery.Cursor?
                var attempts = 0
                repeat {
                    let page = try ledger.page(query, after: cursor, expected: 75, limit: 2, budget: 3)
                    seen += page.records.map(\.id)
                    cursor = page.next
                    attempts += 1
                    #expect(attempts <= 75)
                } while cursor != nil && attempts <= 75
                #expect(seen == (order == .oldest ? ids : Array(ids.reversed())))
            }
            #expect(try ledger.generation(other) == 0)
            #expect(throws: JournalIssue.stale) {
                try ledger.page(JournalQuery(profile: profile), after: nil, expected: 74)
            }
            #expect(try ledger.history(profile: profile, after: 70, limit: 5).map(\.number) == [71, 72, 73, 74, 75])
        }
    }

    @Test func interruptedReplacementPreservesReferencedFilesAndDetectsCorruption() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let data = Data([4, 5, 6]), id = UUID()
        try queue.write { db in
            try WorkspaceLedger(db: db, files: files).addPhoto(id, profile: profile, jpeg: data) { bytes in
                #expect(bytes == data)
            }
        }
        let unrelated = files.directory.appending(path: "extra.pending")
        try Data().write(to: unrelated)
        try queue.read { try files.reconcile(in: $0) }
        #expect(throws: StoreFailure.invalid) {
            try queue.write { db throws -> Void in
                try files.markReplacement(in: db)
                try ModuleSchema.clearForReplacement(in: db)
                throw StoreFailure.invalid
            }
        }
        try queue.read { db throws -> Void in
            try files.reconcile(in: db)
            let ledger = WorkspaceLedger(db: db, files: files)
            #expect(try ledger.photo(id, profile: profile) == data)
            let list = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
            let name = try #require(list.first(where: { $0.hasSuffix(".jpg") }))
            #expect(list.count == 2)
            try Data([6, 5, 4]).write(to: files.directory.appending(path: name))
            #expect(throws: StoreFailure.damaged) { try ledger.photo(id, profile: profile) }
            let marker = files.directory.appending(path: name).deletingPathExtension().appendingPathExtension("pending")
            try Data([1]).write(to: marker)
            #expect(throws: StoreFailure.damaged) { try files.markReplacement(in: db) }
            try FileManager.default.removeItem(at: marker)
        }
        #expect(throws: StoreFailure.damaged) {
            try queue.write { db in
                let owner = WorkProfile(id: profile, name: "A", zone: "UTC")
                let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db, files: files), profile: owner, now: now)
                let draft = JournalDraft(occurred: now, zone: "UTC", title: "Test", files: [id])
                return try writer.save(.record(id: UUID(), previous: nil, draft: draft), generation: 0,
                    staged: [:], shift: { _ in nil }, validate: { _ in }, reserve: { _, _ in })
            }
        }
        try queue.write { db in
            try files.markReplacement(in: db)
            try ModuleSchema.clearForReplacement(in: db)
        }
        try queue.read { try files.reconcile(in: $0) }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
        #expect(remaining == ["extra.pending"])
    }

    @Test func writerRequiresOwnedShiftAndSavesOnlyReferencedFilesWithTheJournalHead() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let owner = WorkProfile(id: profile, name: "A", zone: "UTC")
        let image = UUID(), unused = UUID(), shift = UUID(), record = UUID()
        let data = Data([1, 2, 3])
        let draft = JournalDraft(occurred: now, zone: "UTC", shift: shift, title: "Entry", files: [image])
        let change = WorkspaceChange.record(id: record, previous: nil, draft: draft)
        func submit(_ shiftOwner: UUID, fail: Bool = false) throws -> WorkspaceEvent {
            try queue.write { db in
                let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db, files: files), profile: owner, now: now)
                return try writer.save(change, generation: 0, staged: [image: data, unused: Data()],
                                       shift: { WorkspaceShift(id: $0, profile: shiftOwner, title: "A") },
                                       validate: { if $0 != data { throw StoreFailure.invalid } },
                                       reserve: { event, staged in
                    #expect(event.value.fileIDs == [image] && staged == [image: data])
                    if fail { throw StoreFailure.tooLarge }
                })
            }
        }
        #expect(throws: JournalIssue.missingLink) { try submit(other) }
        #expect(throws: StoreFailure.tooLarge) { try submit(profile, fail: true) }
        try queue.read { db throws -> Void in
            let ledger = WorkspaceLedger(db: db, files: files)
            try files.reconcile(in: db)
            let listing = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
            #expect(listing.isEmpty)
            #expect(try ledger.photo(image, profile: profile) == nil)
            #expect(try ledger.generation(profile) == 0)
        }
        let event = try submit(profile)
        #expect(throws: JournalIssue.stale) { try submit(profile) }
        let result = try queue.read { db in
            let ledger = WorkspaceLedger(db: db, files: files)
            try files.reconcile(in: db)
            #expect(try ledger.photo(image, profile: profile) == data)
            #expect(try ledger.photo(unused, profile: profile) == nil)
            return try ledger.record(profile: profile, id: record)
        }
        let current = try #require(result)
        #expect(event.value == .record(current))
        let deleted = try queue.write { db in
            let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db, files: files), profile: owner, now: now)
            return try writer.save(.delete(current), generation: 1, staged: [:],
                shift: { WorkspaceShift(id: $0, profile: profile, title: "A") },
                validate: { _ in throw StoreFailure.invalid }, reserve: { _, staged in #expect(staged.isEmpty) })
        }
        let copy = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: copy.directory) }
        let restored = try database()
        #expect(throws: JournalIssue.missingLink) {
            try restored.write { db in
                let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db, files: copy), profile: owner, now: now)
                try writer.replay(event) { WorkspaceShift(id: $0, profile: profile, title: "A") }
            }
        }
        try restored.write { db in
            let ledger = WorkspaceLedger(db: db, files: copy)
            try ledger.addPhoto(image, profile: profile, jpeg: data) { bytes in #expect(bytes == data) }
            var historical = owner
            historical.archived = true
            let writer = WorkspaceWriter(ledger: ledger, profile: historical, now: now)
            for item in [event, deleted] {
                try writer.replay(item) { WorkspaceShift(id: $0, profile: profile, title: "A") }
            }
            #expect(try ledger.history(profile: profile, after: 0, limit: 3) == [event, deleted])
            #expect(try ledger.record(profile: profile, id: record)?.deleted == true)
            #expect(try ledger.page(JournalQuery(profile: profile), after: nil, expected: 2).records.isEmpty)
            #expect(throws: JournalIssue.archived) {
                try writer.save(change, generation: 2, staged: [:], shift: { _ in nil },
                                validate: { _ in throw StoreFailure.invalid }, reserve: { _, _ in })
            }
        }
    }

    @Test func mismatchedPhotoOwnerRollsBackEveryDerivedIndex() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let id = UUID(), image = UUID()
        let bytes = Data([1, 2, 3])
        try queue.write { db in
            let ledger = WorkspaceLedger(db: db, files: files)
            try ledger.addPhoto(image, profile: other, jpeg: bytes) { input in
                guard input == bytes else { throw StoreFailure.invalid }
            }
            #expect(try ledger.photo(image, profile: profile) == nil)
            #expect(try ledger.photo(image, profile: other) == bytes)
        }
        let source = try WorkspaceSnapshot(profile: profile, profileName: "A", zone: .gmt, generation: 0)
        let context = WorkspaceTransaction(snapshot: source, head: nil, shifts: [], files: [image])
        let draft = JournalDraft(occurred: now, zone: "UTC", title: "A", files: [image])
        let item = try context.prepare(.record(id: id, previous: nil, draft: draft), at: now)
        #expect(throws: (any Error).self) {
            try queue.write { try WorkspaceLedger(db: $0).insert(item, checkedBy: context) }
        }
        try queue.read { db in
            let ledger = WorkspaceLedger(db: db, files: files)
            let record = try ledger.record(profile: profile, id: id)
            let generation = try ledger.generation(profile)
            let problem = try Row.fetchOne(db, sql: "PRAGMA foreign_key_check")
            #expect(record == nil)
            #expect(generation == 0)
            #expect(problem == nil)
        }
    }
}

extension ModuleLedgerTests {
    private var backupOwners: [WorkProfile] {
        var active = WorkProfile(id: profile, name: "Alpha", zone: "UTC")
        var historical = WorkProfile(id: other, name: "Beta", zone: "UTC")
        active.revision = 1
        historical.revision = 2
        historical.archived = true
        return [active, historical]
    }

    private func backupShift(_ id: UUID) -> WorkspaceShift {
        WorkspaceShift(id: id, profile: profile, title: "Shift")
    }

    private func checkPhoto(_ bytes: Data) throws {
        guard bytes == Data([1, 2, 3]) || bytes == Data([4, 5, 6]) else { throw StoreFailure.invalid }
    }

    private func backupPay(_ owner: UUID) throws -> [ModuleRecord] {
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        let start = PayEvent(id: calendar.id, profile: owner, recorded: now, entry: .calendar(calendar, credit: .end))
        let bucket = try PayBucket(id: UUID(), calendar: calendar.id, first: LocalDay(year: 2001, month: 1, day: 1)!,
                                   currency: PayCurrency("EUR"))
        let amount = try PayNumber("10000000000000001.00000045")
        let value = PayMoney(amount: amount, currency: bucket.currency)
        let payment = PaySettlement.Payment(id: UUID(), amount: value, allocations: [bucket.id: amount])
        let receipt = PayEvent.Receipt(payment: payment, received: now, purpose: "Pay", destinations: [bucket])
        let paid = PayEvent(id: payment.id, profile: owner, recorded: now, entry: .receipt(receipt))
        let delta = PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: value,
                                             direction: .increaseGross, reason: "Add")
        let correction = PayEvent(id: delta.id, profile: owner, recorded: now, entry: .adjustment(delta, date: now,
                                                                                                 destination: bucket))
        let line = PayComponent<PayBase>(id: UUID(), formula: .piece(value, unit: "Item"))
        let rules = try PayRules(currency: bucket.currency, rounding: PayRounding(scale: 8, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: now, rules: rules, zone: "UTC", night: nil,
                                          specialDays: [], labels: [.init(component: line.id, text: "Rate")])
        let change = PayTimeline.Change(id: UUID(), recorded: now, retiring: nil,
                                        replacement: version, historicalReason: nil)
        let price = PayEvent(id: change.id, profile: owner, recorded: now, entry: .change(change))
        let inputs = try PayInputs(version: version.id, fields: [.quantity("Item", earned: PayNumber("1"), remaining: nil)])
        let factors = PayEvent(id: UUID(), profile: owner, recorded: now,
                               entry: .factors(inputs, destination: bucket, replacing: nil))
        return [.pay(start), .pay(paid), .pay(correction), .pay(price), .pay(factors)]
    }

    /// Populate via ordinary writes, independently of the restore implementation.
    private func populated(_ queue: DatabaseQueue, files: WorkspaceFiles) throws -> [ModuleRecord] {
        try queue.write { db in
            let owners = backupOwners.sorted { $0.id.uuidString < $1.id.uuidString }
            var expected = [ModuleRecord]()
            for owner in owners {
                var book = PayBook(profile: owner.id)
                for item in try backupPay(owner.id) {
                    guard case .pay(let event) = item else { throw StoreFailure.invalid }
                    book = try PayLedger(db: db).insert(event, after: book)
                    expected.append(item)
                }
                guard owner.id == profile else { continue }
                let ledger = WorkspaceLedger(db: db, files: files)
                let writer = WorkspaceWriter(ledger: ledger, profile: owner, now: now)
                let images = [WorkspacePhoto(id: UUID(), profile: profile, bytes: Data([1, 2, 3])),
                              WorkspacePhoto(id: UUID(), profile: profile, bytes: Data([4, 5, 6]))]
                    .sorted { $0.id.uuidString < $1.id.uuidString }
                expected += images.map { .photo($0) }
                func save(_ change: WorkspaceChange, image: WorkspacePhoto? = nil) throws {
                    let bytes = image.map { [$0.id: $0.bytes] } ?? [:]
                    let event = try writer.save(change, generation: ledger.generation(profile), staged: bytes,
                                                shift: backupShift, validate: checkPhoto, reserve: { _, _ in })
                    expected.append(.workspace(event))
                }
                let category = try JournalItem(id: UUID(), profile: profile, kind: .category,
                                               detail: .init(title: "Category"))
                try save(.catalog(previous: nil, value: category))
                let record = UUID()
                let draft = JournalDraft(occurred: now, zone: "UTC", shift: UUID(), category: category.reference,
                                         title: "Note", files: [images[1].id])
                try save(.record(id: record, previous: nil, draft: draft), image: images[1])
                let old = try #require(try ledger.record(profile: profile, id: record))
                try save(.delete(old))
                let field = FormField(label: "Photo", kind: .photo, initial: .photo(images[0].id))
                let form = try FormTemplate(profileID: profile, schema: .init(title: "Form", fields: [field]))
                try save(.form(previous: nil, value: form), image: images[0])
                var edited = form
                var schema = form.current.schema
                schema.fields[0].initial = nil
                try edited.publish(schema, basedOn: form.current.id)
                try save(.form(previous: form, value: edited))
                let item = ChecklistDraft.Item(id: UUID(), title: "Item", required: true)
                let list = try ChecklistTemplate(profile: profile, schema: .init(title: "List", items: [item]))
                try save(.checklist(previous: nil, value: list))
                let key = ChecklistKey(profile: profile, template: list.id, source: .manual(UUID()))
                let initial = try list.start(key, at: now, basedOn: list.current.id, existing: nil)
                try save(.run(previous: nil, value: initial))
                var finished = initial
                try finished.apply(.set(item.id, checked: true), to: key, revision: 0, at: now)
                try finished.apply(.complete, to: key, revision: 1, at: now)
                try save(.run(previous: initial, value: finished))
                let rule = WorkspaceReminder.Rule(id: UUID(), profile: profile, enabled: true,
                    destination: .checklist(list.id), timing: .afterStart(seconds: 5))
                try save(.reminder(previous: nil, value: rule))
                try save(.reminder(previous: rule, value: nil))
            }
            return expected
        }
    }

    private func imported(_ values: [ModuleRecord], db: Database, files: WorkspaceFiles,
                          shift: (UUID) throws -> WorkspaceShift?) throws {
        var restore = try ModuleBackup.Restore(profiles: backupOwners, db: db, files: files)
        for record in values { try restore.replay(record, validate: checkPhoto, shift: shift) }
        try restore.finish(validate: checkPhoto, shift: shift)
    }

    private func exported(_ db: Database, files: WorkspaceFiles) throws -> [ModuleRecord] {
        var result = [ModuleRecord]()
        try ModuleBackup.stream(profiles: backupOwners.reversed(), db: db, files: files,
                                validate: checkPhoto, shift: backupShift) { result.append($0) }
        return result
    }

    @Test func moduleRoundTripPreservesArchivedProfilesOldPhotosAndChecklistHistory() throws {
        let queue = try database()
        let copy = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let fresh = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer {
            try? FileManager.default.removeItem(at: files.directory)
            try? FileManager.default.removeItem(at: fresh.directory)
        }
        let expected = try populated(queue, files: files)
        let result = try queue.read { try exported($0, files: files) }
        #expect(expected == result)
        let frames = try result.map { try ModuleSchema.payload($0) }
        let values = try frames.map { try ArchiveJSON.decode(ModuleRecord.self, from: $0) }
        try copy.write { db in try imported(values, db: db, files: fresh, shift: backupShift) }
        let checked = try copy.read { db in
            try fresh.reconcile(in: db)
            return try exported(db, files: fresh)
        }
        #expect(checked == expected)
        let original = try queue.read { try Set(UUID.fetchAll($0, sql: "SELECT fileID FROM workspacePhoto")) }
        let restored = try copy.read { try Set(UUID.fetchAll($0, sql: "SELECT fileID FROM workspacePhoto")) }
        #expect(original.count == 2 && restored.count == 2 && original.isDisjoint(with: restored))
    }

    @Test func moduleRestoreRejectsRetriesBadOrderMissingLinksAndOrphans() throws {
        let source = try database()
        let copy = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let fresh = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer {
            try? FileManager.default.removeItem(at: files.directory)
            try? FileManager.default.removeItem(at: fresh.directory)
        }
        let data = try populated(source, files: files)
        let rows = data.filter { $0.profile == profile }
        let photos = rows.filter { if case .photo = $0 { true } else { false } }
        let events = rows.filter { if case .workspace = $0 { true } else { false } }
        let bad = ModuleRecord.photo(WorkspacePhoto(id: UUID(), profile: profile, bytes: Data([9])))
        let duplicate = try backupPay(profile)
        let unknown = try backupPay(UUID())
        let scenarios = [[duplicate[0], duplicate[0]], [duplicate[1]], unknown, [bad], photos,
                         photos + photos, photos.reversed() + events, events, photos + [events[1]],
                         photos + [events[0], events[0]], Array(data.reversed())]
        for sample in scenarios {
            #expect(throws: (any Error).self) {
                try copy.write { db in try imported(sample, db: db, files: fresh, shift: backupShift) }
            }
            try copy.read { db in
                try fresh.reconcile(in: db)
                #expect(try exported(db, files: fresh).isEmpty)
            }
        }
        #expect(throws: JournalIssue.missingLink) {
            try copy.write { db in
                try imported(data, db: db, files: fresh) { WorkspaceShift(id: $0, profile: other, title: "Other") }
            }
        }
        try copy.read { db in
            try fresh.reconcile(in: db)
            #expect(try exported(db, files: fresh).isEmpty)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: fresh.directory.path).isEmpty)
    }

    @Test func moduleExportRejectsBrokenIndexesAndUnownedRows() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let expected = try populated(queue, files: files)
        let mutations = [
            "UPDATE payDecision SET ordinal=99 WHERE ordinal=2",
            "UPDATE payDecision SET kind='receipt' WHERE kind='adjustment'",
            "DELETE FROM payPosting WHERE decision IN (SELECT id FROM payDecision WHERE kind='receipt')",
            "UPDATE payPosting SET amount='1.0'",
            "UPDATE payWindow SET firstDay=20010102",
            "DELETE FROM payFactorHead",
            "UPDATE payFactorHead SET hasUnits=1",
            "UPDATE payRemainder SET amount='0.01'",
            "UPDATE workspaceRevision SET ordinal=99 WHERE ordinal=2",
            "UPDATE workspaceRevision SET recorded=0 WHERE kind='catalog'",
            "DELETE FROM workspaceHead WHERE kind='record'",
            "UPDATE workspaceHead SET archived=0 WHERE kind='record'",
            "UPDATE workspaceHead SET shift=NULL WHERE kind='record'",
            "UPDATE workspaceHead SET event=(SELECT id FROM workspaceRevision WHERE ordinal=2) WHERE kind='record'",
            "DELETE FROM workspaceIdentity WHERE kind='form'",
            "DELETE FROM workspacePhotoLink WHERE event IN (SELECT id FROM workspaceRevision WHERE ordinal=2)",
            "INSERT INTO workspacePhotoLink SELECT profile,id,(SELECT id FROM workspacePhoto LIMIT 1) FROM workspaceRevision WHERE ordinal=1",
            "UPDATE workspacePhoto SET digest=zeroblob(32)",
            "UPDATE workspacePhoto SET size=1"
        ]
        for mutation in mutations {
            do {
                try queue.write { db throws -> Void in
                    try db.execute(sql: mutation)
                    #expect(throws: StoreFailure.damaged) { try exported(db, files: files) }
                    throw StoreFailure.stale
                }
            } catch StoreFailure.stale {}
        }
        try queue.read { db throws -> Void in
            #expect(try exported(db, files: files) == expected)
            #expect(throws: StoreFailure.damaged) {
                try ModuleBackup.stream(profiles: [backupOwners[0]], db: db, files: files,
                                        validate: checkPhoto, shift: backupShift) { _ in }
            }
            #expect(throws: StoreFailure.damaged) {
                try ModuleBackup.stream(profiles: backupOwners + backupOwners, db: db, files: files,
                                        validate: checkPhoto, shift: backupShift) { _ in }
            }
            #expect(throws: JournalIssue.missingLink) {
                try ModuleBackup.stream(profiles: backupOwners, db: db, files: files,
                                        validate: checkPhoto, shift: { _ in nil }) { _ in }
            }
            #expect(throws: StoreFailure.invalid) {
                try ModuleBackup.stream(profiles: backupOwners, db: db, files: files,
                                        validate: { _ in throw StoreFailure.invalid }, shift: backupShift) { _ in }
            }
        }
    }

    @Test func moduleRestoreMustStartEmptyAndValidateTheFinalDatabase() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let pay = try backupPay(profile)
        try queue.write { db in
            var restore = try ModuleBackup.Restore(profiles: backupOwners, db: db, files: files)
            try restore.finish(validate: checkPhoto, shift: backupShift)
            #expect(throws: StoreFailure.invalid) {
                try restore.replay(pay[0], validate: checkPhoto, shift: backupShift)
            }
            try imported(pay, db: db, files: files, shift: backupShift)
            #expect(throws: StoreFailure.damaged) {
                try ModuleBackup.Restore(profiles: backupOwners, db: db, files: files)
            }
        }
        #expect(throws: StoreFailure.damaged) {
            try queue.write { db in
                try ModuleSchema.clearForReplacement(in: db)
                var restore = try ModuleBackup.Restore(profiles: backupOwners, db: db, files: files)
                for record in pay { try restore.replay(record, validate: checkPhoto, shift: backupShift) }
                #expect(throws: (any Error).self) { try db.execute(sql: "DELETE FROM payPosting") }
                // A corrupt database may have lost rows before opening.
                // Defer enforcement inside this rollback test so the audit
                // itself must detect the missing posting before commit.
                try db.execute(sql: "PRAGMA defer_foreign_keys=ON; DELETE FROM payPosting")
                try restore.finish(validate: checkPhoto, shift: backupShift)
            }
        }
        try queue.read { db throws -> Void in
            #expect(try exported(db, files: files) == pay)
            var visits = 0
            #expect(throws: StoreFailure.tooLarge) {
                try ModuleBackup.stream(profiles: backupOwners, db: db, files: files,
                                        validate: checkPhoto, shift: backupShift) { _ in
                    visits += 1
                    throw StoreFailure.tooLarge
                }
            }
            #expect(visits == 1)
        }
    }

    @Test func orphanNeedsBothAnExactMarkerAndARegularImage() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        let manager = FileManager.default
        defer { try? manager.removeItem(at: files.directory) }
        try manager.createDirectory(at: files.directory, withIntermediateDirectories: false)
        let name = UUID().uuidString
        let image = files.directory.appending(path: name + ".jpg")
        let marker = files.directory.appending(path: name + ".PENDING")
        try Data().write(to: image)
        try Data().write(to: marker)
        try queue.read { db throws -> Void in
            #expect(throws: StoreFailure.damaged) { try exported(db, files: files) }
            try manager.removeItem(at: marker)
            try manager.removeItem(at: image)
            try Data().write(to: files.directory.appending(path: name + ".pending"))
            try manager.createDirectory(at: image, withIntermediateDirectories: false)
            #expect(throws: StoreFailure.damaged) { try exported(db, files: files) }
        }
    }

    @Test func moduleReplacementAcceptsMarkedOldFilesAndRejectsAnUnmarkedOrphan() throws {
        let queue = try database()
        let files = WorkspaceFiles(directory: URL.temporaryDirectory.appending(path: UUID().uuidString))
        defer { try? FileManager.default.removeItem(at: files.directory) }
        let expected = try populated(queue, files: files)
        try queue.read { try files.reconcile(in: $0) }
        try queue.write { db in
            try files.markReplacement(in: db)
            try ModuleSchema.clearForReplacement(in: db)
            try imported(expected, db: db, files: files, shift: backupShift)
        }
        try queue.read { db throws -> Void in
            try files.reconcile(in: db)
            let names = try FileManager.default.contentsOfDirectory(atPath: files.directory.path)
            #expect(names.count == 2)
            #expect(try exported(db, files: files) == expected)
            let orphan = files.directory.appending(path: UUID().uuidString + ".jpg")
            try Data([1, 2, 3]).write(to: orphan)
            #expect(throws: StoreFailure.damaged) { try exported(db, files: files) }
        }
    }
}
