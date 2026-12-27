import Foundation
import Testing
@testable import Worktact

struct PayShiftSourceTests {
    private typealias Fact = PayWorkSource.Fact
    private typealias Plan = PayWorkSource.Plan
    private let first = LocalDay(year: 2001, month: 1, day: 1)!

    private func at(_ hour: Double) -> Date { Date(timeIntervalSinceReferenceDate: hour * 3600) }
    private func span(_ a: Double, _ b: Double) -> WorkInterval { WorkInterval(start: at(a), end: at(b))! }
    private func closed(_ interval: WorkInterval, link: String? = nil, breaks: [PayClock.Rest] = []) -> Fact {
        Fact(id: UUID(), link: link, stage: .closed(.init(interval: interval, breaks: breaks)))
    }

    private func rate(_ hour: Double = 0, _ code: String = "RUB", zone: String = "UTC") throws -> PayTimeline.Version {
        let rate = try PayMoney(amount: PayNumber("350"), currency: PayCurrency(code))
        let line = PayComponent<PayBase>(id: UUID(), formula: .hourly(rate))
        let rules = try PayRules(currency: rate.currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [line], additions: [], deductions: [])
        return .init(id: UUID(), effective: at(hour), rules: rules, zone: zone, night: nil, specialDays: [],
                     labels: [.init(component: line.id, text: "Base")])
    }

    private func page(_ rates: [PayTimeline.Version], facts: [Fact] = [], plans: [Plan] = [],
                      labels: [PayWorkSource.Origin: String] = [:], now: Date? = nil,
                      currency: String = "RUB", archived: Bool = false, gaps: [ProfileArchiveGap] = [],
                      day: LocalDay? = nil, zone: String = "UTC") throws -> PayPage {
        var profile = WorkProfile(name: "Synthetic", zone: "UTC")
        profile.archived = archived
        var book = PayBook(profile: profile.id)
        let start = day ?? first
        let calendar = try PayPeriodCalendar(id: UUID(), zone: zone,
            scheme: .custom(first: start, last: #require(start.adding(days: 1))), payments: [])
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: at(-1),
                              entry: .calendar(calendar, credit: .beginning)))
        for version in rates {
            let change = PayTimeline.Change(id: UUID(), recorded: at(-1), retiring: nil,
                                            replacement: version, historicalReason: nil)
            try book.append(.init(id: change.id, profile: profile.id, recorded: at(-1), entry: .change(change)))
        }
        return try PayPage(profile: profile, book: book, workRevision: 1, request: .init(currency: currency),
                           now: now ?? at(48), archiveGaps: gaps) { _ in
            (PayWorkSource(profile: profile.id, plans: plans, facts: facts), labels)
        }
    }

    @Test func adjacentSameNamedFactsStaySeparateAndEachStatisticOpensOnlyItsShift() async throws {
        let version = try rate()
        let a = closed(span(8, 10)), b = closed(span(10, 12))
        let input = try page([version], facts: [b, a], labels: [.fact(a.id): "Day", .fact(b.id): "Day"])
        let distribution = try PayAttribution(page: input)
        let value = distribution.projection
        #expect(value.actual.components.first?.paid.spans == [span(8, 12)])
        let sources = try await PayShiftSources.load(page: input, projection: value,
            selection: .interval(version: version.id, scope: .actual, paid: span(8, 12)))
        #expect(sources.entries.map(\.id.origin) == [.fact(a.id), .fact(b.id)])
        #expect(sources.entries.map(\.milliseconds) == [7_200_000, 7_200_000])
        #expect(sources.entries.map(\.selected) == [[span(8, 10)], [span(10, 12)]])
        #expect(sources.entries.map(\.name) == ["Day", "Day"])
        #expect(sources.timedByShift[a.id]?.first?.timedGross?.amount.decimal == 700)
        #expect(sources.timedByShift[b.id]?.first?.timedGross?.amount.decimal == 700)
        #expect(distribution.rows.count == 2)
        for row in distribution.rows {
            let detail = try await PayShiftSources.load(page: input, projection: value, selection: .statistic(row))
            #expect(detail.entries.map(\.id.origin) == [.fact(row.shift)])
            #expect(detail.entries.first?.milliseconds == row.milliseconds && row.timedGross?.amount.decimal == 700)
        }
    }

