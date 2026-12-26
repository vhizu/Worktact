import Foundation

/// Paging is by absolute start instant, independent of DST. Each query still
/// resolves its civil schedule in the profile's time zone. Only explicit
/// selections survive navigation. A new time range starts a fresh review.
struct HistorySelection: Equatable, Sendable {
    static let pageLength: TimeInterval = 28 * 86400
    let range: WorkInterval
    private struct Pick: Equatable, Sendable {
        let starts: WorkInterval
        let item: PlannedPeriod
        let choice: HistoryPreview.Choice
    }
    private var picks: [OccurrenceKey: Pick] = [:]

    init(range: WorkInterval) { self.range = range }

    func page(from date: Date) -> WorkInterval? {
        guard range.contains(date) else { return nil }
        return WorkInterval(start: date, end: min(date.addingTimeInterval(Self.pageLength), range.end))
    }

    func previous(before date: Date) -> WorkInterval? {
        guard date > range.start, date <= range.end else { return nil }
        return WorkInterval(start: max(date.addingTimeInterval(-Self.pageLength), range.start), end: date)
    }

    var count: Int { picks.count }
    var seconds: TimeInterval {
        picks.values.reduce(0) { sum, pick in
            switch pick.choice {
            case .asPlanned: sum + pick.item.span.seconds
            case .adjusted(let span): sum + span.seconds
            }
        }
    }
    subscript(_ id: OccurrenceKey) -> HistoryPreview.Choice? { picks[id]?.choice }

    mutating func set(_ choice: HistoryPreview.Choice?, for row: PlannedPeriod, on preview: HistoryPreview) {
        guard preview.candidates.contains(row), preview.profile == row.id.profile,
              preview.starts.contains(row.span.start) else { return }
        picks[row.id] = choice.map { Pick(starts: preview.starts, item: row, choice: $0) }
    }

    struct Page: Sendable {
        let preview: HistoryPreview
        let choices: [OccurrenceKey: HistoryPreview.Choice]
    }

    func pages(for profile: UUID, now: Date) throws -> [Page] {
        guard range.end <= now else { throw TrackingError.invalidWindow }
        let groups = Dictionary(grouping: picks.values, by: \.starts)
        let windows = groups.keys.sorted { $0.start < $1.start }
        var prior = range.start
        return try windows.map { span in
            guard span.start >= prior, span.end <= range.end, span.seconds <= Self.pageLength,
                  let rows = groups[span], rows.allSatisfy({ $0.item.id.profile == profile })
            else { throw TrackingError.outdatedPreview }
            prior = span.end
            let ordered = rows.map(\.item).sorted {
                if $0.span.start == $1.span.start { return $0.id.storageKey < $1.id.storageKey }
                return $0.span.start < $1.span.start
            }
            let preview = HistoryPreview(profile: profile, starts: span, candidates: ordered, warnings: [])
            return Page(preview: preview, choices: Dictionary(uniqueKeysWithValues: rows.map { ($0.item.id,$0.choice) }))
        }
    }
}
