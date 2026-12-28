import Foundation
import GRDB

struct PayLedger {
    let db: Database

    func history(profile: UUID, after number: Int, limit: Int) throws -> [PayEvent] {
        guard number >= 0, (1...256).contains(limit), number <= Int.max - limit else { throw StoreFailure.invalid }
        let rows = try Row.fetchAll(db, sql: """
            SELECT id, ordinal, payload FROM payDecision
            WHERE profile=? AND ordinal>? ORDER BY ordinal LIMIT ?
            """, arguments: [profile, number, limit])
        return try rows.enumerated().map { index, row in
            try Task.checkCancellation()
            let value = try ArchiveJSON.decode(PayEvent.self, from: row.decode(forColumn: "payload"))
            guard value.profile == profile, try row.decode(forColumn: "id") == value.id,
                  try row.decode(forColumn: "ordinal") == number + index + 1 else { throw StoreFailure.damaged }
            return value
        }
    }

    /// Reuse a checked prefix within a single database lifetime. After
    /// replacement or rollback the caller must discard the cached book.
    func read(profile: UUID, from prefix: PayBook? = nil) throws -> PayBook {
        var result = prefix ?? PayBook(profile: profile)
        guard result.profile == profile else { throw StoreFailure.invalid }
        if let last = result.history.last {
            guard try UUID.fetchOne(db, sql: "SELECT id FROM payDecision WHERE profile=? AND ordinal=?",
                                    arguments: [profile, result.history.count]) == last.id else { throw StoreFailure.stale }
        }
        while true {
            let page = try history(profile: profile, after: result.history.count, limit: 32)
            for decision in page {
                guard try result.append(decision, historical: true) else { throw StoreFailure.damaged }
            }
            if page.count < 32 { return result }
        }
    }

    /// Run inside the caller's write transaction. Checking the previous
    /// decision prevents an edit based on a stale preview from being posted.
    func insert(_ event: PayEvent, after book: PayBook, restoring: Bool = false) throws -> PayBook {
        guard event.profile == book.profile else { throw PayBook.Issue.wrongProfile }
        let last = try UUID.fetchOne(db, sql: """
            SELECT id FROM payDecision WHERE profile=? ORDER BY ordinal DESC LIMIT 1
            """, arguments: [event.profile])
        guard last == book.latest else { throw StoreFailure.stale }
        if book.tail != nil, let row = try Row.fetchOne(db, sql: """
            SELECT id,payload FROM payDecision WHERE profile=? AND id=?
            """, arguments: [event.profile, event.id]) {
            guard try decode(row, owner: event.profile) == event else { throw PayBook.Issue.duplicate }
            return book
        }
        var result = book
        guard try result.append(event, historical: restoring) else { return result }
        let kind: String
        var date: Date?
        var currency: String?
        var rows: [(PayBucket, PayNumber?)] = []
        switch event.entry {
        case .calendar: kind = "calendar"
        case .change(let item):
            kind = "change"
            currency = item.replacement?.rules.currency.code
            date = item.replacement?.effective
        case .factors(_, let bucket, _):
            kind = "factors"
            currency = bucket.currency.code
            rows = [(bucket, nil)]
        case .receipt(let value):
            kind = "receipt"
            currency = value.payment.amount.currency.code
            date = value.received
            rows = value.destinations.map { ($0, value.payment.allocations[$0.id]) }
        case .adjustment(let value, let instant, let bucket):
            kind = "adjustment"
            currency = value.amount.currency.code
            date = instant
            rows = [(bucket, value.amount.amount)]
        }
        let data = try ModuleSchema.payload(event)
        try db.execute(sql: """
            INSERT INTO payDecision(id,profile,ordinal,recorded,kind,currency,effective,payload)
            VALUES(?,?,?,?,?,?,?,?)
            """, arguments: [event.id, event.profile, result.decisionCount, event.recorded.timeIntervalSinceReferenceDate,
                             kind, currency, date?.timeIntervalSinceReferenceDate, data])
        if case .receipt = event.entry, let currency, let total = result.unmatched[currency] {
            try setRemainder(event.profile, code: currency, total: total)
        }
        for (bucket, amount) in rows {
            if book.buckets[bucket.id] == nil {
                let day = bucket.first.year * 10000 + bucket.first.month * 100 + bucket.first.day
                try db.execute(sql: """
                    INSERT INTO payWindow(id,profile,calendar,currency,firstDay) VALUES(?,?,?,?,?)
                    """, arguments: [bucket.id, event.profile, bucket.calendar, bucket.currency.code, day])
            }
            try db.execute(sql: """
                INSERT INTO payPosting(profile,decision,period,amount) VALUES(?,?,?,?)
                """, arguments: [event.profile, event.id, bucket.id, amount?.decimal.description])
        }
        if case .factors = event.entry { try indexFactors(event) }
        return result
    }

    func indexFactors(_ event: PayEvent) throws {
        guard case let .factors(input, bucket, replacing) = event.entry else { throw StoreFailure.damaged }
        let head = try UUID.fetchOne(db, sql: """
            SELECT decision FROM payFactorHead WHERE profile=? AND period=? AND version=?
            """, arguments: [event.profile, bucket.id, input.version])
        guard head == replacing else { throw StoreFailure.damaged }
        try db.execute(sql: """
            INSERT INTO payFactorHead(profile,period,version,decision,hasUnits) VALUES(?,?,?,?,?)
            ON CONFLICT(profile,period,version) DO UPDATE SET decision=excluded.decision, hasUnits=excluded.hasUnits
            """, arguments: [event.profile, bucket.id, input.version, event.id, input.units.isEmpty ? 0 : 1])
    }
}
