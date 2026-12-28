import Foundation
import GRDB

extension PayLedger {
    func decode(_ row: Row, owner: UUID) throws -> PayEvent {
        let data: Data = try row.decode(forColumn: "payload")
        guard data.count <= ArchiveFrames.frameLimit else { throw StoreFailure.damaged }
        let event = try ArchiveJSON.decode(PayEvent.self, from: data)
        guard event.profile == owner, try row.decode(forColumn: "id") == event.id else { throw StoreFailure.damaged }
        return event
    }

    func setRemainder(_ owner: UUID, code: String, total: PayReceiptTotal) throws {
        try db.execute(sql: """
            INSERT INTO payRemainder(profile,currency,amount) VALUES(?,?,?)
            ON CONFLICT(profile,currency) DO UPDATE SET amount=excluded.amount
            """, arguments: [owner, code, total.decimal.description])
    }

    func remainders(_ owner: UUID) throws -> [String: PayReceiptTotal] {
        var totals = [String: PayReceiptTotal]()
        for row in try Row.fetchAll(db, sql: "SELECT currency,amount FROM payRemainder WHERE profile=?", arguments: [owner]) {
            let code: String = try row.decode(forColumn: "currency")
            let amount = try PayReceiptTotal(stored: row.decode(forColumn: "amount"))
            guard amount.decimal >= 0, try PayCurrency(code).code == code else { throw StoreFailure.damaged }
            totals[code] = amount
        }
        return totals
    }

