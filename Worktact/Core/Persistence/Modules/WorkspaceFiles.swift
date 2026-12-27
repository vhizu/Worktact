import CryptoKit
import Foundation
import GRDB

/// Private random filenames belong to one database directory. A marker
/// outlives a crash between a file operation and SQLite commit. Only the
/// single serialized owner may reconcile markers, outside write transactions.
struct WorkspaceFiles: Sendable {
    let directory: URL

    private func image(_ key: UUID) -> URL { directory.appending(path: key.uuidString + ".jpg") }
    private func marker(_ key: UUID) -> URL { directory.appending(path: key.uuidString + ".pending") }

    private func prepare() throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        }
        let info = try directory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink != true else { throw StoreFailure.damaged }
    }

    func stage(_ jpeg: Data) throws -> (key: UUID, digest: Data) {
        guard (1...4 * 1024 * 1024).contains(jpeg.count) else { throw StoreFailure.invalid }
        try prepare()
        let key = UUID()
        guard !FileManager.default.fileExists(atPath: image(key).path) else { throw StoreFailure.damaged }
        let digest = Data(SHA256.hash(data: jpeg))
        try Data().write(to: marker(key), options: [.withoutOverwriting, .completeFileProtection])
        try jpeg.write(to: image(key), options: [.withoutOverwriting, .completeFileProtection])
        _ = try read(key, bytes: jpeg.count, digest: digest)
        return (key, digest)
    }

    func read(_ key: UUID, bytes: Int, digest: Data) throws -> Data {
        guard (1...4 * 1024 * 1024).contains(bytes), digest.count == SHA256.Digest.byteCount else {
            throw StoreFailure.damaged
        }
        let url = image(key)
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, info.fileSize == bytes else {
            throw StoreFailure.damaged
        }
        let data = try Data(contentsOf: url)
        guard data.count == bytes, Data(SHA256.hash(data: data)) == digest else { throw StoreFailure.damaged }
        return data
    }

    /// Called after writing the protective snapshot but before an explicit
    /// full replacement. On rollback the original rows protect their files.
    func markReplacement(in db: Database) throws {
        let rows = try Row.fetchAll(db, sql: "SELECT fileID FROM workspacePhoto")
        guard !rows.isEmpty else { return }
        try prepare()
        let contents = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        for row in rows {
            try Task.checkCancellation()
            let key: UUID = try row.decode(forColumn: "fileID")
            if !FileManager.default.fileExists(atPath: marker(key).path) {
                try Data().write(to: marker(key), options: [.withoutOverwriting, .completeFileProtection])
            } else if !contents.contains(marker(key).lastPathComponent) {
                throw StoreFailure.damaged
            }
            guard try validMarker(marker(key)) else { throw StoreFailure.damaged }
        }
    }

    private func validMarker(_ url: URL) throws -> Bool {
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        return info.isRegularFile == true && info.isSymbolicLink != true && info.fileSize == 0
    }

    func reconcile(in db: Database) throws {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return }
        try prepare()
        for filename in try manager.contentsOfDirectory(atPath: directory.path) where filename.hasSuffix(".pending") {
            guard let key = UUID(uuidString: String(filename.dropLast(8))),
                  marker(key).lastPathComponent == filename else { continue }
            let mark = marker(key)
            guard try validMarker(mark) else { continue }
            let retained = try Int.fetchOne(db, sql: "SELECT 1 FROM workspacePhoto WHERE fileID=?", arguments: [key])
            let file = image(key)
            if retained == nil && manager.fileExists(atPath: file.path) {
                let imageInfo = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard imageInfo.isRegularFile == true, imageInfo.isSymbolicLink != true else { continue }
                try manager.removeItem(at: file)
            }
            try manager.removeItem(at: mark)
        }
    }
}
