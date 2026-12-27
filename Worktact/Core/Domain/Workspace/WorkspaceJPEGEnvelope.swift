import Foundation

/// The stored format is narrower than the set of inputs accepted by ImageIO.
/// One RGB-derived baseline scan, with no application segments, comments or trailer.
/// ImageIO still has to fully decode the result before it is trusted.
enum WorkspaceJPEGEnvelope {
    static let limit = 4 * 1_024 * 1_024
    static let side = 2_048

    enum Failure: Error {
        case invalid, oversized
    }

    /// Used only on a new encoding of a clean pixel buffer, never on a source image.
    static func removingEncoderTags(_ encoded: Data) throws -> Data {
        guard encoded.count <= limit else { throw Failure.oversized }
        return try encoded.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            return try reader.inspect(strip: true)
        }
    }

    static func check(_ data: Data) throws {
        guard data.count <= limit else { throw Failure.oversized }
        try data.withUnsafeBytes { bytes in
            var reader = Reader(bytes: bytes)
            _ = try reader.inspect(strip: false)
        }
    }

    private struct Reader {
        let bytes: UnsafeRawBufferPointer
        var cursor = 2

        mutating func inspect(strip: Bool) throws -> Data {
            guard bytes.count > 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { throw Failure.invalid }
            var result = Data()
            if strip { result.append(contentsOf: [0xff, 0xd8]) }
            var frame = false
            var quantization = false
            var huffman = false
            var restart = false
            while cursor + 4 <= bytes.count {
                let start = cursor
                guard bytes[cursor] == 0xff else { throw Failure.invalid }
                let code = bytes[cursor + 1]
                let length = word(cursor + 2)
                let end = cursor + 2 + length
                guard length >= 2, end <= bytes.count else { throw Failure.invalid }
                cursor += 4
                switch code {
                case 0xe0...0xef, 0xfe:
                    guard strip else { throw Failure.invalid }
                    cursor = end
                    continue
                case 0xc0:
                    guard !frame, length == 17, bytes[cursor] == 8, bytes[cursor + 5] == 3,
                          (1...side).contains(word(cursor + 1)), (1...side).contains(word(cursor + 3))
                    else { throw Failure.invalid }
                    frame = true
                case 0xdb:
                    guard length >= 67 else { throw Failure.invalid }
                    quantization = true
                case 0xc4:
                    guard length >= 20 else { throw Failure.invalid }
                    huffman = true
                case 0xdd:
                    guard !restart, length == 4, word(cursor) > 0 else { throw Failure.invalid }
                    restart = true
                case 0xda:
                    guard frame, quantization, huffman, length == 12, bytes[cursor] == 3,
                          bytes[end - 3] == 0, bytes[end - 2] == 63, bytes[end - 1] == 0
                    else { throw Failure.invalid }
                    cursor = end
                    try inspectScan(restart: restart)
                    if strip { result.append(contentsOf: bytes[start...]) }
                    return result
                default:
                    throw Failure.invalid
                }
                if strip { result.append(contentsOf: bytes[start..<end]) }
                cursor = end
            }
            throw Failure.invalid
        }

        /// A literal FF byte in compressed data is followed by 00. Only restart
        /// markers and one terminal EOI may otherwise interrupt this single scan.
        mutating func inspectScan(restart: Bool) throws {
            let start = cursor
            var next: UInt8 = 0xd0
            while cursor + 1 < bytes.count {
                if bytes[cursor] != 0xff {
                    cursor += 1
                    continue
                }
                let code = bytes[cursor + 1]
                if code == 0xd9, cursor > start, cursor + 2 == bytes.count { return }
                if restart, code == next {
                    next = code == 0xd7 ? 0xd0 : code + 1
                } else if code != 0x00 {
                    throw Failure.invalid
                }
                cursor += 2
            }
            throw Failure.invalid
        }

        func word(_ offset: Int) -> Int {
            Int(bytes[offset]) << 8 | Int(bytes[offset + 1])
        }
    }
}
