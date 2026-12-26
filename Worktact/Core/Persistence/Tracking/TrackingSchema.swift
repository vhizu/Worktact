import GRDB

/// Additive DDL only. No mutation of existing profiles, module settings or archives.
enum TrackingSchema {
    static let name = "tracking-v2"

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE trackingPolicy (
                profile BLOB PRIMARY KEY NOT NULL REFERENCES profile(id),
                revision INTEGER NOT NULL CHECK(revision > 0),
                payload BLOB NOT NULL
            );
            CREATE TABLE shiftTypeVersion (
                version BLOB PRIMARY KEY NOT NULL,
                profile BLOB NOT NULL REFERENCES profile(id),
                typeID BLOB NOT NULL,
                current INTEGER NOT NULL CHECK(current IN (0, 1)),
                data BLOB NOT NULL, created REAL NOT NULL
            );
            CREATE UNIQUE INDEX current_shift_type ON shiftTypeVersion(profile,typeID) WHERE current=1;

            CREATE TABLE ruleVersion (
                id BLOB PRIMARY KEY NOT NULL,
                profile BLOB NOT NULL REFERENCES profile(id),
                effective INTEGER NOT NULL,
                maxOffset INTEGER NOT NULL CHECK(maxOffset >= 0),
                created REAL NOT NULL, cancelled REAL,
                data BLOB NOT NULL,
                UNIQUE(profile,id)
            );
            CREATE UNIQUE INDEX active_rule_date ON ruleVersion(profile,effective) WHERE cancelled IS NULL;
            CREATE INDEX rule_history ON ruleVersion(profile,effective,id);

            CREATE TABLE scheduleException (
                occurrence TEXT PRIMARY KEY NOT NULL,
                profile BLOB NOT NULL REFERENCES profile(id),
                rule BLOB, originDay INTEGER,
                begin REAL, finish REAL,
                revision INTEGER NOT NULL CHECK(revision > 0),
                modified REAL NOT NULL, retired INTEGER NOT NULL CHECK(retired IN (0,1)),
                data BLOB NOT NULL,
                CHECK((rule IS NULL) = (originDay IS NULL)),
                CHECK((begin IS NULL) = (finish IS NULL)),
                CHECK(rule IS NOT NULL OR begin IS NOT NULL),
                CHECK(finish IS NULL OR finish > begin),
                FOREIGN KEY(profile,rule) REFERENCES ruleVersion(profile,id)
            );
            CREATE INDEX exception_source ON scheduleException(profile,originDay) WHERE retired=0;
            CREATE INDEX exception_destination ON scheduleException(profile,finish,begin) WHERE retired=0;

            CREATE TABLE actualShift (
                id BLOB PRIMARY KEY NOT NULL,
                profile BLOB NOT NULL REFERENCES profile(id),
                occurrence TEXT UNIQUE,
                status TEXT NOT NULL CHECK(status IN ('working','finished','skipped')),
                begin REAL, finish REAL, deadline REAL, plannedStart REAL,
                revision INTEGER NOT NULL CHECK(revision > 0),
                header BLOB NOT NULL,
                CHECK((occurrence IS NULL) = (plannedStart IS NULL)),
                CHECK((status='skipped' AND occurrence IS NOT NULL AND begin IS NULL AND finish IS NULL AND deadline IS NULL)
                   OR (status='working' AND begin IS NOT NULL AND finish IS NULL AND (deadline IS NULL OR deadline > begin))
                   OR (status='finished' AND begin IS NOT NULL AND finish IS NOT NULL AND finish > begin AND deadline IS NULL))
            );
            CREATE INDEX actual_by_end ON actualShift(profile,finish,begin) WHERE status='finished';
            CREATE INDEX actual_by_start ON actualShift(profile,begin,id);
            CREATE INDEX actual_open ON actualShift(profile,deadline) WHERE status='working';
            CREATE INDEX actual_by_plan ON actualShift(profile,plannedStart) WHERE occurrence IS NOT NULL;
            CREATE INDEX actual_absent ON actualShift(profile,plannedStart) WHERE status='skipped';

            CREATE TABLE breakSession (
                id BLOB PRIMARY KEY NOT NULL, actual BLOB NOT NULL REFERENCES actualShift(id),
                kind BLOB NOT NULL, begin REAL NOT NULL, finish REAL,
                CHECK(finish IS NULL OR finish > begin)
            );
            CREATE UNIQUE INDEX single_open_break ON breakSession(actual) WHERE finish IS NULL;
            CREATE UNIQUE INDEX shift_break_order ON breakSession(actual,begin);
            CREATE TRIGGER protect_actual_update BEFORE UPDATE ON actualShift BEGIN
                SELECT CASE WHEN OLD.profile != NEW.profile OR OLD.id != NEW.id
                  OR OLD.occurrence IS NOT NEW.occurrence OR OLD.plannedStart IS NOT NEW.plannedStart
                  OR NEW.revision != OLD.revision+1 THEN RAISE(ABORT,'invalid shift revision') END;
                SELECT CASE WHEN EXISTS (
                    SELECT 1 FROM breakSession b WHERE b.actual=OLD.id AND
                      (NEW.begin IS NULL OR b.begin < NEW.begin
                       OR b.begin >= coalesce(NEW.finish, NEW.deadline)
                       OR b.finish > coalesce(NEW.finish, NEW.deadline))
                ) THEN RAISE(ABORT,'break bounds') END;
            END;
            CREATE TRIGGER protect_break_insert BEFORE INSERT ON breakSession BEGIN
                SELECT CASE WHEN NOT EXISTS (
                    SELECT 1 FROM actualShift a
                    WHERE a.id=NEW.actual AND a.begin <= NEW.begin
                      AND (a.finish IS NULL OR (NEW.begin < a.finish AND (NEW.finish IS NULL OR NEW.finish <= a.finish)))
                      AND (a.deadline IS NULL OR (NEW.begin < a.deadline AND (NEW.finish IS NULL OR NEW.finish <= a.deadline)))
                ) THEN RAISE(ABORT,'break bounds') END;
                SELECT CASE WHEN EXISTS (
                    SELECT 1 FROM breakSession b WHERE b.actual=NEW.actual
                      AND (b.finish IS NULL OR b.finish > NEW.begin)
                      AND (NEW.finish IS NULL OR NEW.finish > b.begin)
                ) THEN RAISE(ABORT,'overlap') END;
            END;
            CREATE TRIGGER breaks_require_validated_replacement BEFORE UPDATE ON breakSession BEGIN
                SELECT RAISE(ABORT,'replace in aggregate transaction');
            END;

            CREATE TABLE trackingEvent (
                id BLOB PRIMARY KEY NOT NULL,
                profile BLOB NOT NULL REFERENCES profile(id),
                category TEXT NOT NULL, target TEXT NOT NULL, reason TEXT NOT NULL,
                changed REAL NOT NULL, revision INTEGER NOT NULL CHECK(revision > 0)
            );
            CREATE INDEX tracking_audit ON trackingEvent(profile,changed,id);
            """)
    }
}
