import Foundation
import GRDB

/// Each expected row is checked by its unique key. Comparing whole-table
/// counts at the end also detects rows belonging to omitted owners, extra
/// index entries, detached images and gaps at the ends of scanned prefixes.
struct ModuleAudit {
    let db: Database
    private var decisions = 0
    private var windows = 0
    private var postings = 0
    private var factors = 0
    private var balances = 0
    private var images = 0
    private var revisions = 0
    private var heads = 0
    private var identities = 0
    private var links = 0

    init(db: Database) { self.db = db }

    /// Old files marked for replacement remain on disk until commit. Only
    /// consider canonical managed names. Never reconcile inside a backup.
    func checkFiles(_ files: WorkspaceFiles) throws {
        let manager = FileManager.default
        let directory = files.directory
        guard manager.fileExists(atPath: directory.path) else { return }
        let folder = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard folder.isDirectory == true, folder.isSymbolicLink != true else { throw StoreFailure.damaged }
        let entries = Set(try manager.contentsOfDirectory(atPath: directory.path))
        for name in entries where name.lowercased().hasSuffix(".jpg") {
            try Task.checkCancellation()
            guard let key = UUID(uuidString: String(name.dropLast(4))) else { continue }
            guard name == key.uuidString + ".jpg" else { throw StoreFailure.damaged }
            let photo = try directory.appending(path: name).resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard photo.isRegularFile == true, photo.isSymbolicLink != true else { throw StoreFailure.damaged }
            if try Int.fetchOne(db, sql: "SELECT 1 FROM workspacePhoto WHERE fileID=?", arguments: [key]) == 1 {
                continue
            }
            let marker = directory.appending(path: key.uuidString + ".pending")
            guard entries.contains(marker.lastPathComponent) else { throw StoreFailure.damaged }
            let info = try marker.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == 0 else {
                throw StoreFailure.damaged
            }
        }
    }

