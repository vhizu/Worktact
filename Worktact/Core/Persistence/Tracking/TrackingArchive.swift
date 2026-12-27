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
    case module(ModuleRecord)

    var owner: UUID {
        switch self {
        case .policy(let item): item.profile
        case .type(let item): item.profile
        case .rule(let item): item.profile
        case .exception(let item): item.change.id.profile
        case .shift(let item): item.profile
        case .event(let item): item.profile
        case .module(let item): item.profile
        }
    }
}

extension TrackingCounts {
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
        case .module(.pay): payDecisions += 1
        case .module(.workspace): workspaceRevisions += 1
        case .module(.photo): photos += 1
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

    static func apply(_ record: TrackingRecord, profiles: [UUID: String], in db: Database) throws {
        guard let zone = profiles[record.owner] else { throw StoreFailure.invalid }
        switch record {
        case .module: throw StoreFailure.invalid
        case .policy(let item): try ScheduleDatabase.save(item, in: db, importing: true)
        case .type(let item): try ScheduleDatabase.insert(item, in: db, importing: true)
        case .rule(let item): try ScheduleDatabase.insert(item, in: db)
        case .exception(let item):
            if item.ruleID != nil { try verifyOrigin(item.change.id, in: db) }
            try ScheduleDatabase.save(item, zone: zone, in: db, importing: true)
        case .shift(let item):
            if let plan = item.planned {
                try verifyOrigin(plan.id, in: db)
                guard !plan.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      plan.colorRGB <= 0xFFFFFF else { throw StoreFailure.invalid }
            }
            try ShiftDatabase.write(item, in: db, importing: true)
        case .event(let item):
            try checkEvent(item, in: db)
            try TrackingJournal.insert(item, in: db)
        }
    }

    private static func checkEvent(_ item: TrackingEvent, in db: Database) throws {
        try item.validate()
        if item.category == .actual {
            guard let id = UUID(uuidString: item.target), let row = try ShiftDatabase.fetch(id, in: db),
                  row.profile == item.profile, item.revision <= row.revision,
                  item.changed >= row.created, item.changed <= row.modified else { throw StoreFailure.invalid }
            if item.reason == .skipped {
                guard row.planned != nil, row.phase == .skipped, item.revision == row.revision
                else { throw StoreFailure.invalid }
            } else if item.revision == row.revision, row.phase == .skipped {
                throw StoreFailure.invalid
            }
            if case .working = row.phase, [.automaticEnd, .manualEnd, .correction].contains(item.reason) {
                throw StoreFailure.invalid
            }
            if item.revision == 1 {
                guard item.changed == row.created,
                      item.reason.rawValue == row.source.rawValue || (item.reason == .skipped && row.planned != nil)
                else { throw StoreFailure.invalid }
            }
            if item.revision == row.revision {
                let latest = row.change == .created ? row.source.rawValue : row.change.rawValue
                guard item.changed == row.modified, item.reason.rawValue == latest else { throw StoreFailure.invalid }
            }
            return
        }
        guard let revision = try Int.fetchOne(db, sql: "SELECT revision FROM trackingPolicy WHERE profile=?",
                                               arguments: [item.profile]),
              revision >= item.revision else { throw StoreFailure.invalid }
        let exists: Int?
        switch item.category {
        case .policy: return
        case .rule:
            exists = try Int.fetchOne(db, sql: "SELECT 1 FROM ruleVersion WHERE id=? AND profile=?",
                                      arguments: [UUID(uuidString: item.target), item.profile])
        case .type:
            exists = try Int.fetchOne(db, sql: "SELECT 1 FROM shiftTypeVersion WHERE version=? AND profile=?",
                                      arguments: [UUID(uuidString: item.target), item.profile])
        case .exception:
            exists = try Int.fetchOne(db, sql: "SELECT 1 FROM scheduleException WHERE occurrence=? AND profile=?",
                                      arguments: [item.target, item.profile])
        case .actual: throw StoreFailure.invalid
        }
        guard exists == 1 else { throw StoreFailure.invalid }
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
            DELETE FROM archiveSize;
            UPDATE archiveTotal SET bytes=0 WHERE id=1;
            """)
    }
}
