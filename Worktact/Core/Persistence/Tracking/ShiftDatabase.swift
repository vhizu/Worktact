import Foundation
import GRDB

/// The caller owns the GRDB transaction. Header, sessions and event must commit
/// together. No partial write survives a rejected constraint or stale revision.
enum ShiftDatabase {
    private struct Projection {
        let status: String
        let begin: Double?
        let finish: Double?
        let deadline: Double?
        let plannedStart: Double?

        init(_ item: ActualShift) {
            plannedStart = item.planned?.span.start.timeIntervalSinceReferenceDate
            switch item.phase {
            case let .working(start, until):
                status = "working"
                begin = start.timeIntervalSinceReferenceDate
                deadline = until?.timeIntervalSinceReferenceDate
                finish = nil
            case .finished(let span):
                status = "finished"
                begin = span.start.timeIntervalSinceReferenceDate
                finish = span.end.timeIntervalSinceReferenceDate
                deadline = nil
            case .skipped:
                status = "skipped"
                begin = nil
                finish = nil
                deadline = nil
            }
        }
    }

    static func unpack(_ row: Row, in db: Database) throws -> ActualShift {
        let bytes: Data = try row.decode(forColumn: "header")
        let header = try JSONDecoder().decode(ActualShift.self, from: bytes)
        let indexed = Projection(header)
        let id: UUID = try row.decode(forColumn: "id")
        let profile: UUID = try row.decode(forColumn: "profile")
        let key: String? = try row.decode(forColumn: "occurrence")
        let status: String = try row.decode(forColumn: "status")
        let begin: Double? = try row.decode(forColumn: "begin")
        let finish: Double? = try row.decode(forColumn: "finish")
        let deadline: Double? = try row.decode(forColumn: "deadline")
        let plannedStart: Double? = try row.decode(forColumn: "plannedStart")
        let revision: Int = try row.decode(forColumn: "revision")
        guard header.id == id, header.profile == profile, header.revision == revision,
              key == header.planned?.id.storageKey, status == indexed.status,
              indexed.begin == begin, indexed.finish == finish, indexed.deadline == deadline,
              indexed.plannedStart == plannedStart else { throw StoreFailure.damaged }
        let sessions = try Row.fetchAll(db, sql: """
            SELECT * FROM breakSession WHERE actual=? ORDER BY begin
            """, arguments: [id]).map { entry in
            let stamp: Double? = try entry.decode(forColumn: "finish")
            return try BreakSession(id: entry.decode(forColumn: "id"), kindID: entry.decode(forColumn: "kind"),
                                    start: Date(timeIntervalSinceReferenceDate: entry.decode(forColumn: "begin")),
                                    end: stamp.map { Date(timeIntervalSinceReferenceDate: $0) })
        }
        return try header.attaching(sessions)
    }

    static func fetch(_ id: UUID, in db: Database) throws -> ActualShift? {
        try Row.fetchOne(db, sql: "SELECT * FROM actualShift WHERE id=?", arguments: [id])
            .map { try unpack($0, in: db) }
    }

    static func linked(_ key: OccurrenceKey, in db: Database) throws -> ActualShift? {
        try Row.fetchOne(db, sql: "SELECT * FROM actualShift WHERE occurrence=?", arguments: [key.storageKey])
            .map { try unpack($0, in: db) }
    }

    static func open(profile: UUID, in db: Database) throws -> [ActualShift] {
        try Row.fetchAll(db, sql: """
            SELECT * FROM actualShift WHERE profile=? AND status='working' ORDER BY begin,id
            """, arguments: [profile]).map { try unpack($0, in: db) }
    }

    /// Includes skipped occurrences by planned start and incoming overnight work.
    static func history(profile: UUID, range: WorkInterval, in db: Database) throws -> [ActualShift] {
        let a = range.start.timeIntervalSinceReferenceDate
        let b = range.end.timeIntervalSinceReferenceDate
        let rows = try Row.fetchAll(db, sql: """
            SELECT * FROM actualShift INDEXED BY actual_by_end
            WHERE profile=? AND status='finished' AND finish>? AND begin<?
            UNION ALL
            SELECT * FROM actualShift INDEXED BY actual_open
            WHERE profile=? AND status='working' AND begin<? AND (deadline IS NULL OR deadline>?)
            UNION ALL
            SELECT * FROM actualShift INDEXED BY actual_absent
            WHERE profile=? AND status='skipped' AND plannedStart>=? AND plannedStart<?
            ORDER BY begin,id
            """, arguments: [profile,a,b,profile,b,a,profile,a,b])
        return try rows.map { try unpack($0, in: db) }
    }

    static func write(_ item: ActualShift, in db: Database, importing: Bool = false) throws {
        try TrackingBudget.reserve(.shift(item), in: db)
        let projection = Projection(item)
        let header = try JSONEncoder().encode(item.header())
        let occurrence = item.planned?.id.storageKey
        if let old = try fetch(item.id, in: db) {
            guard !importing, old.revision + 1 == item.revision, old.profile == item.profile,
                  old.created == item.created, old.modified <= item.modified, old.source == item.source,
                  old.planned == item.planned, old.zone == item.zone, old.rest.policy == item.rest.policy
            else { throw StoreFailure.stale }
            try db.execute(sql: "DELETE FROM breakSession WHERE actual=?", arguments: [item.id])
            try db.execute(sql: """
                UPDATE actualShift SET status=?,begin=?,finish=?,deadline=?,revision=?,header=?
                WHERE id=? AND revision=?
                """, arguments: [projection.status, projection.begin, projection.finish, projection.deadline,
                                 item.revision, header, item.id, old.revision])
        } else {
            guard importing || item.revision == 1 else { throw StoreFailure.stale }
            try db.execute(sql: """
                INSERT INTO actualShift(id,profile,occurrence,status,begin,finish,deadline,plannedStart,revision,header)
                VALUES(?,?,?,?,?,?,?,?,?,?)
                """, arguments: [item.id, item.profile, occurrence, projection.status, projection.begin,
                                 projection.finish, projection.deadline, projection.plannedStart, item.revision, header])
        }
        for session in item.rest.sessions {
            try db.execute(sql: """
                INSERT INTO breakSession(id,actual,kind,begin,finish) VALUES(?,?,?,?,?)
                """, arguments: [session.id, item.id, session.kindID, session.start.timeIntervalSinceReferenceDate,
                                 session.end?.timeIntervalSinceReferenceDate])
        }
        guard try fetch(item.id, in: db) == item else { throw StoreFailure.damaged }
    }
}