    func verifyCounts() throws {
        for (table, expected) in [("payDecision", decisions), ("payWindow", windows), ("payPosting", postings),
                                  ("payFactorHead", factors), ("payRemainder", balances),
                                  ("workspacePhoto", images), ("workspaceRevision", revisions),
                                  ("workspaceHead", heads), ("workspaceIdentity", identities),
                                  ("workspacePhotoLink", links)] {
            try Task.checkCancellation()
            guard try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") == expected else {
                throw StoreFailure.damaged
            }
        }
    }

    /// Bound the amount read into memory even for malformed SQL payloads.
    private func payload<T: Codable>(_ type: T.Type, in table: String, profile: UUID,
                                     ordinal: Int) throws -> T? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT CASE WHEN typeof(payload)='blob' AND length(payload) BETWEEN 1 AND ?
                        THEN payload ELSE NULL END AS bytes
            FROM \(table) WHERE profile=? AND ordinal=?
            """, arguments: [ArchiveFrames.frameLimit, profile, ordinal]) else { return nil }
        return try ArchiveJSON.decode(type, from: row.decode(forColumn: "bytes"))
    }

    mutating func pay(profile: UUID, emit: (ModuleRecord) throws -> Void) throws {
        var book = PayBook(profile: profile)
        while true {
            try Task.checkCancellation()
            let ordinal = book.history.count + 1
            guard let event = try payload(PayEvent.self, in: "payDecision", profile: profile,
                                          ordinal: ordinal) else { break }
            guard event.profile == profile, try book.append(event, historical: true) else { throw StoreFailure.damaged }
            try paymentIndexes(event, ordinal: ordinal)
            decisions += 1
            try emit(.pay(event))
        }
        windows += book.buckets.count
        guard try PayLedger(db: db).remainders(profile) == book.unmatched else { throw StoreFailure.damaged }
        balances += book.unmatched.count
        for (key, id) in book.inputs {
            try Task.checkCancellation()
            guard let bucket = book.buckets[key.period], let input = book.factors(for: bucket, version: key.version),
                  try Int.fetchOne(db, sql: """
                      SELECT 1 FROM payFactorHead WHERE profile=? AND period=? AND version=? AND decision=? AND hasUnits=?
                      """, arguments: [profile, key.period, key.version, id, input.value.units.isEmpty ? 0 : 1]) == 1
            else { throw StoreFailure.damaged }
            factors += 1
        }
    }

    private mutating func paymentIndexes(_ event: PayEvent, ordinal: Int) throws {
        let kind: String
        var currency: String?
        var date: Date?
        var entries = [(PayBucket, PayNumber?)]()
        switch event.entry {
        case .calendar: kind = "calendar"
        case .change(let change):
            kind = "change"
            currency = change.replacement?.rules.currency.code
            date = change.replacement?.effective
        case .factors(_, let bucket, _):
            kind = "factors"
            currency = bucket.currency.code
            entries = [(bucket, nil)]
        case .receipt(let receipt):
            kind = "receipt"
            currency = receipt.payment.amount.currency.code
            date = receipt.received
            entries = receipt.destinations.map { ($0, receipt.payment.allocations[$0.id]) }
        case .adjustment(let delta, let instant, let bucket):
            kind = "adjustment"
            currency = delta.amount.currency.code
            date = instant
            entries = [(bucket, delta.amount.amount)]
        }
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM payDecision WHERE profile=? AND ordinal=? AND id=? AND kind=?
              AND recorded=? AND currency IS ? AND effective IS ?
            """, arguments: [event.profile, ordinal, event.id, kind, event.recorded.timeIntervalSinceReferenceDate,
                             currency, date?.timeIntervalSinceReferenceDate]) == 1 else { throw StoreFailure.damaged }
        for (bucket, amount) in entries {
            try Task.checkCancellation()
            let day = bucket.first.year * 10000 + bucket.first.month * 100 + bucket.first.day
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM payPosting p JOIN payWindow w ON w.profile=p.profile AND w.id=p.period
                WHERE p.profile=? AND p.decision=? AND p.period=? AND p.amount IS ?
                  AND w.calendar=? AND w.currency=? AND w.firstDay=?
                """, arguments: [event.profile, event.id, bucket.id, amount?.decimal.description, bucket.calendar,
                                 bucket.currency.code, day]) == 1 else { throw StoreFailure.damaged }
            postings += 1
        }
    }

    mutating func photos(profile: UUID, files: WorkspaceFiles, validate: (Data) throws -> Void,
                         emit: (ModuleRecord) throws -> Void) throws {
        let ledger = WorkspaceLedger(db: db, files: files)
        var last: UUID?
        while true {
            try Task.checkCancellation()
            let next: UUID?
            if let last {
                next = try UUID.fetchOne(db, sql: """
                    SELECT id FROM workspacePhoto WHERE profile=? AND id>? ORDER BY id LIMIT 1
                    """, arguments: [profile, last])
            } else {
                next = try UUID.fetchOne(db, sql: """
                    SELECT id FROM workspacePhoto WHERE profile=? ORDER BY id LIMIT 1
                    """, arguments: [profile])
            }
            guard let id = next else { return }
            guard last.map({ $0.uuidString < id.uuidString }) ?? true,
                  try Int.fetchOne(db, sql: """
                    SELECT 1 FROM workspacePhotoLink WHERE profile=? AND photo=? LIMIT 1
                    """, arguments: [profile, id]) == 1,
                  let data = try ledger.photo(id, profile: profile) else { throw StoreFailure.damaged }
            try validate(data)
            try Task.checkCancellation()
            images += 1
            try emit(.photo(WorkspacePhoto(id: id, profile: profile, bytes: data)))
            last = id
        }
    }

    mutating func workspace(profile: WorkProfile, shift: (UUID) throws -> WorkspaceShift?,
                            emit: (ModuleRecord) throws -> Void) throws {
        var state = ModuleWorkspaceAudit(db: db, profile: profile)
        var ordinal = 1
        while true {
            try Task.checkCancellation()
            guard let event = try payload(WorkspaceEvent.self, in: "workspaceRevision",
                                          profile: profile.id, ordinal: ordinal) else { return }
            guard event.profile == profile.id, event.number == ordinal,
                  try Int.fetchOne(db, sql: """
                    SELECT 1 FROM workspaceRevision
                    WHERE profile=? AND ordinal=? AND id=? AND recorded=? AND kind=? AND target=?
                    """, arguments: [event.profile, ordinal, event.id, event.recorded.timeIntervalSinceReferenceDate,
                                     event.value.kind, event.value.key]) == 1 else { throw StoreFailure.damaged }
            for id in event.value.fileIDs {
                try Task.checkCancellation()
                guard try Int.fetchOne(db, sql: """
                    SELECT 1 FROM workspacePhotoLink l JOIN workspacePhoto p ON p.profile=l.profile AND p.id=l.photo
                    WHERE l.profile=? AND l.event=? AND l.photo=?
                    """, arguments: [profile.id, event.id, id]) == 1 else { throw StoreFailure.damaged }
                links += 1
            }
            let result = try state.verify(event, shift: shift)
            if result.head { heads += 1 }
            if result.identity { identities += 1 }
            revisions += 1
            ordinal += 1
            try emit(.workspace(event))
        }
    }
}
