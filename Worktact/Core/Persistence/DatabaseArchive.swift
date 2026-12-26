import Foundation
import GRDB

extension WorkArchive {
    /// Call inside the same SQLite transaction as the protected operation.
    static func export(in db: Database) throws -> Data {
        let state = try FoundationDatabase.read(db)
        return try encode(state) { append in
            _ = try TrackingArchive.stream(in: db, emit: append)
        }
    }

    /// Comparing records avoids dependence on JSON key order and allows a
    /// second restore of an unchanged database to be a no-op.
    func matchesTracking(in db: Database) throws -> Bool {
        var input = self
        do {
            _ = try TrackingArchive.stream(in: db) { item in
                guard try input.next() == item else { throw Comparison.different }
            }
            return try input.next() == nil
        } catch Comparison.different {
            return false
        }
    }

    private enum Comparison: Error { case different }

    /// Only for an isolated staging database or the final, protected write.
    func replace(in db: Database, revision: Int) throws -> BackupReport {
        var replacement = state
        replacement.revision = revision
        _ = try FoundationArchive.encode(replacement)
        let profiles = Set(replacement.profiles.map(\.id))
        let active = Set(replacement.active.map(\.id))
        let enabled = replacement.preferences.modules.contains(.schedule)
        try TrackingArchive.clearForReplacement(in: db)
        try FoundationDatabase.save(replacement, in: db, replacing: true)
        var input = self
        var counts = TrackingCounts()
        while let item = try input.next() {
            switch item {
            case .policy(let value):
                guard !value.breaks.kinds.isEmpty, value.consent == nil || (enabled && active.contains(value.profile)),
                      replacement.profiles.contains(where: { $0.id == value.profile && $0.zone == value.zone })
                else { throw StoreFailure.invalid }
            case .shift(let value):
                if case .working = value.phase, !active.contains(value.profile) { throw StoreFailure.invalid }
            default: break
            }
            try TrackingArchive.apply(item, profiles: profiles, in: db)
            counts.add(item)
        }
        guard try FoundationDatabase.read(db) == replacement,
              try Row.fetchOne(db, sql: """
                SELECT 1 FROM trackingEvent WHERE category='actual'
                GROUP BY target HAVING COUNT(*) != COUNT(DISTINCT revision) LIMIT 1
                """) == nil,
              try Int.fetchOne(db, sql: "SELECT COALESCE(SUM(revision),0) FROM actualShift")
                == Int.fetchOne(db, sql: "SELECT COUNT(*) FROM trackingEvent WHERE category='actual'"),
              try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil,
              try matchesTracking(in: db) else { throw StoreFailure.damaged }
        return BackupReport(state: replacement, tracking: counts)
    }
}
