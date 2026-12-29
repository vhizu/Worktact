import Foundation

/// The shift and the period answer different questions. Preserve the
/// statement's cumulative rounding, overtime thresholds and allocation.
struct PayToday: Sendable {
    enum Shift: Equatable, Sendable {
        case time([PayMoney], otherComponents: Bool)
        case periodOnly
        case noPaidTime
        case unavailable
    }

    let page: PayPage
    let value: PayProjection?
    let selection: UUID?
    let shift: Shift?

    typealias Read = @Sendable (UUID, PayRequest) async throws -> PayPage

    @concurrent static func prepare(_ page: PayPage, shift: UUID?, read: Read) async throws -> Self {
        try Task.checkCancellation()
        guard let shift else {
            let value = try? page.projection()
            try Task.checkCancellation()
            return Self(page: page, value: value, selection: nil, shift: nil)
        }
        let current = try? PayAttribution(page: page)
        let result = try? await estimate(shift, page: page, current: current, read: read)
        try Task.checkCancellation()
        return Self(page: page, value: current?.projection ?? (try? page.projection()),
                    selection: shift, shift: result ?? .unavailable)
    }

    private static func estimate(_ id: UUID, page: PayPage, current: PayAttribution?, read: Read) async throws -> Shift {
        guard let calendar = page.window.calendar, page.work.pendingBreaks.isEmpty,
              let fact = page.work.facts.first(where: { $0.id == id }),
              case let .active(start, _, rests) = fact.stage, start <= page.now,
              page.work.profile == page.profile.id, !page.profile.archived
        else { return .unavailable }
        guard let elapsed = WorkInterval(start: start, end: page.now) else { return .noPaidTime }
        var remaining = try PayClock.paidTime([.init(interval: elapsed, breaks: rests)])
        guard !remaining.spans.isEmpty else { return .noPaidTime }

        var amounts: [String: PayMoney] = [:]
        var other = false
        // A shift can cross payroll periods, a repeated civil day or a
        // currency change. Visit each covered period once at one valuation.
        while let instant = remaining.spans.first?.start {
            try Task.checkCancellation()
            guard let period = try calendar.period(containing: instant),
                  period.coverage.spans.contains(where: { $0.contains(instant) }) else { return .unavailable }
            let spans = period.coverage.spans.flatMap { remaining.clipped(to: $0).spans }
            remaining = remaining.excluding(period.coverage)
            var durations = [String: Int64]()
            var timed = Set<String>()
            for span in spans {
                for slice in page.book.timeline.slices(in: span) {
                    guard let rules = slice.version?.rules else { return .unavailable }
                    let code = rules.currency.code
                    let ms = try PayClock.instant(slice.interval.end) - PayClock.instant(slice.interval.start)
                    durations[code, default: 0] += ms
                    for base in rules.bases {
                        if case .hourly = base.formula { timed.insert(code) } else { other = true }
                    }
                    for addition in rules.additions {
                        if case .premium = addition.formula { timed.insert(code) } else { other = true }
                    }
                }
            }

            for code in timed.sorted() {
                try Task.checkCancellation()
                let attribution: PayAttribution
                if period == page.window.period, page.window.currency?.code == code {
                    guard let current else { return .unavailable }
                    attribution = current
                } else {
                    let query = PayRequest(calendar: calendar.id, day: period.first, currency: code, valuation: page.now)
                    let previous = try await read(page.profile.id, query)
                    guard previous.profile == page.profile, previous.revision == page.revision,
                          previous.now == page.now, previous.window.period == period,
                          previous.window.currency?.code == code else { return .unavailable }
                    attribution = try PayAttribution(page: previous)
                }
                // Use only the selected fact's timed rows, never a percentage
                // of the period gross, a forecast or a payment.
                var credited: Int64 = 0
                var total = amounts[code]?.amount ?? .zero
                for row in attribution.rows where row.shift == id {
                    guard let value = row.timedGross, value.currency.code == code else { return .unavailable }
                    credited += row.milliseconds
                    total = try total.adding(value.amount)
                }
                guard credited == durations[code] else { return .unavailable }
                amounts[code] = PayMoney(amount: total, currency: attribution.projection.bucket.currency)
            }
        }
        guard !amounts.isEmpty else { return .periodOnly }
        return .time(amounts.values.sorted { $0.currency.code < $1.currency.code }, otherComponents: other)
    }
}
