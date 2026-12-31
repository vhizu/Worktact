import CryptoKit
import Foundation

/// Snapshot the input to an app-controlled inode before parsing. Changes at
/// the document provider cannot alter the bytes between preview and restore.
enum ArchiveBuffer {
    static let maximumBytes = ArchiveFrames.fileLimit

    static func build(_ write: (FileHandle) throws -> Void) throws -> Data {
        let directory = try TemporaryFiles.shared.create(.archive)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "Archive")
        try Data().write(to: path, options: [.withoutOverwriting, .completeFileProtection])
        let handle = try FileHandle(forWritingTo: path)
        do {
            try write(handle)
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }
        // iOS retains the mapping after unlink, with no path for subsequent writes.
        return try Data(contentsOf: path, options: .alwaysMapped)
    }

    static func copy(_ source: FileHandle) throws -> Data {
        try build { handle in
            var total = 0
            while let bytes = try source.read(upToCount: 1024 * 1024), !bytes.isEmpty {
                try Task.checkCancellation()
                total += bytes.count
                guard total <= maximumBytes else { throw StoreFailure.tooLarge }
                try handle.write(contentsOf: bytes)
            }
            guard total > 0 else { throw StoreFailure.invalid }
        }
    }
}

struct WorkArchive: Sendable {
    let state: FoundationState
    private var rows: ArchiveFrames?

    init(data: Data) throws {
        guard data.count <= ArchiveBuffer.maximumBytes else { throw StoreFailure.tooLarge }
        guard data.starts(with: ArchiveFrames.marker) || data.starts(with: ArchiveFrames.extended) else {
            state = try FoundationArchive.decode(data)
            rows = nil
            return
        }
        let body = data.dropLast(SHA256.Digest.byteCount)
        guard Data(SHA256.hash(data: body)) == data.suffix(SHA256.Digest.byteCount) else {
            throw StoreFailure.damaged
        }
        var reader = try ArchiveFrames(body: body)
        guard let first = try reader.next() else { throw StoreFailure.damaged }
        state = try FoundationArchive.decode(first)
        rows = reader
    }

    mutating func next() throws -> TrackingRecord? {
        try Task.checkCancellation()
        guard let data = try rows?.next() else { return nil }
        let record = try ArchiveJSON.decode(TrackingRecord.self, from: data)
        if case .module = record, rows?.includesModules != true { throw StoreFailure.unsupported }
        return record
    }

    static func encode(_ state: FoundationState, modules: Bool = false,
                       records: ((TrackingRecord) throws -> Void) throws -> Void) throws -> Data {
        let base = try FoundationArchive.encode(state)
        var empty = true
        let result = try ArchiveBuffer.build { handle in
            var hash = SHA256()
            var size = SHA256.Digest.byteCount
            func append(_ bytes: Data) throws {
                size += bytes.count
                guard size <= ArchiveBuffer.maximumBytes else { throw StoreFailure.tooLarge }
                hash.update(data: bytes)
                try handle.write(contentsOf: bytes)
            }
            func frame(_ data: Data) throws {
                try append(ArchiveFrames.prefix(for: data))
                try append(data)
            }
            try append(modules ? ArchiveFrames.extended : ArchiveFrames.marker)
            try frame(base)
            let encoder = JSONEncoder()
            try records { record in
                try Task.checkCancellation()
                if case .module = record, !modules { throw StoreFailure.unsupported }
                try frame(encoder.encode(record))
                empty = false
            }
            try handle.write(contentsOf: Data(hash.finalize()))
        }
        return empty ? base : result
    }
}
