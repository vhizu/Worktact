import Foundation
import GRDB

extension WorkArchive {
    /// Call inside the same SQLite transaction as the protected operation.
    static func export(in db: Database, files: WorkspaceFiles) throws -> Data {
        let state = try FoundationDatabase.read(db)
        let modules = try Int.fetchOne(db, sql: """
            SELECT EXISTS(SELECT 1 FROM payDecision) OR EXISTS(SELECT 1 FROM workspaceRevision)
            """) == 1
        return try encode(state, modules: modules) { append in
            try stream(state, in: db, files: files, emit: append)
        }
    }

    private static func stream(_ state: FoundationState, in db: Database, files: WorkspaceFiles,
                               emit: (TrackingRecord) throws -> Void) throws {
        _ = try TrackingArchive.stream(in: db, emit: emit)
        try ModuleBackup.stream(profiles: state.profiles, db: db, files: files,
                                validate: WorkspaceJPEG.validate, shift: { try workShift($0, in: db) }) {
            try emit(.module($0))
        }
    }

    private static func workShift(_ id: UUID, in db: Database) throws -> WorkspaceShift? {
        try ShiftDatabase.fetch(id, in: db).map {
            WorkspaceShift(id: $0.id, profile: $0.profile, title: $0.id.uuidString)
        }
    }

    /// Comparing records avoids dependence on JSON key order and allows a
    /// second restore of an unchanged database to be a no-op.
    func matchesTracking(in db: Database, files: WorkspaceFiles) throws -> Bool {
        var input = self
        do {
            try Self.stream(state, in: db, files: files) { item in
                guard try input.next() == item else { throw Comparison.different }
            }
            return try input.next() == nil
        } catch Comparison.different {
            return false
        }
    }

    private enum Comparison: Error { case different }

    /// Only for an isolated staging database or the final, protected write.
    func replace(in db: Database, revision: Int, files: WorkspaceFiles) throws -> BackupReport {
        var replacement = state
        replacement.revision = revision
        _ = try FoundationArchive.encode(replacement)
        let profiles = Dictionary(uniqueKeysWithValues: replacement.profiles.map { ($0.id, $0.zone) })
        let active = Set(replacement.active.map(\.id))
        let enabled = replacement.preferences.modules.contains(.schedule)
        try files.markReplacement(in: db)
        try ModuleSchema.clearForReplacement(in: db)
        try TrackingArchive.clearForReplacement(in: db)
        try FoundationDatabase.save(replacement, in: db, replacing: true)
        var input = self
        var counts = TrackingCounts()
        var modules = try ModuleBackup.Restore(profiles: replacement.profiles, db: db, files: files)
        var inModules = false
        while let item = try input.next() {
            switch item {
            case .policy(let value):
                guard !value.breaks.kinds.isEmpty, value.consent == nil || (enabled && active.contains(value.profile)),
                      profiles[value.profile] == value.zone
                else { throw StoreFailure.invalid }
            case .shift(let value):
                if case .working = value.phase, !active.contains(value.profile) { throw StoreFailure.invalid }
            case .module(let record):
                inModules = true
                try TrackingBudget.reserve(item, in: db)
                try modules.replay(record, validate: WorkspaceJPEG.validate, shift: { try Self.workShift($0, in: db) })
                counts.add(item)
                continue
            default: break
            }
            guard !inModules else { throw StoreFailure.invalid }
            try TrackingArchive.apply(item, profiles: profiles, in: db)
            counts.add(item)
        }
        try modules.finish(validate: WorkspaceJPEG.validate, shift: { try Self.workShift($0, in: db) })
        guard try FoundationDatabase.read(db) == replacement,
              try Row.fetchOne(db, sql: """
                WITH ordered AS (
                    SELECT revision, changed, reason,
                           ROW_NUMBER() OVER sequence AS expected,
                           LAG(changed) OVER sequence AS previous,
                           MAX(CASE WHEN reason IN ('automaticEnd','manualEnd','correction') THEN 1 ELSE 0 END)
                               OVER (PARTITION BY target ORDER BY revision ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS closed
                    FROM trackingEvent WHERE category='actual'
                    WINDOW sequence AS (PARTITION BY target ORDER BY revision)
                )
                SELECT 1 FROM ordered WHERE revision != expected OR changed < previous
                  OR (closed = 1 AND reason IN ('automaticEnd','manualEnd','adjustedStart','adjustedEnd'))
                LIMIT 1
                """) == nil,
              try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(revision),0) FROM actualShift")
                == Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trackingEvent WHERE category='actual'"),
              try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil,
              try matchesTracking(in: db, files: files) else { throw StoreFailure.damaged }
        return BackupReport(state: replacement, tracking: counts)
    }
}
