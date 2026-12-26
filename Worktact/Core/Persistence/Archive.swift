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
        let box = try JSONDecoder().decode(Envelope.self, from: data)
        guard box.format == "Worktact", box.version == 1, box.schema == 1 else { throw StoreFailure.unsupported }
        guard Data(SHA256.hash(data: box.payload)) == box.digest else { throw StoreFailure.damaged }
        let state = try JSONDecoder().decode(FoundationState.self, from: box.payload)
        try state.validate()
        return state
    }
}

struct SnapshotFiles: Sendable {
    let directory: URL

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

    func rotate(revision: Int, now: Date, snapshot: () throws -> Data) throws {
        guard revision > 0 else { return }
        let autos = try list().filter { $0.kind == .automatic }
        if let last = autos.first, now.timeIntervalSince(last.created) < 24 * 60 * 60 {
            return
        }
        try protect(snapshot(), kind: .automatic)
        for item in autos.dropFirst(6) {
            try FileManager.default.removeItem(at: url(item.kind, item.id))
        }
    }

    func protect(_ state: FoundationState, kind: LocalSnapshot.Kind = .safety) throws {
        try protect(FoundationArchive.encode(state), kind: kind)
    }

    func protect(_ data: Data, kind: LocalSnapshot.Kind = .safety) throws {
        let target = url(kind, UUID())
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: target, options: [.atomic, .completeFileProtection])
        guard try Data(contentsOf: target, options: .alwaysMapped) == data else { throw StoreFailure.damaged }
    }

    static func load(_ url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try ArchiveBuffer.copy(handle)
    }
}
