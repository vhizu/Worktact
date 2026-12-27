import Foundation

/// The profile is inactive on [start, end). A nil start is possible only
/// for the first gap of a profile already archived by a previous release.
struct ProfileArchiveGap: Codable, Equatable, Sendable {
    let start: Date?
    let end: Date?

    static func validate(_ gaps: [Self], archived: Bool) throws {
        guard !gaps.isEmpty, (gaps.last?.end == nil) == archived else { throw StoreFailure.invalid }
        let clock = WorkCalendar(timeZone: .gmt)
        var previous: Date?
        for (index, gap) in gaps.enumerated() {
            try Task.checkCancellation()
            for date in [gap.start, gap.end].compactMap({ $0 }) {
                guard date.timeIntervalSinceReferenceDate.isFinite,
                      clock.localDay(containing: date) != nil else { throw StoreFailure.invalid }
            }
            if index > 0 {
                guard let previous, let start = gap.start, previous <= start else { throw StoreFailure.invalid }
            }
            if let start = gap.start, let end = gap.end, end < start { throw StoreFailure.invalid }
            previous = gap.end
        }
    }
}

extension FoundationState {
    /// Missing history is distinct from a known archive at the read time.
    mutating func recordArchive(_ id: UUID, archived: Bool, at now: Date) throws {
        var rows = archiveGaps?[id] ?? []
        if archived {
            rows.append(ProfileArchiveGap(start: now, end: nil))
        } else {
            let previous = rows.popLast()
            rows.append(ProfileArchiveGap(start: previous?.start, end: now))
        }
        try ProfileArchiveGap.validate(rows, archived: archived)
        if archiveGaps == nil { archiveGaps = [:] }
        archiveGaps?[id] = rows
    }

    func validateArchives() throws {
        guard let archiveGaps else { return }
        guard !archiveGaps.isEmpty else { throw StoreFailure.invalid }
        let owners = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        for (id, gaps) in archiveGaps {
            guard let profile = owners[id], let first = gaps.first,
                  first.start != nil || first.end != nil else { throw StoreFailure.invalid }
            try ProfileArchiveGap.validate(gaps, archived: profile.archived)
            let transitions = gaps.count * 2 - (first.start == nil ? 1 : 0) - (profile.archived ? 1 : 0)
            guard transitions < profile.revision else { throw StoreFailure.invalid }
        }
    }
}

/// Derived plan availability. Explicit attendance and postings are never
/// passed through this filter, including corrections entered after reopening.
struct ProfileAvailability: Sendable {
    private let gaps: [ProfileArchiveGap]

    init() { gaps = [] }

    init(archived: Bool, gaps: [ProfileArchiveGap]) throws {
        if !gaps.isEmpty { try ProfileArchiveGap.validate(gaps, archived: archived) }
        self.gaps = archived && gaps.isEmpty ? [.init(start: nil, end: nil)] : gaps
    }

    func incomplete(in period: WorkInterval) -> Bool {
        guard let first = gaps.first, first.start == nil else { return false }
        return first.end.map { period.start < $0 } ?? true
    }

    /// A beginning credit belongs to the instant itself. An ending credit
    /// belongs to the period approaching its exclusive end from the left.
    /// No arbitrary second, tick or date rounding is involved.
    func active(at date: Date, fromLeft: Bool) -> Bool? {
        for gap in gaps {
            if let start = gap.start, fromLeft ? start >= date : start > date { break }
            if let end = gap.end, fromLeft ? end < date : end <= date { continue }
            return gap.start == nil ? nil : false
        }
        return true
    }

    func portions(of span: WorkInterval) -> [WorkInterval] {
        var lower = 0, upper = gaps.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if let end = gaps[middle].end, end <= span.start { lower = middle + 1 }
            else { upper = middle }
        }
        var result = [WorkInterval]()
        var cursor = span.start
        for gap in gaps.dropFirst(lower) {
            let start = gap.start ?? span.start
            if start >= span.end { break }
            if let from = gap.start, from == gap.end { continue }
            if let active = WorkInterval(start: cursor, end: start) { result.append(active) }
            guard let end = gap.end, end < span.end else { return result }
            cursor = max(cursor, end)
        }
        if let tail = WorkInterval(start: cursor, end: span.end) { result.append(tail) }
        return result
    }
}
