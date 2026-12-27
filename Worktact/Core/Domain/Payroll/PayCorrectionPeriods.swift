import Foundation

/// Enumerate actual civil periods under each saved calendar, even those
/// without a posting (and therefore without a permanent bucket ID).
struct PayCorrectionPeriods {
    struct Item {
        let period: PayPeriodCalendar.Period
        let number: Int
        let zone: String
        let day: LocalDay
    }

    let items: [Item]

    init(page: PayPage, start: Date, end: Date?) throws {
        try self.init(page: page, start: start, end: end, boundaries: [])
    }

    init(page: PayPage, addition: Date) throws {
        try self.init(page: page, start: addition, end: nil, boundaries: [addition])
    }

    /// A future version may be planned before the first calendar exists.
    /// Include both changed boundaries even if neither period has a posting.
    init(page: PayPage, future: PayFutureChange, end: Date?) throws {
        let dates = [future.target.effective, future.replacement?.effective, end].compactMap { $0 }
        try self.init(page: page, start: future.start, end: end, boundaries: dates)
    }

    private init(page: PayPage, start: Date, end: Date?, boundaries: [Date]) throws {
        let book = page.book
        guard !book.calendars.isEmpty || !boundaries.isEmpty else { throw PayCorrectionIssue.noPeriods }
        var result = [Item]()
        let limit = min(end ?? page.now, page.now)
        let registered = Dictionary(grouping: book.buckets.values, by: \.calendar)

        for (index, calendar) in book.calendars.enumerated() {
            try Task.checkCancellation()
            let clock = try PayPostingTime.clock(calendar.zone)
            var seen = Set<LocalDay>()
            func include(_ period: PayPeriodCalendar.Period) throws {
                guard period.coverage.spans.contains(where: { span in
                    span.end > start && (end.map { span.start < $0 } ?? true)
                }), seen.insert(period.first).inserted else { return }
                guard let day = clock.localDay(containing: period.range.start) else { throw PayCorrectionIssue.noPeriods }
                result.append(Item(period: period, number: index + 1, zone: calendar.zone, day: day))
            }

            if case .custom(let first, _) = calendar.scheme {
                let anchor = try clock.dayInterval(on: first).start
                guard let period = try calendar.period(containing: anchor) else { throw PayCorrectionIssue.noPeriods }
                try include(period)
            } else {
                for date in Set(boundaries) {
                    guard let period = try calendar.period(containing: date) else { throw PayCorrectionIssue.noPeriods }
                    try include(period)
                }
                var cursor = start
                // Rollbacks through midnight may revisit the same period.
                // Only advance to the end of the containing absolute span.
                while cursor < limit {
                    try Task.checkCancellation()
                    guard let period = try calendar.period(containing: cursor),
                          let span = period.coverage.spans.first(where: { $0.contains(cursor) }) else {
                        throw PayCorrectionIssue.noPeriods
                    }
                    try include(period)
                    cursor = span.end
                }
                if end.map({ $0 > page.now }) ?? true, let current = try calendar.period(containing: page.now) {
                    try include(current)
                }
            }
            // Include the open view and already-posted future periods, even if
            // they lie beyond the valuation date. Unbounded forecasts are not enumerated.
            if let shown = page.window.period, shown.calendar == calendar.id { try include(shown) }
            for bucket in registered[calendar.id] ?? [] {
                try Task.checkCancellation()
                if !seen.contains(bucket.first) { try include(book.period(for: bucket)) }
            }
        }
        if boundaries.isEmpty {
            guard let elapsed = WorkInterval(start: start, end: limit),
                  result.contains(where: { $0.period.coverage.overlaps(elapsed) }) else {
                throw PayCorrectionIssue.noPeriods
            }
        }
        items = result.sorted { ($0.period.first, $0.number) < ($1.period.first, $1.number) }
    }
}
