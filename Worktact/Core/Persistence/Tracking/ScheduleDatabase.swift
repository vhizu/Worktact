import Foundation
import GRDB

extension LocalDay {
    var ordinalKey: Int { year * 10000 + month * 100 + day }
}

enum ScheduleDatabase {
    static func policy(_ profile: UUID, zone: String, in db: Database) throws -> TrackingPolicy {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM trackingPolicy WHERE profile=?",
                                         arguments: [profile]) else {
            let rest = BreakKind(id: profile, name: NSLocalizedString("Отдых", comment: ""),
                                 paid: false, countsTowardLimit: true)
            return TrackingPolicy(profile: profile, zone: zone, breaks: BreakPolicy(kinds: [rest], defaultKind: rest.id))
        }
        let data: Data = try row.decode(forColumn: "payload")
        let revision: Int = try row.decode(forColumn: "revision")
        let item = try JSONDecoder().decode(TrackingPolicy.self, from: data)
        try item.validate()
        guard item.profile == profile, item.revision == revision else { throw StoreFailure.damaged }
        return item
    }

    static func save(_ policy: TrackingPolicy, in db: Database, importing: Bool = false) throws {
        try policy.validate()
        // Applies both to an imported policy and to a new automatic consent.
        // A stale decision must never restart attendance across an archive.
        if let consent = policy.consent,
           try Int.fetchOne(db, sql: """
            SELECT 1 FROM profileArchiveGap
            WHERE profile=? AND (reopened IS NULL OR reopened>?) LIMIT 1
            """, arguments: [policy.profile, consent.decidedAt.timeIntervalSinceReferenceDate]) != nil {
            throw StoreFailure.invalid
        }
        let revision = try Int.fetchOne(db, sql: "SELECT revision FROM trackingPolicy WHERE profile=?",
                                        arguments: [policy.profile])
        if importing {
            guard revision == nil, policy.revision > 0 else { throw StoreFailure.invalid }
        } else {
            guard (revision ?? 0) == policy.revision - 1 else { throw StoreFailure.stale }
        }
        try TrackingBudget.reserve(.policy(policy), in: db)
        let data = try JSONEncoder().encode(policy)
        try db.execute(sql: """
            INSERT INTO trackingPolicy(profile,revision,payload) VALUES(?,?,?)
            ON CONFLICT(profile) DO UPDATE SET revision=excluded.revision,payload=excluded.payload
            """, arguments: [policy.profile,policy.revision,data])
    }

    static func types(_ profile: UUID, in db: Database, includeHistory: Bool = false) throws -> [ShiftTypeRecord] {
        let query = includeHistory
            ? "SELECT * FROM shiftTypeVersion WHERE profile=? ORDER BY created,version"
            : "SELECT * FROM shiftTypeVersion WHERE profile=? AND current=1 ORDER BY created,version"
        return try Row.fetchAll(db, sql: query, arguments: [profile]).map { row in
            let data: Data = try row.decode(forColumn: "data")
            let value = try JSONDecoder().decode(ShiftTypeSnapshot.self, from: data)
            let version: UUID = try row.decode(forColumn: "version")
            let type: UUID = try row.decode(forColumn: "typeID")
            guard value.versionID == version, value.typeID == type else { throw StoreFailure.damaged }
            let entry = try ShiftTypeRecord(profile: profile, snapshot: value,
                                            created: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "created")),
                                            current: row.decode(forColumn: "current"))
            try entry.validate()
            return entry
        }
    }

    static func insert(_ item: ShiftTypeRecord, in db: Database, importing: Bool = false) throws {
        try item.validate()
        let type = item.snapshot
        try TrackingBudget.reserve(.type(item), in: db)
        let bytes = try JSONEncoder().encode(type)
        if !importing && item.current {
            try db.execute(sql: "UPDATE shiftTypeVersion SET current=0 WHERE profile=? AND typeID=? AND current=1",
                           arguments: [item.profile, type.typeID])
        }
        try db.execute(sql: """
            INSERT INTO shiftTypeVersion(version,profile,typeID,current,data,created) VALUES(?,?,?,?,?,?)
            """, arguments: [type.versionID, item.profile, type.typeID, item.current, bytes,
                             item.created.timeIntervalSinceReferenceDate])
    }

    static func decodeRule(_ row: Row) throws -> RuleRecord {
        let data: Data = try row.decode(forColumn: "data")
        let version = try JSONDecoder().decode(PlanVersion.self, from: data)
        let id: UUID = try row.decode(forColumn: "id")
        let effective: Int = try row.decode(forColumn: "effective")
        let offset: Int = try row.decode(forColumn: "maxOffset")
        let cancelled: Double? = try row.decode(forColumn: "cancelled")
        let entry = try RuleRecord(profile: row.decode(forColumn: "profile"), version: version,
                                   created: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "created")),
                                   cancelled: cancelled.map { Date(timeIntervalSinceReferenceDate: $0) })
        guard version.id == id, version.effective.ordinalKey == effective,
              try version.largestOffset() == offset else { throw StoreFailure.damaged }
        try entry.validate()
        return entry
    }

    static func insert(_ item: RuleRecord, in db: Database) throws {
        try item.validate()
        let rule = item.version
        try TrackingBudget.reserve(.rule(item), in: db)
        let bytes = try JSONEncoder().encode(rule)
        let offset = try rule.largestOffset()
        try db.execute(sql: """
            INSERT INTO ruleVersion(id,profile,effective,maxOffset,created,cancelled,data) VALUES(?,?,?,?,?,?,?)
            """, arguments: [rule.id, item.profile, rule.effective.ordinalKey, offset,
                             item.created.timeIntervalSinceReferenceDate,
                             item.cancelled?.timeIntervalSinceReferenceDate, bytes])
    }

    static func cancel(_ version: UUID, profile: UUID, at date: Date, today: LocalDay, in db: Database) throws {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT * FROM ruleVersion WHERE id=? AND profile=? AND cancelled IS NULL
            """, arguments: [version, profile]) else { throw StoreFailure.stale }
        let entry = try decodeRule(row)
        guard entry.created <= date, entry.version.effective > today else { throw StoreFailure.invalid }
        try db.execute(sql: "UPDATE ruleVersion SET cancelled=? WHERE id=?",
                       arguments: [date.timeIntervalSinceReferenceDate,version])
    }

    static func decodeException(_ row: Row) throws -> ExceptionRecord {
        let data: Data = try row.decode(forColumn: "data")
        let change = try JSONDecoder().decode(PlanChange.self, from: data)
        let item = try ExceptionRecord(change: change,
                                       modified: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "modified")),
                                       revision: row.decode(forColumn: "revision"), retired: row.decode(forColumn: "retired"))
        try item.validate()
        let occurrence: String = try row.decode(forColumn: "occurrence")
        let profile: UUID = try row.decode(forColumn: "profile")
        let rule: UUID? = try row.decode(forColumn: "rule")
        let day: Int? = try row.decode(forColumn: "originDay")
        let begin: Double? = try row.decode(forColumn: "begin")
        let finish: Double? = try row.decode(forColumn: "finish")
        guard occurrence == change.id.storageKey, profile == change.id.profile,
              rule == item.ruleID, day == item.originDay?.ordinalKey,
              begin == item.destination?.start.timeIntervalSinceReferenceDate,
              finish == item.destination?.end.timeIntervalSinceReferenceDate else { throw StoreFailure.damaged }
        return item
    }

    static func exception(_ id: OccurrenceKey, in db: Database) throws -> ExceptionRecord? {
        try Row.fetchOne(db, sql: "SELECT * FROM scheduleException WHERE occurrence=?",
                         arguments: [id.storageKey]).map(decodeException)
    }

    static func save(_ record: ExceptionRecord, zone: String, in db: Database, importing: Bool = false) throws {
        try record.validate()
        // A supported UTC instant can spill into another year locally. Verify
        // the owner's zone even for archived profiles and disabled schedules.
        if let span = record.destination {
            guard let tz = TimeZone(identifier: zone),
                  (try? WorkCalendar(timeZone: tz).civilBounds(in: span)) != nil
            else { throw PlanError.invalidChange }
        }
        let key = record.change.id
        let prior = try exception(key, in: db)
        if importing {
            guard prior == nil else { throw StoreFailure.invalid }
        } else {
            guard (prior?.revision ?? 0) + 1 == record.revision,
                  prior.map({ $0.modified <= record.modified }) ?? true else { throw StoreFailure.stale }
        }
        try TrackingBudget.reserve(.exception(record), in: db)
        let data = try JSONEncoder().encode(record.change)
        try db.execute(sql: """
            INSERT INTO scheduleException(occurrence,profile,rule,originDay,begin,finish,revision,modified,retired,data)
            VALUES(?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(occurrence) DO UPDATE SET begin=excluded.begin,finish=excluded.finish,revision=excluded.revision,
                modified=excluded.modified,retired=excluded.retired,data=excluded.data
            """, arguments: [key.storageKey, key.profile, record.ruleID, record.originDay?.ordinalKey,
                             record.destination?.start.timeIntervalSinceReferenceDate,
                             record.destination?.end.timeIntervalSinceReferenceDate, record.revision,
                             record.modified.timeIntervalSinceReferenceDate, record.retired, data])
    }

    /// Load the active predecessor plus transitions within the lookback.
    /// Include the source version of a replacement moved into the given page.
    static func resolver(_ policy: TrackingPolicy, range: WorkInterval, in db: Database) throws -> PlanResolver {
        guard let zone = TimeZone(identifier: policy.zone) else { throw PlanError.unknownZone }
        let calendar = WorkCalendar(timeZone: zone)
        let profile = policy.profile
        let days = try calendar.civilBounds(in: range)
        let first = days.lowerBound
        let last = days.upperBound
        let offset = try Int.fetchOne(db, sql: """
            SELECT COALESCE(MAX(maxOffset),0) FROM ruleVersion WHERE profile=? AND cancelled IS NULL AND effective<=?
            """, arguments: [profile, last.ordinalKey]) ?? 0
        guard (0...3_660_000).contains(offset) else { throw StoreFailure.damaged }
        let a = first.adding(days: -offset)?.ordinalKey ?? 0
        let b = last.ordinalKey
        let records = try Row.fetchAll(db, sql: """
            SELECT * FROM scheduleException INDEXED BY exception_source
            WHERE profile=? AND retired=0 AND originDay BETWEEN ? AND ?
            UNION ALL
            SELECT * FROM scheduleException INDEXED BY exception_destination
            WHERE profile=? AND retired=0 AND finish>? AND begin<? AND (originDay IS NULL OR originDay NOT BETWEEN ? AND ?)
            """, arguments: [profile,a,b,profile,range.start.timeIntervalSinceReferenceDate,
                             range.end.timeIntervalSinceReferenceDate,a,b]).map(decodeException)
        let timeline = try Row.fetchAll(db, sql: """
            SELECT * FROM ruleVersion WHERE profile=? AND cancelled IS NULL AND effective BETWEEN ? AND ?
            """, arguments: [profile,a,b]).map(decodeRule)
        var versions = Dictionary(uniqueKeysWithValues: timeline.map { ($0.version.id, $0.version) })
        let predecessors = Set(records.compactMap { $0.originDay?.ordinalKey }.filter { $0 < a || $0 > b } + [a])
        for day in predecessors {
            if let row = try Row.fetchOne(db, sql: """
                SELECT * FROM ruleVersion WHERE profile=? AND cancelled IS NULL AND effective<=?
                ORDER BY effective DESC LIMIT 1
                """, arguments: [profile,day]) {
                let version = try decodeRule(row).version
                versions[version.id] = version
            }
        }
        return PlanResolver(profile: profile, zone: policy.zone, versions: Array(versions.values),
                            changes: records.map(\.change))
    }
}