    private func tail(_ owner: UUID) throws -> PayBook.Tail? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT ordinal,id,recorded FROM payDecision WHERE profile=? ORDER BY ordinal DESC LIMIT 1
            """, arguments: [owner]) else { return nil }
        return try PayBook.Tail(count: row.decode(forColumn: "ordinal"), id: row.decode(forColumn: "id"),
                                recorded: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "recorded")))
    }

    private enum Scope {
        case calendars, configuration, period(UUID, Int)
    }

    /// Keep decision order across the configuration and the selected
    /// period. An earlier assignment may refer to a now-retired rate.
    private func replay(_ owner: UUID, scope: Scope) throws -> PayBook {
        var book = PayBook(profile: owner)
        var cursor = 0
        while true {
            try Task.checkCancellation()
            let rows: [Row]
            let fields = "SELECT ordinal,id,payload FROM payDecision WHERE profile=? AND ordinal>?"
            let order = "ORDER BY ordinal LIMIT 32"
            switch scope {
            case .calendars:
                rows = try Row.fetchAll(db, sql: "\(fields) AND kind='calendar' \(order)", arguments: [owner, cursor])
            case .configuration:
                rows = try Row.fetchAll(db, sql: "\(fields) AND kind IN ('calendar','change') \(order)",
                                        arguments: [owner, cursor])
            case .period(let calendar, let day):
                rows = try Row.fetchAll(db, sql: """
                    \(fields) AND (kind IN ('calendar','change') OR id IN (
                        SELECT p.decision FROM payWindow w JOIN payPosting p
                          ON p.profile=w.profile AND p.period=w.id
                        WHERE w.profile=? AND w.calendar=? AND w.firstDay=?
                    )) \(order)
                    """, arguments: [owner, cursor, owner, calendar, day])
            }
            for row in rows {
                try Task.checkCancellation()
                let ordinal: Int = try row.decode(forColumn: "ordinal")
                guard ordinal > cursor, try book.append(decode(row, owner: owner), historical: true) else { throw StoreFailure.damaged }
                cursor = ordinal
            }
            if rows.count < 32 { return book }
        }
    }

    func reminderCalendars(_ owner: UUID) throws -> PayBook {
        try replay(owner, scope: .calendars)
    }

    /// Include hidden assignments too. Withdrawing a rule can reactivate
    /// a previously hidden unit. A quantity without IDs needs no scan.
    private func unitHeads(_ owner: UUID, matching units: Set<UUID>? = nil, book: inout PayBook) throws {
        if units?.isEmpty == true { return }
        var cursor: UUID?
        while true {
            try Task.checkCancellation()
            let rows = try Row.fetchAll(db, sql: """
                SELECT h.decision AS id,h.period,h.version,d.payload
                FROM payFactorHead h JOIN payDecision d ON d.profile=h.profile AND d.id=h.decision
                WHERE h.profile=? AND h.hasUnits=1 AND h.decision>COALESCE(?,X'')
                ORDER BY h.decision LIMIT 32
                """, arguments: [owner, cursor])
            for row in rows {
                let event = try decode(row, owner: owner)
                guard case let .factors(value, target, _) = event.entry, !value.units.isEmpty,
                      try row.decode(forColumn: "period") == target.id,
                      try row.decode(forColumn: "version") == value.version else { throw StoreFailure.damaged }
                try book.observeHead(event, matching: units)
                cursor = event.id
            }
            if rows.count < 32 { break }
        }
    }

    func forWrite(_ event: PayEvent) throws -> PayBook {
        let owner = event.profile
        guard let tail = try tail(owner) else { return PayBook(profile: owner) }
        let destinations: [PayBucket]
        var replacement: UUID?
        var posting = false
        switch event.entry {
        case .calendar:
            destinations = []
        case .change(let change):
            destinations = []
            replacement = change.replacement?.id
        case .factors(_, let target, _):
            destinations = [target]
        case .receipt(let value):
            destinations = value.destinations
            posting = true
        case .adjustment(_, _, let target):
            destinations = [target]
        }
        var book = try replay(owner, scope: .configuration)
        try book.scope(to: tail, totals: remainders(owner), codes: [])
        // Check namespaces also for decisions omitted by this read.
        if try UUID.fetchOne(db, sql: "SELECT id FROM payWindow WHERE id=?", arguments: [event.id]) != nil {
            throw PayBook.Issue.duplicate
        }
        if let replacement, try Int.fetchOne(db, sql: """
            SELECT 1 FROM payDecision WHERE id=? UNION ALL SELECT 1 FROM payWindow WHERE id=? LIMIT 1
            """, arguments: [replacement, replacement]) != nil { throw PayBook.Issue.duplicate }
        for target in destinations {
            try Task.checkCancellation()
            if let row = try Row.fetchOne(db, sql: """
                SELECT id,calendar,firstDay,currency FROM payWindow WHERE profile=? AND calendar=? AND firstDay=? AND currency=?
                """, arguments: [owner, target.calendar, target.first.ordinalKey, target.currency.code]) {
                guard try bucket(row) == target else { throw PayBook.Issue.duplicate }
                try book.reference(target)
                if posting {
                    var total = PayNumber.zero
                    var cursor = 0
                    while true {
                        let rows = try Row.fetchAll(db, sql: """
                            SELECT d.ordinal,p.amount FROM payPosting p JOIN payDecision d
                                ON p.profile=d.profile AND p.decision=d.id
                            WHERE p.profile=? AND p.period=? AND d.kind='receipt' AND d.ordinal>?
                            ORDER BY d.ordinal LIMIT 128
                            """, arguments: [owner, target.id, cursor])
                        for item in rows {
                            try Task.checkCancellation()
                            let part = try PayNumber(item.decode(forColumn: "amount"))
                            guard part.decimal > 0 else { throw StoreFailure.damaged }
                            total = try total.adding(part)
                            cursor = try item.decode(forColumn: "ordinal")
                        }
                        if rows.count < 128 { break }
                    }
                    try book.priorPayments(total, for: target)
                }
            } else if try Int.fetchOne(db, sql: "SELECT 1 FROM payDecision WHERE id=?", arguments: [target.id]) != nil {
                throw PayBook.Issue.duplicate
            }
        }
        switch event.entry {
        case .change:
            try unitHeads(owner, book: &book)
        case .factors(let input, let target, _):
            if let row = try Row.fetchOne(db, sql: """
                SELECT d.id,d.payload FROM payFactorHead h JOIN payDecision d
                ON h.profile=d.profile AND h.decision=d.id
                WHERE h.profile=? AND h.period=? AND h.version=?
                """, arguments: [owner, target.id, input.version]) {
                let head = try decode(row, owner: owner)
                guard case let .factors(old, bucket, _) = head.entry, old.version == input.version,
                      bucket == target else { throw StoreFailure.damaged }
                try book.observeHead(head, editing: true)
            }
            try unitHeads(owner, matching: input.units, book: &book)
            try book.checkCurrentUnits()
        default: break
        }
        return book
    }

    private func bucket(_ row: Row) throws -> PayBucket {
        let day: Int = try row.decode(forColumn: "firstDay")
        guard let first = LocalDay(year: day / 10000, month: day / 100 % 100, day: day % 100) else {
            throw StoreFailure.damaged
        }
        return try PayBucket(id: row.decode(forColumn: "id"), calendar: row.decode(forColumn: "calendar"),
                             first: first, currency: PayCurrency(row.decode(forColumn: "currency")))
    }

    func statement(_ profile: WorkProfile, request: PayRequest, now: Date) throws -> PayBook {
        let owner = profile.id
        guard let tail = try tail(owner) else { return PayBook(profile: owner) }
        let balances = try remainders(owner)
        var codes = Set(balances.keys)
        codes.formUnion(try String.fetchAll(db, sql: "SELECT DISTINCT currency FROM payWindow WHERE profile=?", arguments: [owner]))
        var book = try replay(owner, scope: .configuration)
        try book.scope(to: tail, totals: balances, codes: codes)
        let window = try PayWindow(profile: profile, book: book, request: request, now: now)
        if let period = window.period {
            let selected = try Int.fetchOne(db, sql: """
                SELECT 1 FROM payWindow WHERE profile=? AND calendar=? AND firstDay=? LIMIT 1
                """, arguments: [owner, period.calendar, period.first.ordinalKey])
            if selected != nil {
                book = try replay(owner, scope: .period(period.calendar, period.first.ordinalKey))
                try book.scope(to: tail, totals: balances, codes: codes)
            }
        }
        // Only period IDs, never unrelated payment notes or factor payloads.
        for item in window.choices {
            if let row = try Row.fetchOne(db, sql: """
                SELECT id,calendar,firstDay,currency FROM payWindow
                WHERE profile=? AND calendar=? AND firstDay=? AND currency=?
                """, arguments: [owner, item.calendar, item.first.ordinalKey, item.currency.code]) {
                try book.reference(bucket(row))
            }
        }
        switch request.inventory {
        case .adjacent: break
        case .destinations:
            if let item = window.bucket {
                try references(owner, calendar: item.calendar, from: 0, currency: item.currency.code, book: &book)
            }
        case .future:
            try unitHeads(owner, book: &book)
            for calendar in book.calendars {
                let clock = try PayPostingTime.clock(calendar.zone)
                guard let today = clock.localDay(containing: now) else { throw PayBook.Issue.invalidTime }
                try references(owner, calendar: calendar.id, from: today.ordinalKey, currency: nil, book: &book)
            }
        }
        return book
    }

    private func references(_ owner: UUID, calendar: UUID, from start: Int, currency: String?, book: inout PayBook) throws {
        var day = start, code = ""
        while true {
            try Task.checkCancellation()
            let rows = try Row.fetchAll(db, sql: """
                SELECT id,calendar,firstDay,currency FROM payWindow
                WHERE profile=? AND calendar=? AND (firstDay,currency)>(?,?) AND (? IS NULL OR currency=?)
                ORDER BY firstDay,currency LIMIT 128
                """, arguments: [owner, calendar, day, code, currency, currency])
            for row in rows {
                let value = try bucket(row)
                try book.reference(value)
                day = value.first.ordinalKey
                code = value.currency.code
            }
            if rows.count < 128 { return }
        }
    }

    func operations(_ revision: PayRevision, bucket: PayBucket, before: Int?) throws -> PayOperations {
        let owner = revision.profile
        guard try tail(owner)?.id == revision.lastEvent, (before ?? Int.max) > 0 else { throw StoreFailure.stale }
        let limit = 32
        let rows = try Row.fetchAll(db, sql: """
            SELECT id,ordinal,payload FROM payDecision
            WHERE profile=? AND ordinal<? AND currency=? AND (kind='receipt' OR
                 (kind='adjustment' AND id IN (SELECT decision FROM payPosting WHERE profile=? AND period=?)))
            ORDER BY ordinal DESC LIMIT ?
            """, arguments: [owner, before ?? Int.max, bucket.currency.code, owner, bucket.id, limit + 1])
        var events = [PayEvent]()
        var last: Int?
        for row in rows.prefix(limit) {
            try Task.checkCancellation()
            let event = try decode(row, owner: owner)
            switch event.entry {
            case .receipt(let value) where value.payment.amount.currency == bucket.currency: break
            case .adjustment(_, _, let value) where value == bucket: break
            default: throw StoreFailure.damaged
            }
            events.append(event)
            last = try row.decode(forColumn: "ordinal")
        }
        return PayOperations(events: events, before: rows.count > limit ? last : nil)
    }
}
