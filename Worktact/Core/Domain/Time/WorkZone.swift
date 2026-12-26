import Foundation

extension TimeZone {
    /// Foundation may silently carry minute 99 into the next hour.
    /// Check explicit offsets before accepting the source identifier for export.
    static func supportsWorkIdentifier(_ identifier: String) -> Bool {
        guard !identifier.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return false }
        let prefix = identifier.prefix(4).uppercased()
        guard ["UTC+", "UTC-", "GMT+", "GMT-"].contains(prefix) else {
            return !identifier.contains(":") && TimeZone(identifier: identifier) != nil
        }
        let offset = identifier.dropFirst(4)
        guard (1...5).contains(offset.utf8.count) else { return false }
        let parts = offset.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.allSatisfy({ $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return false }
        let hours: Substring
        let minutes: Substring
        if parts.count == 2, parts[1].count == 2 {
            hours = parts[0]
            minutes = parts[1]
        } else if parts.count == 1 {
            hours = offset.count <= 2 ? offset : offset.dropLast(2)
            minutes = offset.count <= 2 ? "00" : offset.suffix(2)
        } else { return false }
        guard (1...2).contains(hours.count), let h = Int(hours), let m = Int(minutes), m < 60,
              h * 60 + m <= 18 * 60, let zone = TimeZone(identifier: identifier) else { return false }
        let seconds = (h * 60 + m) * (prefix.last == "-" ? -60 : 60)
        return zone.secondsFromGMT(for: Date(timeIntervalSince1970: 0)) == seconds
    }
}
