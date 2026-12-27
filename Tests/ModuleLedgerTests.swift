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
        }
        return queue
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

    @Test func writerRequiresOwnedShiftAndSavesOnlyReferencedFilesWithTheJournalHead() throws {
        let queue = try database()
        let owner = WorkProfile(id: profile, name: "A", zone: "UTC")
        let image = UUID(), unused = UUID(), shift = UUID(), record = UUID()
        let data = Data([1, 2, 3])
        let draft = JournalDraft(occurred: now, zone: "UTC", shift: shift, title: "Entry", files: [image])
        let change = WorkspaceChange.record(id: record, previous: nil, draft: draft)
        func submit(_ shiftOwner: UUID, fail: Bool = false) throws -> WorkspaceEvent {
            try queue.write { db in
                let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db), profile: owner, now: now)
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
            let ledger = WorkspaceLedger(db: db)
            #expect(try ledger.photo(image, profile: profile) == nil)
            #expect(try ledger.generation(profile) == 0)
        }
        let event = try submit(profile)
        #expect(throws: JournalIssue.stale) { try submit(profile) }
        let result = try queue.read { db in
            let ledger = WorkspaceLedger(db: db)
            #expect(try ledger.photo(image, profile: profile) == data)
            #expect(try ledger.photo(unused, profile: profile) == nil)
            return try ledger.record(profile: profile, id: record)
        }
        let current = try #require(result)
        #expect(event.value == .record(current))
        let deleted = try queue.write { db in
            let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db), profile: owner, now: now)
            return try writer.save(.delete(current), generation: 1, staged: [:],
                shift: { WorkspaceShift(id: $0, profile: profile, title: "A") },
                validate: { _ in throw StoreFailure.invalid }, reserve: { _, staged in #expect(staged.isEmpty) })
        }
        let restored = try database()
        #expect(throws: JournalIssue.missingLink) {
            try restored.write { db in
                let writer = WorkspaceWriter(ledger: WorkspaceLedger(db: db), profile: owner, now: now)
                try writer.replay(event) { WorkspaceShift(id: $0, profile: profile, title: "A") }
            }
        }
        try restored.write { db in
            let ledger = WorkspaceLedger(db: db)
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
        let id = UUID(), image = UUID()
        let bytes = Data([1, 2, 3])
        try queue.write { db in
            let ledger = WorkspaceLedger(db: db)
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
            let ledger = WorkspaceLedger(db: db)
            let record = try ledger.record(profile: profile, id: id)
            let generation = try ledger.generation(profile)
            let problem = try Row.fetchOne(db, sql: "PRAGMA foreign_key_check")
            #expect(record == nil)
            #expect(generation == 0)
            #expect(problem == nil)
        }
    }
}
