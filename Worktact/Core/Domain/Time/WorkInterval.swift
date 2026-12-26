import Foundation

/// Nonempty absolute interval [start, end). Adjacent shifts share no elapsed time.
struct WorkInterval: Hashable, Codable, Sendable {
    let start: Date
    let end: Date

    init?(start: Date, end: Date) {
        guard start < end, end.timeIntervalSince(start).isFinite else { return nil }
        self.start = start
        self.end = end
    }

    var seconds: TimeInterval { end.timeIntervalSince(start) }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let interval = try Self(start: c.decode(Date.self, forKey: .start),
                                      end: c.decode(Date.self, forKey: .end))
        else { throw DecodingError.dataCorruptedError(forKey: .end, in: c, debugDescription: "Invalid interval") }
        self = interval
    }

    func contains(_ instant: Date) -> Bool {
        start <= instant && instant < end
    }

    func overlaps(_ other: Self) -> Bool {
        start < other.end && other.start < end
    }

    func intersection(_ other: Self) -> Self? {
        Self(start: max(start, other.start), end: min(end, other.end))
    }

    /// Returns zero, one or two nonempty fragments in chronological order.
    func subtracting(_ other: Self) -> [Self] {
        guard let cut = intersection(other) else { return [self] }
        return [
            Self(start: start, end: cut.start),
            Self(start: cut.end, end: end)
        ].compactMap { $0 }
    }
}
