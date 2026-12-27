import Foundation
import GRDB

/// Module visibility is global. Its activation history is retained even when
/// the selected profile changes. Validated whole-store replacement cascades.
enum WorkspacePauseStore {
    static let migration = "workspace-pauses-v6"

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE workspacePause (
                configurationID INTEGER NOT NULL DEFAULT 1 REFERENCES configuration(id) ON DELETE CASCADE,
                ordinal INTEGER PRIMARY KEY CHECK(ordinal>0),
                began REAL, reopened REAL,
                CHECK(began IS NOT NULL OR (ordinal=1 AND reopened IS NOT NULL)),
                CHECK(began IS NULL OR typeof(began)='real'),
                CHECK(reopened IS NULL OR typeof(reopened)='real'),
                CHECK(reopened IS NULL OR began IS NULL OR began<=reopened)
            );
            CREATE TRIGGER workspace_pause_order BEFORE INSERT ON workspacePause
            WHEN NEW.ordinal != 1 + COALESCE((SELECT MAX(ordinal) FROM workspacePause),0)
              OR (NEW.ordinal>1 AND NOT EXISTS (
                  SELECT 1 FROM workspacePause WHERE ordinal=NEW.ordinal-1 AND reopened<=NEW.began))
            BEGIN SELECT RAISE(ABORT,'workspace pause order'); END;
            CREATE TRIGGER workspace_pause_close BEFORE UPDATE ON workspacePause
            WHEN OLD.ordinal!=NEW.ordinal OR OLD.began IS NOT NEW.began
              OR OLD.reopened IS NOT NULL OR NEW.reopened IS NULL
            BEGIN SELECT RAISE(ABORT,'workspace pause history'); END;
            CREATE TRIGGER workspace_pause_retain BEFORE DELETE ON workspacePause
            WHEN EXISTS (SELECT 1 FROM configuration WHERE id=OLD.configurationID)
            BEGIN SELECT RAISE(ABORT,'workspace pause history'); END;
            """)
    }

    static func read(_ db: Database) throws -> [ProfileArchiveGap]? {
        let rows = try Row.fetchAll(db, sql: "SELECT ordinal,began,reopened FROM workspacePause ORDER BY ordinal")
        var result = [ProfileArchiveGap]()
        for row in rows {
            try Task.checkCancellation()
            let start: Double? = try row.decode(forColumn: "began")
            let end: Double? = try row.decode(forColumn: "reopened")
            guard try row.decode(forColumn: "ordinal") == result.count + 1 else { throw StoreFailure.damaged }
            result.append(ProfileArchiveGap(start: start.map(Date.init(timeIntervalSinceReferenceDate:)),
                                            end: end.map(Date.init(timeIntervalSinceReferenceDate:))))
        }
        return result.isEmpty ? nil : result
    }

    static func save(_ proposed: [ProfileArchiveGap], in db: Database) throws {
        let prior = try read(db) ?? []
        guard prior.count <= proposed.count else { throw StoreFailure.stale }
        for (index, gap) in proposed.enumerated() {
            try Task.checkCancellation()
            if index < prior.count {
                if prior[index] == gap { continue }
                guard prior[index].start == gap.start, prior[index].end == nil,
                      let end = gap.end else { throw StoreFailure.stale }
                try db.execute(sql: "UPDATE workspacePause SET reopened=? WHERE ordinal=?",
                               arguments: [end.timeIntervalSinceReferenceDate, index + 1])
            } else {
                try db.execute(sql: "INSERT INTO workspacePause(ordinal,began,reopened) VALUES(?,?,?)",
                               arguments: [index + 1, gap.start?.timeIntervalSinceReferenceDate,
                                           gap.end?.timeIntervalSinceReferenceDate])
            }
        }
    }
}