    @Test func versionsAndCurrencyClipBothKindsOfBreakWithoutDoubleCharging() async throws {
        let a = try rate(), b = try rate(10, "EUR"), c = try rate(12)
        let shift = closed(span(8, 14), breaks: [.init(interval: span(9.5, 10.5), paid: true),
                                               .init(interval: span(11.5, 12.5), paid: false)])
        let ruby = try page([a,b,c], facts: [shift])
        let euro = try page([a,b,c], facts: [shift], currency: "EUR")
        func source(_ input: PayPage, _ rule: PayTimeline.Version, _ paid: WorkInterval) async throws -> PayShiftSources.Entry {
            let details = try await PayShiftSources.load(page: input, projection: input.projection(),
                selection: .interval(version: rule.id, scope: .actual, paid: paid))
            return try #require(details.entries.first)
        }
        let early = try await source(ruby, a, span(8, 10))
        let middle = try await source(euro, b, span(10, 11.5))
        let late = try await source(ruby, c, span(12.5, 14))
        #expect(early.breaks.map(\.interval) == [span(9.5, 10)] && early.milliseconds == 7_200_000)
        #expect(middle.breaks.map(\.interval) == [span(10, 10.5), span(11.5, 12)])
        #expect(middle.breaks.map(\.paid) == [true, false] && middle.milliseconds == 5_400_000)
        #expect(late.source == [span(8, 14)] && late.context == [span(12, 14)])
        #expect(late.breaks.map(\.interval) == [span(12, 12.5)] && late.milliseconds == 5_400_000)
        await #expect(throws: PayBook.Issue.unknownVersion) { try await source(ruby, b, self.span(10, 11.5)) }
    }

    @Test func combinedDistinguishesElapsedAndRemainingTimeAndSkipsReconciledPlans() async throws {
        let version = try rate()
        let live = Fact(id: UUID(), link: "original", stage: .active(start: at(8), expectedEnd: at(12), breaks: []))
        let cancelled = Fact(id: UUID(), link: "cancelled", stage: .cancelled)
        let moved = closed(span(-2, -1), link: "moved")
        let plans = ["original","cancelled","moved"].map { Plan(link: $0, interval: span(8, 15)) }
            + [Plan(link: "later", interval: span(12, 15))]
        let input = try page([version], facts: [live, cancelled, moved], plans: plans,
                             labels: [.fact(live.id): "A", .plan("later"): "B"], now: at(10))
        let value = try input.projection()
        let actual = try await PayShiftSources.load(page: input, projection: value,
            selection: .interval(version: version.id, scope: .actual, paid: span(8, 10)))
        #expect(actual.entries.map(\.kind) == [.ongoing])
        let combined = try await PayShiftSources.load(page: input, projection: value,
            selection: .interval(version: version.id, scope: .combined, paid: span(8, 15)))
        #expect(combined.entries.map(\.id.origin) == [.fact(live.id), .fact(live.id), .plan("later")])
        #expect(Set(combined.entries.map(\.id)).count == 3)
        #expect(combined.entries.map(\.name) == ["A", "A", "B"])
        #expect(combined.entries.map(\.kind) == [.ongoing, .remainder, .plan])
        #expect(combined.entries.map(\.actualStart) == [at(8), at(8), nil])
        #expect(combined.timedByShift[live.id]?.first?.timedGross?.amount.decimal == 700)
        #expect(combined.entries.map(\.selected) == [[span(8, 10)], [span(10, 12)], [span(12, 15)]])
        #expect(combined.entries.reduce(Int64(0)) { $0 + $1.milliseconds } == value.combined?.milliseconds)
    }

