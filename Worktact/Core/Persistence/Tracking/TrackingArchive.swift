import Foundation
import GRDB

/// A logical backup stream in dependency order. Derived projections and indexes
/// are reconstructed, never copied from an untrusted database file.
enum TrackingRecord: Codable, Equatable, Sendable {
    case policy(TrackingPolicy)
    case type(ShiftTypeRecord)
    case rule(RuleRecord)
    case exception(ExceptionRecord)
    case shift(ActualShift)
    case event(TrackingEvent)

    var owner: UUID {
        switch self {
        case .policy(let item): item.profile
        case .type(let item): item.profile
        case .rule(let item): item.profile
        case .exception(let item): item.change.id.profile
        case .shift(let item): item.profile
        case .event(let item): item.profile
        }
    }
}

struct TrackingCounts: Equatable, Sendable {
    var policies = 0
    var types = 0
    var rules = 0
    var exceptions = 0
    var shifts = 0
    var breaks = 0
    var events = 0

    mutating func add(_ record: TrackingRecord) {
        switch record {
        case .policy: policies += 1
        case .type: types += 1
        case .rule: rules += 1
        case .exception: exceptions += 1
        case .shift(let item):
            shifts += 1
            breaks += item.rest.sessions.count
        case .event: events += 1
        }
    }
}

enum TrackingArchive {
    private enum Table: String, CaseIterable {
        case trackingPolicy, shiftTypeVersion, ruleVersion, scheduleException, actualShift, trackingEvent
    }

    /// The caller opens a single GRDB read transaction. Only one page of each
    /// table and the breaks of the current shift are held while emitting rows.
    static func stream(in db: Database, emit: (TrackingRecord) throws -> Void) throws -> TrackingCounts {
        var counts = TrackingCounts()
        for table in Table.allCases {
            var cursor: Int64 = 0
            while true {
                try Task.checkCancellation()
                let rows = try Row.fetchAll(db, sql: """
                    SELECT rowid AS sequenceNo,* FROM \(table.rawValue) WHERE rowid>? ORDER BY rowid LIMIT 32
                    """, arguments: [cursor])
                if rows.isEmpty { break }
                for row in rows {
                    let record: TrackingRecord
                    switch table {
                    case .trackingPolicy:
                        let id: UUID = try row.decode(forColumn: "profile")
                        record = .policy(try ScheduleDatabase.policy(id, zone: "UTC", in: db))
                    case .shiftTypeVersion:
                        let bytes: Data = try row.decode(forColumn: "data")
                        let type = try JSONDecoder().decode(ShiftTypeSnapshot.self, from: bytes)
                        let version: UUID = try row.decode(forColumn: "version")
                        let id: UUID = try row.decode(forColumn: "typeID")
                        guard type.versionID == version, type.typeID == id else { throw StoreFailure.damaged }
                        let entry = try ShiftTypeRecord(profile: row.decode(forColumn: "profile"), snapshot: type,
                                                       created: Date(timeIntervalSinceReferenceDate: row.decode(forColumn: "created")),
                                                       current: row.decode(forColumn: "current"))
                        try entry.validate()
                        record = .type(entry)
                    case .ruleVersion: record = .rule(try ScheduleDatabase.decodeRule(row))
                    case .scheduleException: record = .exception(try ScheduleDatabase.decodeException(row))
                    case .actualShift: record = .shift(try ShiftDatabase.unpack(row, in: db))
                    case .trackingEvent: record = .event(try TrackingJournal.decode(row))
                    }
                    try emit(record)
                    counts.add(record)
                    cursor = try row.decode(forColumn: "sequenceNo")
                }
            }
        }
        return counts
    }

    static func apply(_ record: TrackingRecord, profiles: Set<UUID>, in db: Database) throws {
        guard profiles.contains(record.owner) else { throw StoreFailure.invalid }
        switch record {
        case .policy(let item): try ScheduleDatabase.save(item, in: db, importing: true)
        case .type(let item): try ScheduleDatabase.insert(item, in: db, importing: true)
        case .rule(let item): try ScheduleDatabase.insert(item, in: db)
        case .exception(let item):
            if item.ruleID != nil { try verifyOrigin(item.change.id, in: db) }
            try ScheduleDatabase.save(item, in: db, importing: true)
        case .shift(let item):
            if let plan = item.planned {
                try verifyOrigin(plan.id, in: db)
                guard !plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      plan.colorRGB <= 0xFFFFFF else { throw StoreFailure.invalid }
            }
            try ShiftDatabase.write(item, in: db, importing: true)
        case .event(let item): try TrackingJournal.insert(item, in: db)
        }
    }

    private static func verifyOrigin(_ key: OccurrenceKey, in db: Database) throws {
        switch key.origin {
        case .extra:
            guard try ScheduleDatabase.exception(key, in: db) != nil else { throw StoreFailure.invalid }
        case let .rule(version,day,slot,period):
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM ruleVersion WHERE id=? AND profile=?",
                                             arguments: [version,key.profile]) else { throw StoreFailure.invalid }
            let rule = try ScheduleDatabase.decodeRule(row).version
            guard day >= rule.effective, let slots = try rule.pattern.value(on: day),
                  slots.contains(where: { $0.id == slot && $0.type.periods.contains { $0.id == period } })
            else { throw StoreFailure.invalid }
        }
    }

    /// Only for an explicitly confirmed replacement, inside the same transaction
    /// as rebuilding the profiles and replaying the validated backup stream.
    static func clearForReplacement(in db: Database) throws {
        try db.execute(sql: """
            DELETE FROM trackingEvent;
            DELETE FROM breakSession;
            DELETE FROM actualShift;
            DELETE FROM scheduleException;
            DELETE FROM ruleVersion;
            DELETE FROM shiftTypeVersion;
            DELETE FROM trackingPolicy;
            """)
    }
}
