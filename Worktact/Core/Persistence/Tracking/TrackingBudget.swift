import Foundation
import GRDB

/// Index logical backup sizes as rows change. This keeps the cost of editing a
/// single break independent of the number of years already on the device.
enum TrackingBudget {
    static let migration = "archive-capacity-v3"
    static let limit = ArchiveFrames.fileLimit - ArchiveFrames.frameLimit - ArchiveFrames.marker.count - 4 - 32

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE archiveSize (record TEXT PRIMARY KEY NOT NULL, bytes INTEGER NOT NULL CHECK(bytes > 0));
            CREATE TABLE archiveTotal (id INTEGER PRIMARY KEY CHECK(id = 1), bytes INTEGER NOT NULL CHECK(bytes >= 0));
            INSERT INTO archiveTotal VALUES (1,0);
            """)
        _ = try TrackingArchive.stream(in: db) { try reserve($0, in: db) }
    }

    static func reserve(_ record: TrackingRecord, in db: Database) throws {
        let key: String
        var margin = 0
        var measured = record
        switch record {
        case .policy(let row):
            key = "p/" + row.profile.uuidString
            // The automatic replay cursor advances without an editor revision.
            var base = row
            base.checkedThrough = nil
            measured = .policy(base)
            margin = 64
        case .type(let row):
            key = "t/" + row.snapshot.versionID.uuidString
            if row.current { margin = 1 }
        case .rule(let row):
            key = "r/" + row.version.id.uuidString
            if row.cancelled == nil { margin = 64 }
        case .exception(let row): key = "x/" + row.change.id.storageKey
        case .shift(let row): key = "s/" + row.id.uuidString
        case .event(let row): key = "e/" + row.id.uuidString
        case .module(.pay(let row)): key = "pay/" + row.id.uuidString
        case .module(.workspace(let row)): key = "journal/" + row.id.uuidString
        case .module(.photo(let row)): key = "photo/" + row.id.uuidString
        }
        let size = try JSONEncoder().encode(measured).count + margin
        guard size <= ArchiveFrames.frameLimit else { throw StoreFailure.tooLarge }
        let old = try Int.fetchOne(db, sql: "SELECT bytes FROM archiveSize WHERE record=?", arguments: [key]) ?? 0
        guard let total = try Int.fetchOne(db, sql: "SELECT bytes FROM archiveTotal WHERE id=1"),
              total >= old, total <= limit else { throw StoreFailure.damaged }
        let new = size + 4
        let projected = total - old + new
        guard projected <= limit else { throw StoreFailure.tooLarge }
        try db.execute(sql: """
            INSERT INTO archiveSize(record,bytes) VALUES(?,?) ON CONFLICT(record) DO UPDATE SET bytes=excluded.bytes
            """, arguments: [key,new])
        try db.execute(sql: "UPDATE archiveTotal SET bytes=? WHERE id=1", arguments: [projected])
    }
}
