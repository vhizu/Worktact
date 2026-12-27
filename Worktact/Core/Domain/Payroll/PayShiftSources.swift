import Foundation

/// A drill-down of one immutable projection. An interval may join several
/// adjacent sources. A statistics row instead specifies one shift and civil day.
struct PayShiftSources: Sendable {
    enum Scope: Sendable { case actual, combined }
    enum Selection: Equatable, Sendable {
        case interval(version: UUID, scope: Scope, paid: WorkInterval)
        case statistic(PayAttribution.Row)
    }

    struct Entry: Identifiable, Sendable {
        struct ID: Hashable, Sendable {
            let origin: PayWorkSource.Origin
            let span: WorkInterval
        }
        enum Kind: Sendable { case closed, ongoing, remainder, plan }
        let id: ID
        let kind: Kind
        let name: String
        let actualStart: Date?
        /// The original fact or available plan fragments in this read.
        let source: [WorkInterval]
        /// Context includes unpaid breaks. Only selected paid time is counted.
        let context: [WorkInterval]
        let breaks: [PayClock.Rest]
        let selected: [WorkInterval]
        let milliseconds: Int64
    }

    let selection: Selection
    let component: PayProjection.Component
    let entries: [Entry]
    let zone: String
    let timedByShift: [UUID: [PayAttribution.Row]]

    @concurrent static func load(page: PayPage, projection: PayProjection, selection: Selection) async throws -> Self {
        try Task.checkCancellation()
        guard let calendar = page.window.calendar, page.window.period == projection.period,
              page.window.bucket == projection.bucket, page.work.profile == page.profile.id else {
            throw PayBook.Issue.stale
        }
        let scope: Scope
        let version: UUID
        let interval: WorkInterval?
        let statistic: PayAttribution.Row?
        switch selection {
        case let .interval(key, stage, paid):
            scope = stage
            version = key
            interval = paid
            statistic = nil
        case .statistic(let row):
            scope = .actual
            version = row.version
            interval = nil
            statistic = row
        }
        let totals = scope == .actual ? projection.actual : projection.combined
        guard scope == .actual || !page.profile.archived,
              let component = totals?.components.first(where: { $0.version.id == version }),
              component.version.rules.currency == projection.bucket.currency,
              page.book.timeline.active.contains(component.version) else { throw PayBook.Issue.unknownVersion }

        var coverage = component.coverage
        if let interval {
            guard component.paid.spans.contains(interval) else { throw PayBook.Issue.stale }
        } else if let statistic {
            // Use the reporting calendar for the row, even if the rate clock
            // differs. A civil day can have disjoint spans after a rollback.
            let clock = try PayPostingTime.clock(calendar.zone)
            let day = try clock.coverage(from: statistic.day, through: statistic.day)
            coverage = IntervalSet(coverage.spans.flatMap { day.clipped(to: $0).spans })
        }

        var active = [UUID: Date]()
        for fact in page.work.facts {
            try Task.checkCancellation()
            if case .active(let start, _, _) = fact.stage { active[fact.id] = start }
        }
        var planned = [String: [WorkInterval]]()
        if scope == .combined {
            for plan in page.work.plans {
                try Task.checkCancellation()
                planned[plan.link] = plan.intervals
            }
        }
        var entries = [Entry]()
        // Use the same reconciliation as the projection. A cancelled or moved
        // fact can suppress a planned occurrence entirely, including its tails.
        _ = try page.work.work(at: page.now) { origin, work, future in
            guard scope == .combined || !future else { return }
            if let statistic, origin != .fact(statistic.shift) { return }
            if let interval, !work.interval.overlaps(interval) { return }
            let context = coverage.clipped(to: work.interval).spans
            guard !context.isEmpty else { return }
            let paid = try PayClock.paidTime([work])
            let scoped = context.flatMap { paid.clipped(to: $0).spans }
            let selected: [WorkInterval]
            if let interval {
                selected = scoped.compactMap { $0.intersection(interval) }
            } else {
                selected = scoped
            }
            guard !selected.isEmpty else { return }
            let kind: Entry.Kind
            let source: [WorkInterval]
            let actualStart: Date?
            switch origin {
            case .fact(let id):
                actualStart = active[id] ?? work.interval.start
                kind = future ? .remainder : (active[id] != nil ? .ongoing : .closed)
                source = [work.interval]
            case .plan(let link):
                guard future, let fragments = planned[link] else { throw PayBook.Issue.stale }
                kind = .plan
                actualStart = nil
                source = fragments
            }
            var rests = [PayClock.Rest]()
            for pause in work.breaks {
                try Task.checkCancellation()
                for span in context {
                    if let part = pause.interval.intersection(span) {
                        rests.append(.init(interval: part, paid: pause.paid))
                    }
                }
            }
            rests.sort { $0.interval.start < $1.interval.start }
            let duration = try selected.reduce(Int64(0)) { total, span in
                try total + (PayClock.instant(span.end) - PayClock.instant(span.start))
            }
            entries.append(Entry(id: .init(origin: origin, span: work.interval), kind: kind,
                                 name: page.labels[origin] ?? "", actualStart: actualStart, source: source, context: context,
                                 breaks: rests, selected: selected, milliseconds: duration))
        }
        try Task.checkCancellation()
        entries.sort { $0.id.span.start < $1.id.span.start }
        if let interval {
            guard IntervalSet(entries.flatMap(\.selected)).spans == [interval],
                  entries.reduce(Int64(0), { $0 + $1.milliseconds }) ==
                    (try PayClock.instant(interval.end) - PayClock.instant(interval.start))
            else { throw PayBook.Issue.stale }
        } else if let statistic {
            guard entries.count == 1, let item = entries.first,
                  item.name == statistic.name, item.milliseconds == statistic.milliseconds,
                  statistic.timedGross.map({ $0.currency == projection.bucket.currency }) ?? true,
                  item.context.flatMap({ component.paid.clipped(to: $0).spans }) == item.selected
            else { throw PayBook.Issue.stale }
        }
        let timed = try interval == nil ? [:] : timedRows(page: page, entries: entries, version: version)
        return Self(selection: selection, component: component, entries: entries,
                    zone: calendar.zone, timedByShift: timed)
    }

    /// Use the established cumulative rounding and thresholds. A paid fragment
    /// is never priced independently. A missing breakdown must not hide work.
    private static func timedRows(page: PayPage, entries: [Entry],
                                  version: UUID) throws -> [UUID: [PayAttribution.Row]] {
        let ids = Set(entries.compactMap { entry -> UUID? in
            if entry.kind != .remainder, case .fact(let id) = entry.id.origin { return id }
            return nil
        })
        guard !ids.isEmpty else { return [:] }
        var result = [UUID: [PayAttribution.Row]]()
        do {
            let distribution = try PayAttribution(page: page)
            for row in distribution.rows where row.version == version && ids.contains(row.shift) {
                try Task.checkCancellation()
                result[row.shift, default: []].append(row)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { return [:] }
        return result
    }
}
