import CryptoKit
import Foundation

enum FoundationArchive {
    static let maximumBytes = 16 * 1024 * 1024
    private struct Envelope: Codable {
        let format: String
        let version: Int
        let schema: Int
        let digest: Data
        let payload: Data
    }

    static func encode(_ state: FoundationState) throws -> Data {
        try state.validate()
        let payload = try JSONEncoder().encode(state)
        let box = Envelope(format: "Worktact", version: 1, schema: 1,
                           digest: Data(SHA256.hash(data: payload)), payload: payload)
        let result = try JSONEncoder().encode(box)
        guard result.count <= maximumBytes else { throw StoreFailure.tooLarge }
        return result
    }

    static func decode(_ data: Data) throws -> FoundationState {
        guard data.count <= maximumBytes else { throw StoreFailure.invalid }
        let box = try ArchiveJSON.decode(Envelope.self, from: data)
        guard box.format == "Worktact", box.version == 1, box.schema == 1 else { throw StoreFailure.unsupported }
        guard Data(SHA256.hash(data: box.payload)) == box.digest else { throw StoreFailure.damaged }
        let state = try ArchiveJSON.decode(FoundationState.self, from: box.payload)
        try state.validate()
        return state
    }
}

struct SnapshotFiles: Sendable {
    let directory: URL
    private let readBack: @Sendable (URL) throws -> Data

    init(directory: URL, readBack: @escaping @Sendable (URL) throws -> Data = {
        try Data(contentsOf: $0, options: .alwaysMapped)
    }) {
        self.directory = directory
        self.readBack = readBack
    }

    private func url(_ kind: LocalSnapshot.Kind, _ id: UUID) -> URL {
        directory.appending(path: "\(kind.rawValue)-\(id.uuidString).worktact")
    }

    func list() throws -> [LocalSnapshot] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return [] }
        let keys: Set<URLResourceKey> = [.creationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        let urls = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys))
        return try urls.compactMap { path -> LocalSnapshot? in
            let name = path.deletingPathExtension().lastPathComponent
            let parts = name.split(separator: "-", maxSplits: 1)
            guard parts.count == 2, let kind = LocalSnapshot.Kind(rawValue: String(parts[0])),
                  let id = UUID(uuidString: String(parts[1])),
                  path.lastPathComponent == url(kind, id).lastPathComponent else { return nil }
            let values = try path.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                  let created = values.creationDate else { return nil }
            return LocalSnapshot(id: id, kind: kind, created: created)
        }.sorted { $0.created > $1.created }
    }

    func read(_ snapshot: LocalSnapshot) throws -> Data {
        guard try list().contains(snapshot) else { throw StoreFailure.invalid }
        return try Self.load(url(snapshot.kind, snapshot.id))
    }

    func rotate(_ state: FoundationState, now: Date) throws {
        try rotate(revision: state.revision, now: now) { try FoundationArchive.encode(state) }
    }

    func rotate(revision: Int, now: Date,
                validateForCleanup: (Data) throws -> Void = { _ = try FoundationArchive.decode($0) },
                snapshot: () throws -> Data) throws {
        guard revision > 0 else { return }
        let history = try list()
        let expired: [LocalSnapshot]
        if let afterWrite = try Self.rotation(among: history, at: now) {
            try protect(snapshot(), kind: .automatic)
            expired = afterWrite
        } else {
            // The last write may have succeeded while pruning failed. Retry
            // without writing again, but first verify the newest retained copy.
            let automatic = history.filter { $0.kind == .automatic }
            guard automatic.count > 7 else { return }
            let prior = Self.ordered(automatic, at: now)
            try validateForCleanup(read(prior[0]))
            expired = Array(prior.dropFirst(7))
        }
        for item in expired {
            try FileManager.default.removeItem(at: url(item.kind, item.id))
        }
    }

    /// nil means no write is due. Only delete the returned files after a
    /// verified write. A future timestamp must not suppress backups for months.
    static func rotation(among copies: [LocalSnapshot], at now: Date) throws -> [LocalSnapshot]? {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw StoreFailure.invalid }
        let automatic = copies.filter { $0.kind == .automatic }
        guard automatic.allSatisfy({ $0.created.timeIntervalSinceReferenceDate.isFinite })
        else { throw StoreFailure.invalid }

        // Allow up to one minute of clock skew around the last completed write.
        let latest = now.addingTimeInterval(60)
        guard !automatic.contains(where: {
            $0.created <= latest && now.timeIntervalSince($0.created) < 24 * 60 * 60
        }) else { return nil }

        // Fill the six prior slots with the newest plausible dates first.
        // Use a stable order for equal creation timestamps.
        return Array(ordered(automatic, at: now).dropFirst(6))
    }

    private static func ordered(_ automatic: [LocalSnapshot], at now: Date) -> [LocalSnapshot] {
        let latest = now.addingTimeInterval(60)
        return automatic.sorted { left, right in
            let l = left.created <= latest
            let r = right.created <= latest
            if l != r { return l }
            if left.created != right.created { return left.created > right.created }
            return left.id.uuidString < right.id.uuidString
        }
    }

    func protect(_ state: FoundationState, kind: LocalSnapshot.Kind = .safety) throws {
        try protect(FoundationArchive.encode(state), kind: kind)
    }

    func protect(_ data: Data, kind: LocalSnapshot.Kind = .safety) throws {
        let manager = FileManager.default
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        // Only a verified file may become visible to list() or delay rotation.
        // Keep the protected staging file on the same volume for the rename.
        let id = UUID()
        let pending = directory.appending(path: ".\(id.uuidString).pending")
        try data.write(to: pending, options: [.atomic, .completeFileProtection])
        do {
            guard try readBack(pending) == data else { throw StoreFailure.damaged }
            try manager.moveItem(at: pending, to: url(kind, id))
        } catch {
            try? manager.removeItem(at: pending)
            throw error
        }
    }

    static func load(_ url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try ArchiveBuffer.copy(handle)
    }
}
