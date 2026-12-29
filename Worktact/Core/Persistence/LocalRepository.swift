import Foundation
import GRDB

actor LocalRepository: FoundationRepository {
    private let root: URL
    let clock: any WorkClock
    private var queue: DatabaseQueue?
    private var verifiedAutomatic: SnapshotFiles.Stamp?

    init(root: URL, clock: any WorkClock = SystemWorkClock()) {
        self.root = root
        self.clock = clock
    }

    private var files: SnapshotFiles { SnapshotFiles(directory: root.appending(path: "Snapshots")) }
    var attachments: WorkspaceFiles { WorkspaceFiles(directory: root.appending(path: "Attachments")) }

    /// Called on this actor outside write transactions. If cleanup is interrupted
    /// the persistent markers remain for the next open. Never report a committed
    /// transaction as failed merely because deferred cleanup needs another pass.
    func withAttachments<T>(_ operation: (Database, WorkspaceFiles) throws -> T) throws -> T {
        let storage = attachments
        let queue = try access()
        try queue.read { try storage.reconcile(in: $0) }
        defer { try? queue.read { try storage.reconcile(in: $0) } }
        return try queue.write { try operation($0, storage) }
    }

    func access() throws -> DatabaseQueue {
        guard let queue else { throw StoreFailure.invalid }
        return queue
    }

    func open() throws -> FoundationState {
        if queue == nil {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let candidate = try DatabaseQueue(path: root.appending(path: "work.sqlite").path)
            try FoundationDatabase.prepare(candidate)
            let storage = attachments
            try candidate.read { try storage.reconcile(in: $0) }
            queue = candidate
        }
        return try access().read { try FoundationDatabase.read($0) }
    }

    func commit(_ change: FoundationChange, revision: Int) throws -> FoundationState {
        let now = clock.now()
        return try access().write { db in
            var state = try FoundationDatabase.read(db)
            guard state.revision == revision else { throw StoreFailure.stale }
            let before = state
            let writer = TrackingWriter(state: before, now: now, in: db)
            _ = try writer.catchUp()
            try state.apply(change, at: now)
            try writer.transition(from: before, to: state)
            // Preserve the ability to create a protective copy before every restore.
            _ = try FoundationArchive.encode(state)
            try FoundationDatabase.save(state, in: db)
            let saved = try FoundationDatabase.read(db)
            guard state == saved else { throw StoreFailure.damaged }
            return saved
        }
    }

    func export() throws -> Data {
        if queue == nil { _ = try open() }
        let storage = attachments
        return try access().read { try WorkArchive.export(in: $0, files: storage) }
    }

    func snapshots() throws -> [LocalSnapshot] { try files.list() }
    func data(for snapshot: LocalSnapshot) throws -> Data {
        if snapshot.id == verifiedAutomatic?.id { verifiedAutomatic = nil }
        return try files.read(snapshot)
    }
    func maintainBackups() throws {
        let revision = try open().revision
        let prior = verifiedAutomatic
        verifiedAutomatic = nil
        verifiedAutomatic = try files.rotate(revision: revision, now: clock.now(), verified: prior, validateForCleanup: { data in
            _ = try report(data)
        }) { try export() }
    }

    func preview(_ data: Data) throws -> FoundationState {
        try report(data).state
    }

    func report(_ data: Data) throws -> BackupReport {
        let archive = try WorkArchive(data: data)
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        defer { try? FileManager.default.removeItem(at: folder) }
        let staging = try DatabaseQueue(path: folder.appending(path: "check.sqlite").path)
        try FoundationDatabase.prepare(staging)
        let now = clock.now()
        return try staging.write { db in
            let storage = WorkspaceFiles(directory: folder.appending(path: "Attachments"))
            let report = try archive.replace(in: db, revision: archive.state.revision, files: storage)
            // Exercise the same catch-up and dashboard reads as a real launch.
            // Their writes stay in the disposable database, outside the archive.
            _ = try TrackingWriter(state: report.state, now: now, in: db)
                .run(nil, revision: nil, state: report.state)
            return report
        }
    }

    func restore(_ data: Data, revision: Int) throws -> FoundationState {
        let replacement = try WorkArchive(data: data)
        _ = try report(data)
        let snapshots = files
        return try withAttachments { db, storage in
            let original = try FoundationDatabase.read(db)
            guard original.revision == revision else { throw StoreFailure.stale }
            var next = replacement.state
            next.revision = original.revision
            if next == original, try replacement.matchesTracking(in: db, files: storage) { return original }
            try snapshots.protect(WorkArchive.export(in: db, files: storage))
            return try replacement.replace(in: db, revision: original.revision + 1, files: storage).state
        }
    }
}
