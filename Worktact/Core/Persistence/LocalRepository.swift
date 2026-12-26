import Foundation
import GRDB

actor LocalRepository: FoundationRepository {
    private let root: URL
    let clock: any WorkClock
    private var queue: DatabaseQueue?

    init(root: URL, clock: any WorkClock = SystemWorkClock()) {
        self.root = root
        self.clock = clock
    }

    private var files: SnapshotFiles { SnapshotFiles(directory: root.appending(path: "Snapshots")) }

    func access() throws -> DatabaseQueue {
        guard let queue else { throw StoreFailure.invalid }
        return queue
    }

    func open() throws -> FoundationState {
        if queue == nil {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let candidate = try DatabaseQueue(path: root.appending(path: "work.sqlite").path)
            try FoundationDatabase.prepare(candidate)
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
            try state.apply(change)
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
        return try access().read { try WorkArchive.export(in: $0) }
    }

    func snapshots() throws -> [LocalSnapshot] { try files.list() }
    func data(for snapshot: LocalSnapshot) throws -> Data { try files.read(snapshot) }
    func maintainBackups() throws {
        let revision = try open().revision
        try files.rotate(revision: revision, now: clock.now()) { try export() }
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
            let report = try archive.replace(in: db, revision: archive.state.revision)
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
        return try access().write { db in
            let original = try FoundationDatabase.read(db)
            guard original.revision == revision else { throw StoreFailure.stale }
            var next = replacement.state
            next.revision = original.revision
            if next == original, try replacement.matchesTracking(in: db) { return original }
            try snapshots.protect(WorkArchive.export(in: db))
            return try replacement.replace(in: db, revision: original.revision + 1).state
        }
    }
}
