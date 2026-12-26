import Foundation

struct BreakKind: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var name: String
    var paid: Bool
    var countsTowardLimit: Bool
    var targetSeconds: Int?
    var warningBeforeTarget: Int?

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              targetSeconds.map({ $0 >= 0 }) ?? true else { throw RestError.invalidRule }
        if let warning = warningBeforeTarget {
            guard let targetSeconds, (0...targetSeconds).contains(warning) else { throw RestError.invalidRule }
        }
    }
}

/// A value snapshot for a single shift. Changing a profile does not edit it.
struct BreakPolicy: Codable, Equatable, Sendable {
    var kinds: [BreakKind]
    var defaultKind: UUID?
    var limitSeconds: Int?
    var warningBeforeLimit: Int?

    func validate() throws {
        let ids = Set(kinds.map(\.id))
        guard ids.count == kinds.count, defaultKind.map(ids.contains) ?? true,
              limitSeconds.map({ $0 >= 0 }) ?? true else { throw RestError.invalidRule }
        if let warning = warningBeforeLimit {
            guard let limitSeconds, (0...limitSeconds).contains(warning) else { throw RestError.invalidRule }
        }
        try kinds.forEach { try $0.validate() }
    }
}

enum RestError: Error, Equatable {
    case invalidRule, unknownKind, shiftClosed, outsideShift, invalidTime
    case overlap, duplicate, alreadyActive, unknownSession, notActive
}
