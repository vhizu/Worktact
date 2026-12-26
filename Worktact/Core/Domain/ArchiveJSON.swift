import Foundation

/// Native backups use closed, versioned records. JSONDecoder alone accepts
/// repeated properties and discards fields it does not know. Reject either
/// before an import can replace local state. Do not compare serialized bytes:
/// the order of sets, dictionaries and object members can vary.
enum ArchiveJSON {
    static func decode<T: Codable>(_ type: T.Type, from data: Data) throws -> T {
        let source = try inspect(data)
        let result = try JSONDecoder().decode(type, from: data)
        let encoded = try JSONEncoder().encode(result)
        guard try inspect(encoded) == source else { throw StoreFailure.damaged }
        return result
    }

    private struct Shape: Equatable {
        var keys = [String: Int]()
        var arrays = 0
        var separators = 0
    }

    /// Inspect only the structure and property names. Foundation handles the
    /// JSON grammar and values. No strings from a record are sent to diagnostics.
    private static func inspect(_ data: Data) throws -> Shape {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) throws -> Shape in
            var result = Shape()
            var objects: [Set<String>] = []
            var start: Int?
            var quoted = false
            var escaped = false
            var lastEnd = 0
            var depth = 0
            for i in bytes.indices {
                let byte = bytes[i]
                guard byte != 0 else { throw StoreFailure.damaged }
                if quoted {
                    if escaped { escaped = false }
                    else if byte == 92 { escaped = true }
                    else if byte == 34 { quoted = false; lastEnd = i }
                    continue
                }
                switch byte {
                case 34: quoted = true; start = i
                case 123:
                    depth += 1
                    objects.append([])
                case 125:
                    depth -= 1
                    guard objects.popLast() != nil else { throw StoreFailure.damaged }
                case 91: depth += 1; result.arrays += 1
                case 93: depth -= 1
                case 44: result.separators += 1
                case 58:
                    guard let index = objects.indices.last, let left = start, left < lastEnd else {
                        throw StoreFailure.damaged
                    }
                    let raw = bytes[(left + 1)..<lastEnd]
                    let key: String
                    if raw.contains(92) {
                        key = try JSONDecoder().decode(String.self, from: Data(bytes[left...lastEnd]))
                    } else {
                        key = String(decoding: raw, as: UTF8.self)
                    }
                    guard objects[index].insert(key).inserted else { throw StoreFailure.damaged }
                    result.keys[key, default: 0] += 1
                    start = nil
                default: break
                }
                guard (0...128).contains(depth) else { throw StoreFailure.damaged }
            }
            guard !quoted, depth == 0, objects.isEmpty else { throw StoreFailure.damaged }
            return result
        }
    }
}