    @Test func archiveGapsPreserveOnePlanKeyAndArchivedFactsHaveNoFuture() async throws {
        let version = try rate()
        let plan = Plan(link: "plan", interval: span(8, 17))
        let split = try page([version], plans: [plan], now: at(9), gaps: [.init(start: at(12), end: at(14))])
        let value = try split.projection()
        for fragment in [span(9, 12), span(14, 17)] {
            let list = try await PayShiftSources.load(page: split, projection: value,
                selection: .interval(version: version.id, scope: .combined, paid: fragment))
            #expect(list.entries.map(\.id.origin) == [.plan("plan")])
            #expect(list.entries.first?.source == [span(8, 12), span(14, 17)])
            #expect(list.entries.first?.selected == [fragment])
        }
        let archived = try page([version], facts: [closed(span(8, 10))], plans: [plan], now: at(11), archived: true)
        let history = try archived.projection()
        let detail = try await PayShiftSources.load(page: archived, projection: history,
            selection: .interval(version: version.id, scope: .actual, paid: span(8, 10)))
        #expect(detail.entries.map(\.kind) == [.closed])
        await #expect(throws: PayBook.Issue.unknownVersion) {
            try await PayShiftSources.load(page: archived, projection: history,
                selection: .interval(version: version.id, scope: .combined, paid: self.span(11, 17)))
        }
    }

    @Test func statisticsUseReportingDayAndEveryDisjointCivilFragment() async throws {
        let day = try #require(LocalDay(year: 2009, month: 10, day: 31))
        let next = try #require(day.adding(days: 1))
        let pivot = try WorkCalendar(timeZone: .gmt).dayInterval(on: next).start.addingTimeInterval(9000)
        let work = try #require(WorkInterval(start: pivot.addingTimeInterval(-60), end: pivot.addingTimeInterval(120)))
        let input = try page([rate(zone: "Asia/Kathmandu")], facts: [closed(work)], now: work.end,
                             day: day, zone: "America/St_Johns")
        let distribution = try PayAttribution(page: input)
        #expect(distribution.rows.map(\.day) == [day, next])
        for row in distribution.rows {
            let detail = try await PayShiftSources.load(page: input, projection: distribution.projection,
                                                        selection: .statistic(row))
            let source = try #require(detail.entries.first)
            #expect(source.source == [work])
            #expect(source.selected.count == (row.day == day ? 2 : 1))
            #expect(source.milliseconds == (row.day == day ? 120_000 : 60_000))
        }
    }

    @Test func periodBoundaryAndUnpaidBreakKeepTheDayTotalSeparateFromTappedTime() async throws {
        let version = try rate()
        let shift = closed(span(-1, 6), breaks: [.init(interval: span(-0.5, 0.5), paid: true),
                                                .init(interval: span(2, 3), paid: false)])
        let input = try page([version], facts: [shift])
        let value = try input.projection()
        let list = try await PayShiftSources.load(page: input, projection: value,
            selection: .interval(version: version.id, scope: .actual, paid: span(3, 6)))
        let entry = try #require(list.entries.first)
        #expect(entry.context == [span(0, 6)] && entry.selected == [span(3, 6)])
        #expect(entry.breaks.map(\.interval) == [span(0, 0.5), span(2, 3)])
        #expect(entry.milliseconds == 10_800_000)
        let row = try #require(list.timedByShift[shift.id]?.first)
        #expect(row.milliseconds == 18_000_000 && row.timedGross?.amount.decimal == 1750)
        let statistic = try await PayShiftSources.load(page: input, projection: value, selection: .statistic(row))
        #expect(statistic.entries.first?.selected == [span(0, 2), span(3, 6)])
    }

    @Test func unavailableForecastAndMismatchedSelectionsFailClosed() async throws {
        let version = try rate()
        let input = try page([version], facts: [closed(span(8, 10))],
                             plans: [.init(link: "a", interval: span(11, 13)), .init(link: "b", interval: span(12, 14))],
                             now: at(10))
        let distribution = try PayAttribution(page: input)
        let value = distribution.projection
        #expect(value.combined == nil && value.forecastOverlap)
        await #expect(throws: PayBook.Issue.unknownVersion) {
            try await PayShiftSources.load(page: input, projection: value,
                selection: .interval(version: version.id, scope: .combined, paid: self.span(11, 13)))
        }
        let row = try #require(distribution.rows.first)
        let wrong = PayAttribution.Row(day: row.day, name: row.name, shift: UUID(), version: version.id,
                                        milliseconds: row.milliseconds, timedGross: row.timedGross)
        await #expect(throws: PayBook.Issue.stale) {
            try await PayShiftSources.load(page: input, projection: value, selection: .statistic(wrong))
        }
        let other = try page([version], facts: [closed(span(8, 10))])
        await #expect(throws: PayBook.Issue.stale) {
            try await PayShiftSources.load(page: other, projection: value, selection: .statistic(row))
        }
    }
}
