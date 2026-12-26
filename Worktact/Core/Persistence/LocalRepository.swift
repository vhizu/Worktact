import Foundation
import GRDB

actor LocalRepository: FoundationRepository {
    private let root: URL
    private var queue: DatabaseQueue?

    init(root: URL) { self.root = root }

    private var files: SnapshotFiles { SnapshotFiles(directory: root.appending(path: "Snapshots")) }

    private func access() throws -> DatabaseQueue {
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
        try access().write { db in
            var state = try FoundationDatabase.read(db)
            guard state.revision == revision else { throw StoreFailure.stale }
            try state.apply(change)
            try FoundationDatabase.save(state, in: db)
            return try FoundationDatabase.read(db)
        }
    }

    func export() throws -> Data {
        try FoundationArchive.encode(open())
    }

    func preview(_ data: Data) throws -> FoundationState {
        try FoundationArchive.decode(data)
    }

    func restore(_ data: Data, revision: Int) throws -> FoundationState {
        let replacement = try FoundationArchive.decode(data)
        let snapshots = files
        return try access().write { db in
            let original = try FoundationDatabase.read(db)
            guard original.revision == revision else { throw StoreFailure.stale }
            var next = replacement
            next.revision = original.revision
            if next == original { return original }
            try snapshots.protect(original)
            next.revision += 1
            try FoundationDatabase.save(next, in: db, replacing: true)
            let saved = try FoundationDatabase.read(db)
            guard saved == next else { throw StoreFailure.damaged }
            return saved
        }
    }
}
