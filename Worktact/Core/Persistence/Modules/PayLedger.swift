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
                guard try result.append(decision) else { throw StoreFailure.damaged }
            }
            if page.count < 32 { return result }
        }
    }

    /// Run inside the caller's write transaction. Checking the previous
    /// decision prevents an edit based on a stale preview from being posted.
    func insert(_ event: PayEvent, after book: PayBook) throws -> PayBook {
        guard event.profile == book.profile else { throw PayBook.Issue.wrongProfile }
        let last = try UUID.fetchOne(db, sql: """
            SELECT id FROM payDecision WHERE profile=? ORDER BY ordinal DESC LIMIT 1
            """, arguments: [event.profile])
        guard last == book.history.last?.id else { throw StoreFailure.stale }
        var result = book
        guard try result.append(event) else { return result }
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
            """, arguments: [event.id, event.profile, result.history.count, event.recorded.timeIntervalSinceReferenceDate,
                             kind, currency, date?.timeIntervalSinceReferenceDate, data])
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
        return result
    }
}
