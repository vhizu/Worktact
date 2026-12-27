import Foundation

/// Framing of the checksummed body only. The file adapter verifies the
/// transport digest before giving these bytes to a decoder. The first frame
/// is the independent Worktact foundation archive, followed by typed records.
struct ArchiveFrames: Sendable {
    static let marker = Data("Worktact\nformat=2\nschema=2\n".utf8)
    static let extended = Data("Worktact\nformat=3\nschema=4\n".utf8)
    let includesModules: Bool
    static let frameLimit = 16 * 1024 * 1024
    static let fileLimit = 2 * 1024 * 1024 * 1024
    private let bytes: Data
    private var cursor: Data.Index

    init(body: Data) throws {
        includesModules = body.starts(with: Self.extended)
        let header = includesModules ? Self.extended : Self.marker
        guard body.starts(with: header), body.count > header.count else { throw StoreFailure.invalid }
        bytes = body
        cursor = body.startIndex + header.count
    }

    static func prefix(for payload: Data) throws -> Data {
        guard !payload.isEmpty else { throw StoreFailure.invalid }
        guard payload.count <= frameLimit else { throw StoreFailure.tooLarge }
        var length = UInt32(payload.count).bigEndian
        return withUnsafeBytes(of: &length) { Data($0) }
    }

    mutating func next() throws -> Data? {
        if cursor == bytes.endIndex { return nil }
        guard bytes.endIndex - cursor >= 4 else { throw StoreFailure.damaged }
        let size = bytes[cursor..<(cursor + 4)].reduce(0) { ($0 << 8) | Int($1) }
        let offset = cursor + 4
        guard (1...Self.frameLimit).contains(size), bytes.endIndex - offset >= size else {
            throw StoreFailure.damaged
        }
        cursor = offset + size
        return bytes[offset..<cursor]
    }
}
