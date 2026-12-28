import Foundation
import GRDB

/// The host holds one consistent read transaction or one replacement write
/// transaction. A failed export invalidates the entire output, including any
/// previously emitted prefix. The enclosing archive must detect truncation.
enum ModuleBackup {
    private static func owners(_ profiles: [WorkProfile], in db: Database) throws -> [UUID: WorkProfile] {
        var result = [UUID: WorkProfile]()
        for profile in profiles {
            try Task.checkCancellation()
            guard result.updateValue(profile, forKey: profile.id) == nil,
                  try Int.fetchOne(db, sql: "SELECT 1 FROM profile WHERE id=?", arguments: [profile.id]) == 1
            else { throw StoreFailure.damaged }
        }
        return result
    }

    /// Binary UUID order, then payment decisions, photos, and workspace
    /// revisions. Photos precede all references, including historical ones.
    static func stream(profiles: [WorkProfile], db: Database, files: WorkspaceFiles,
                       validate: (Data) throws -> Void, shift: (UUID) throws -> WorkspaceShift?,
                       emit: (ModuleRecord) throws -> Void) throws {
        try Task.checkCancellation()
        _ = try owners(profiles, in: db)
        var audit = ModuleAudit(db: db)
        try audit.checkFiles(files)
        for profile in profiles.sorted(by: { $0.id.uuidString < $1.id.uuidString }) {
            try Task.checkCancellation()
            try audit.pay(profile: profile.id, emit: emit)
            try audit.photos(profile: profile.id, files: files, validate: validate, emit: emit)
            try audit.workspace(profile: profile, shift: shift, emit: emit)
        }
        try audit.verifyCounts()
        try Task.checkCancellation()
    }

    /// Construct after restoring profile and shift ownership. The caller
    /// rolls back on any error and reconciles pending files after the SQLite
    /// transaction ends. This object never commits, clears or deletes files.
    struct Restore {
        private let owners: [UUID: WorkProfile]
        private let db: Database
        private let files: WorkspaceFiles
        private var current: UUID?
        private var book: PayBook?
        private var lastPhoto: UUID?
        private var workspaceStarted = false
        private var accepting = true
        private var received = 0

        init(profiles: [WorkProfile], db: Database, files: WorkspaceFiles) throws {
            try Task.checkCancellation()
            try ModuleAudit(db: db).verifyCounts()
            owners = try ModuleBackup.owners(profiles, in: db)
            self.db = db
            self.files = files
        }

        mutating func replay(_ record: ModuleRecord, validate: (Data) throws -> Void,
                             shift: (UUID) throws -> WorkspaceShift?) throws {
            guard accepting else { throw StoreFailure.invalid }
            accepting = false
            try Task.checkCancellation()
            guard let profile = owners[record.profile] else { throw StoreFailure.damaged }
            if current != profile.id {
                if let current, current.uuidString >= profile.id.uuidString { throw StoreFailure.damaged }
                current = profile.id
                book = nil
                lastPhoto = nil
                workspaceStarted = false
            }
            let ledger = WorkspaceLedger(db: db, files: files)
            switch record {
            case .pay(let event):
                guard !workspaceStarted, lastPhoto == nil else { throw StoreFailure.damaged }
                let prior = book ?? PayBook(profile: profile.id)
                let next = try PayLedger(db: db).insert(event, after: prior, restoring: true)
                // Ordinary writes permit exact retries. An archive must never
                // silently collapse two records into a single stored event.
                guard next.history.count > prior.history.count else { throw StoreFailure.damaged }
                book = next
            case .photo(let image):
                guard !workspaceStarted, lastPhoto.map({ $0.uuidString < image.id.uuidString }) ?? true
                else { throw StoreFailure.damaged }
                book = nil
                try ledger.addPhoto(image.id, profile: image.profile, jpeg: image.bytes, validate: validate)
                lastPhoto = image.id
            case .workspace(let event):
                book = nil
                workspaceStarted = true
                let writer = WorkspaceWriter(ledger: ledger, profile: profile, now: event.recorded)
                try writer.replay(event, shift: shift)
            }
            try Task.checkCancellation()
            received += 1
            accepting = true
        }

        /// Required before committing, including for an empty module stream.
        /// Re-read persisted payloads, derived indexes, attachments and links.
        mutating func finish(validate: (Data) throws -> Void,
                             shift: (UUID) throws -> WorkspaceShift?) throws {
            guard accepting else { throw StoreFailure.invalid }
            accepting = false
            book = nil
            var checked = 0
            try ModuleBackup.stream(profiles: Array(owners.values), db: db, files: files,
                                    validate: validate, shift: shift) { _ in checked += 1 }
            guard checked == received else { throw StoreFailure.damaged }
        }
    }
}
