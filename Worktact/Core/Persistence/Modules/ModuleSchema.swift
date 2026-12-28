import Foundation
import GRDB

/// Only new tables and indexes. An archive holds the ordered revisions and
/// separate image payloads. Rebuild the query heads and links on restore.
enum ModuleSchema {
    static let migration = "pay-workspace-v4"

    static func install(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE payDecision (
                id BLOB PRIMARY KEY NOT NULL, profile BLOB NOT NULL REFERENCES profile(id),
                ordinal INTEGER NOT NULL CHECK(ordinal > 0), recorded REAL NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('calendar','change','receipt','adjustment','factors')),
                currency TEXT, effective REAL, payload BLOB NOT NULL,
                UNIQUE(profile,ordinal), UNIQUE(profile,id)
            );
            CREATE INDEX pay_timeline ON payDecision(profile,kind,effective);
            CREATE INDEX pay_currency ON payDecision(profile,currency,recorded);
            CREATE TABLE payWindow (
                id BLOB PRIMARY KEY NOT NULL, profile BLOB NOT NULL REFERENCES profile(id),
                calendar BLOB NOT NULL, currency TEXT NOT NULL, firstDay INTEGER NOT NULL,
                FOREIGN KEY(profile,calendar) REFERENCES payDecision(profile,id),
                UNIQUE(profile,calendar,firstDay,currency), UNIQUE(profile,id)
            );
            CREATE TABLE payPosting (
                profile BLOB NOT NULL, decision BLOB NOT NULL, period BLOB NOT NULL, amount TEXT,
                PRIMARY KEY(decision,period),
                FOREIGN KEY(profile,decision) REFERENCES payDecision(profile,id),
                FOREIGN KEY(profile,period) REFERENCES payWindow(profile,id)
            );
            CREATE INDEX posting_window ON payPosting(profile,period,decision);
            CREATE TABLE workspaceRevision (
                id BLOB PRIMARY KEY NOT NULL, profile BLOB NOT NULL REFERENCES profile(id),
                ordinal INTEGER NOT NULL CHECK(ordinal > 0), recorded REAL NOT NULL,
                kind TEXT NOT NULL CHECK(kind IN ('record','catalog','form','checklist','run','reminder')),
                target TEXT NOT NULL, payload BLOB NOT NULL,
                UNIQUE(profile,ordinal), UNIQUE(profile,kind,target,id), UNIQUE(profile,id)
            );
            CREATE INDEX workspace_timeline ON workspaceRevision(profile,kind,target,ordinal);
            CREATE TABLE workspaceHead (
                profile BLOB NOT NULL, kind TEXT NOT NULL, target TEXT NOT NULL, event BLOB NOT NULL,
                occurred REAL, archived INTEGER NOT NULL CHECK(archived IN (0,1)),
                objectID TEXT, category TEXT, template TEXT, shift BLOB,
                PRIMARY KEY(profile,kind,target),
                FOREIGN KEY(profile,kind,target,event) REFERENCES workspaceRevision(profile,kind,target,id)
            );
            CREATE INDEX workspace_page ON workspaceHead(profile,kind,archived,occurred,target);
            CREATE INDEX workspace_shift ON workspaceHead(profile,kind,shift,occurred,target);
            CREATE INDEX workspace_category ON workspaceHead(profile,kind,category,occurred,target);
            CREATE INDEX workspace_object ON workspaceHead(profile,kind,objectID,occurred,target);
            CREATE INDEX workspace_form ON workspaceHead(profile,kind,template,occurred,target);
            CREATE TABLE workspaceIdentity (
                id BLOB PRIMARY KEY NOT NULL, profile BLOB NOT NULL REFERENCES profile(id),
                kind TEXT NOT NULL, target TEXT NOT NULL,
                FOREIGN KEY(profile,kind,target) REFERENCES workspaceHead(profile,kind,target)
            );
            CREATE TABLE workspacePhoto (
                id BLOB PRIMARY KEY NOT NULL, profile BLOB NOT NULL REFERENCES profile(id),
                fileID BLOB NOT NULL UNIQUE CHECK(length(fileID)=16),
                size INTEGER NOT NULL CHECK(size BETWEEN 1 AND 4194304),
                digest BLOB NOT NULL CHECK(length(digest)=32), UNIQUE(profile,id)
            );
            CREATE TABLE workspacePhotoLink (
                profile BLOB NOT NULL, event BLOB NOT NULL, photo BLOB NOT NULL,
                PRIMARY KEY(event,photo),
                FOREIGN KEY(profile,event) REFERENCES workspaceRevision(profile,id),
                FOREIGN KEY(profile,photo) REFERENCES workspacePhoto(profile,id)
            );
            CREATE INDEX workspace_photos ON workspacePhotoLink(profile,photo,event);
            """)
    }

    static func clearForReplacement(in db: Database) throws {
        try db.execute(sql: """
            DELETE FROM workspacePhotoLink;
            DELETE FROM workspacePhoto;
            DELETE FROM workspaceIdentity;
            DELETE FROM workspaceHead;
            DELETE FROM workspaceRevision;
            DELETE FROM payFactorHead;
            DELETE FROM payRemainder;
            DELETE FROM payPosting;
            DELETE FROM payWindow;
            DELETE FROM payDecision;
            """)
    }

    static let balanceMigration = "pay-remainder-v7"

    /// Only a derived index. Backups continue to contain the original
    /// receipts and restore reconstructs this table in the same transaction.
    static func installBalances(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE payRemainder (
                profile BLOB NOT NULL REFERENCES profile(id), currency TEXT NOT NULL,
                amount TEXT NOT NULL, PRIMARY KEY(profile,currency)
            );
            CREATE INDEX pay_history ON payDecision(profile,currency,kind,ordinal);
            """)
        let ledger = PayLedger(db: db)
        for owner in try UUID.fetchAll(db, sql: "SELECT id FROM profile") {
            var totals = [String: PayReceiptTotal]()
            var cursor = 0
            while true {
                try Task.checkCancellation()
                let rows = try Row.fetchAll(db, sql: """
                    SELECT ordinal,currency,id,payload FROM payDecision
                    WHERE profile=? AND kind='receipt' AND ordinal>? ORDER BY ordinal LIMIT 32
                    """, arguments: [owner, cursor])
                for row in rows {
                    let event = try ledger.decode(row, owner: owner)
                    guard case .receipt(let receipt) = event.entry else { throw StoreFailure.damaged }
                    let code = receipt.payment.amount.currency.code
                    guard try row.decode(forColumn: "currency") == code else { throw StoreFailure.damaged }
                    totals[code] = try (totals[code] ?? .zero).adding(receipt.payment.unallocated(), historical: true)
                    cursor = try row.decode(forColumn: "ordinal")
                }
                if rows.count < 32 { break }
            }
            for (code, total) in totals { try ledger.setRemainder(owner, code: code, total: total) }
        }
    }

    static let factorMigration = "pay-factor-heads-v8"

    /// One replaceable pointer per version and period. The immutable input
    /// stays in payDecision, including every superseded forecast.
    static func installFactors(in db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE payFactorHead (
                profile BLOB NOT NULL, period BLOB NOT NULL, version BLOB NOT NULL,
                decision BLOB NOT NULL UNIQUE, hasUnits INTEGER NOT NULL CHECK(hasUnits IN (0,1)),
                PRIMARY KEY(profile,period,version),
                FOREIGN KEY(profile,decision) REFERENCES payDecision(profile,id),
                FOREIGN KEY(profile,period) REFERENCES payWindow(profile,id),
                FOREIGN KEY(decision,period) REFERENCES payPosting(decision,period)
            );
            CREATE INDEX pay_factor_units ON payFactorHead(profile,hasUnits,decision);
            """)
        let ledger = PayLedger(db: db)
        for owner in try UUID.fetchAll(db, sql: "SELECT id FROM profile") {
            var cursor = 0
            while true {
                try Task.checkCancellation()
                let rows = try Row.fetchAll(db, sql: """
                    SELECT ordinal,id,payload FROM payDecision
                    WHERE profile=? AND kind='factors' AND ordinal>? ORDER BY ordinal LIMIT 32
                    """, arguments: [owner, cursor])
                for row in rows {
                    try ledger.indexFactors(ledger.decode(row, owner: owner))
                    cursor = try row.decode(forColumn: "ordinal")
                }
                if rows.count < 32 { break }
            }
        }
    }

    static func payload<T: Codable & Equatable>(_ value: T) throws -> Data {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= ArchiveFrames.frameLimit else { throw StoreFailure.tooLarge }
        guard try ArchiveJSON.decode(T.self, from: bytes) == value else { throw StoreFailure.damaged }
        return bytes
    }
}
