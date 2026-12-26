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
        guard result.count <= maximumBytes else { throw StoreFailure.invalid }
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

    func protect(_ state: FoundationState) throws {
        let data = try FoundationArchive.encode(state)
        let target = directory.appending(path: "BeforeRestore-\(UUID().uuidString).worktact")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: target, options: [.atomic, .completeFileProtection])
        guard try Data(contentsOf: target) == data else { throw StoreFailure.damaged }
    }

    func load(_ url: URL) throws -> Data {
        let granted = url.startAccessingSecurityScopedResource()
        defer { if granted { url.stopAccessingSecurityScopedResource() } }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let data = try handle.read(upToCount: FoundationArchive.maximumBytes + 1),
              data.count <= FoundationArchive.maximumBytes else { throw StoreFailure.invalid }
        return data
    }
}
