import Foundation

/// Pure, append-only decisions for one profile. The application must preview
/// any correction and store the accepted event and affected accruals together.
struct PayTimeline: Equatable, Sendable, Codable {
    enum Issue: Error, Equatable {
        case duplicate, invalidTime, unknownVersion, historyNeedsReview, missingNight, invalidLabel
    }

    struct Version: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let effective: Date
        let rules: PayRules
        let zone: String
        let night: NightBand?
        let specialDays: Set<LocalDay>
        let labels: [Label]

        struct Label: Codable, Equatable, Sendable {
            let component: UUID
            let text: String
        }

        fileprivate func validate() throws {
            _ = try PayCalculator(rules)
            guard TimeZone.supportsWorkIdentifier(zone), let tz = TimeZone(identifier: zone),
                  WorkCalendar(timeZone: tz).localDay(containing: effective) != nil else { throw Issue.invalidTime }
            if let night, night.start == night.end { throw Issue.invalidTime }
            let clock = WorkCalendar(timeZone: tz)
            for date in specialDays { _ = try clock.dayInterval(on: date) }
            for item in rules.additions {
                if case .premium(let marks, _) = item.formula, marks.contains(.night), night == nil {
                    throw Issue.missingNight
                }
            }
            let components = rules.bases.map(\.id) + rules.additions.map(\.id) + rules.deductions.map(\.id)
            guard labels.count == components.count, Set(labels.map(\.component)) == Set(components),
                  labels.allSatisfy({ $0.text.hasPayLabel }) else { throw Issue.invalidLabel }
        }
    }

    struct Change: Identifiable, Equatable, Sendable, Codable {
        let id: UUID
        let recorded: Date
        let retiring: UUID?
        let replacement: Version?
        /// Nonempty only after explicit confirmation of a retroactive change.
        let historicalReason: String?
    }

    struct Slice: Equatable, Sendable {
        let interval: WorkInterval
        /// Nil denotes an uncovered range, never a zero rate.
        let version: Version?
    }

    let profile: UUID
    private(set) var history: [Change] = []
    private(set) var active: [Version] = []
    private var seen: Set<UUID> = []

    init(profile: UUID) { self.profile = profile }

    private enum CodingKeys: String, CodingKey { case profile, history }

    init(from decoder: Decoder) throws {
        let input = try decoder.container(keyedBy: CodingKeys.self)
        self.init(profile: try input.decode(UUID.self, forKey: .profile))
        for event in try input.decode([Change].self, forKey: .history) {
            guard try apply(event) else { throw Issue.duplicate }
        }
    }

    /// An exact retry is harmless. A reused identity with different contents
    /// or a duplicate in a stored audit stream signals inconsistent data.
    @discardableResult
    mutating func apply(_ event: Change) throws -> Bool {
        if seen.contains(event.id) {
            guard history.contains(event) else { throw Issue.duplicate }
            return false
        }
        guard event.recorded.timeIntervalSinceReferenceDate.isFinite,
              WorkCalendar(timeZone: .gmt).localDay(containing: event.recorded) != nil,
              history.last.map({ $0.recorded <= event.recorded }) ?? true else { throw Issue.invalidTime }
        guard event.retiring != nil || event.replacement != nil else { throw Issue.unknownVersion }
        var list = active
        var historical = false
        if let target = event.retiring {
            guard let index = list.firstIndex(where: { $0.id == target }) else { throw Issue.unknownVersion }
            historical = list.remove(at: index).effective <= event.recorded
        }
        if let version = event.replacement {
            guard version.id != event.id, !seen.contains(version.id),
                  !list.contains(where: { $0.effective == version.effective }) else { throw Issue.duplicate }
            try version.validate()
            historical = historical || version.effective < event.recorded
            list.insert(version, at: list.firstIndex(where: { $0.effective > version.effective }) ?? list.endIndex)
        }
        if historical && event.historicalReason?.hasPayLabel != true { throw Issue.historyNeedsReview }
        if let reason = event.historicalReason, !reason.hasPayLabel { throw Issue.invalidLabel }
        active = list
        seen.insert(event.id)
        if let version = event.replacement { seen.insert(version.id) }
        history.append(event)
        return true
    }

    func slices(in range: WorkInterval) -> [Slice] {
        var cursor = range.start
        var current: Version?
        var result: [Slice] = []
        for version in active {
            if version.effective >= range.end { break }
            if let interval = WorkInterval(start: cursor, end: version.effective) {
                result.append(Slice(interval: interval, version: current))
                cursor = version.effective
            }
            current = version
        }
        if let interval = WorkInterval(start: cursor, end: range.end) {
            result.append(Slice(interval: interval, version: current))
        }
        return result
    }
}
