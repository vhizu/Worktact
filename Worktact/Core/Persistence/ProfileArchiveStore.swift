import Foundation
import GRDB

/// The archive interval closes on reactivation. All older decisions are
/// immutable. Replacing the entire owner via a validated restore cascades.
enum ProfileArchiveStore {
    static let migration = "profile-archives-v5"

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE profileArchiveGap (
                profile BLOB NOT NULL REFERENCES profile(id) ON DELETE CASCADE,
                ordinal INTEGER NOT NULL CHECK(typeof(ordinal)='integer' AND ordinal>0),
                began REAL, reopened REAL,
                PRIMARY KEY(profile,ordinal),
                CHECK(began IS NOT NULL OR (ordinal=1 AND reopened IS NOT NULL)),
                CHECK(began IS NULL OR typeof(began)='real'),
                CHECK(reopened IS NULL OR typeof(reopened)='real'),
                CHECK(reopened IS NULL OR began IS NULL OR began<=reopened)
            );
            CREATE UNIQUE INDEX profile_archive_open ON profileArchiveGap(profile) WHERE reopened IS NULL;
            CREATE TRIGGER profile_archive_order BEFORE INSERT ON profileArchiveGap
            WHEN NEW.ordinal != 1 + COALESCE((SELECT MAX(ordinal) FROM profileArchiveGap WHERE profile=NEW.profile),0)
              OR (NEW.ordinal>1 AND NOT EXISTS (
                  SELECT 1 FROM profileArchiveGap WHERE profile=NEW.profile AND ordinal=NEW.ordinal-1
                    AND reopened<=NEW.began))
            BEGIN SELECT RAISE(ABORT,'profile archive order'); END;
            CREATE TRIGGER profile_archive_close BEFORE UPDATE ON profileArchiveGap
            WHEN OLD.profile!=NEW.profile OR OLD.ordinal!=NEW.ordinal OR OLD.began IS NOT NEW.began
              OR OLD.reopened IS NOT NULL OR NEW.reopened IS NULL
            BEGIN SELECT RAISE(ABORT,'profile archive history'); END;
            CREATE TRIGGER profile_archive_retain BEFORE DELETE ON profileArchiveGap
            WHEN EXISTS (SELECT 1 FROM profile WHERE id=OLD.profile)
            BEGIN SELECT RAISE(ABORT,'profile archive history'); END;
            """)
    }

    static func read(_ db: Database) throws -> [UUID: [ProfileArchiveGap]]? {
        var result = [UUID: [ProfileArchiveGap]]()
        let rows = try Row.fetchAll(db, sql: """
            SELECT profile,ordinal,began,reopened FROM profileArchiveGap ORDER BY profile,ordinal
            """)
        for row in rows {
            try Task.checkCancellation()
            let id: UUID = try row.decode(forColumn: "profile")
            let start: Double? = try row.decode(forColumn: "began")
            let end: Double? = try row.decode(forColumn: "reopened")
            guard try row.decode(forColumn: "ordinal") == (result[id]?.count ?? 0) + 1 else {
                throw StoreFailure.damaged
            }
            result[id, default: []].append(ProfileArchiveGap(
                start: start.map(Date.init(timeIntervalSinceReferenceDate:)),
                end: end.map(Date.init(timeIntervalSinceReferenceDate:))))
        }
        return result.isEmpty ? nil : result
    }

    static func save(_ proposed: [UUID: [ProfileArchiveGap]]?, in db: Database) throws {
        let prior = try read(db) ?? [:]
        let next = proposed ?? [:]
        guard Set(prior.keys).isSubset(of: next.keys) else { throw StoreFailure.stale }
        for (id, history) in next {
            try Task.checkCancellation()
            let rows = prior[id] ?? []
            guard rows.count <= history.count else { throw StoreFailure.stale }
            for (index, gap) in history.enumerated() {
                if index < rows.count {
                    if rows[index] == gap { continue }
                    guard rows[index].start == gap.start, rows[index].end == nil,
                          let end = gap.end else { throw StoreFailure.stale }
                    try db.execute(sql: "UPDATE profileArchiveGap SET reopened=? WHERE profile=? AND ordinal=?",
                                   arguments: [end.timeIntervalSinceReferenceDate, id, index + 1])
                } else {
                    try db.execute(sql: """
                        INSERT INTO profileArchiveGap(profile,ordinal,began,reopened) VALUES(?,?,?,?)
                        """, arguments: [id, index + 1, gap.start?.timeIntervalSinceReferenceDate,
                                         gap.end?.timeIntervalSinceReferenceDate])
                }
            }
        }
    }
}
