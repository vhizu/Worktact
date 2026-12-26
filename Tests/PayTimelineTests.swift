import Foundation
import Testing
@testable import Worktact

struct PayTimelineTests {
    private let profile = UUID()
    private func at(_ seconds: Double) -> Date { Date(timeIntervalSinceReferenceDate: seconds) }
    private func span(_ start: Double, _ end: Double) throws -> WorkInterval {
        try #require(WorkInterval(start: at(start), end: at(end)))
    }

    private func version(_ time: Double, rate: String = "350", zone: String = "UTC",
                         specials: Set<LocalDay> = [], useNight: Bool = true,
                         mark: PayMark = .night) throws -> PayTimeline.Version {
        let currency = try PayCurrency("RUB")
        let base = UUID(), bonus = UUID()
        let money = try PayMoney(amount: PayNumber(rate), currency: currency)
        let rules = try PayRules(currency: currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .stack, bases: [.init(id: base, formula: .hourly(money))],
                                 additions: [.init(id: bonus, formula: .premium(requiring: [mark],
                                     rate: .percent(PayNumber("20"), hourlyBase: base)))], deductions: [])
        let band = try NightBand(start: #require(WallTime(hour: 22)), end: #require(WallTime(hour: 6)))
        return .init(id: UUID(), effective: at(time), rules: rules, zone: zone, night: useNight ? band : nil,
                     specialDays: specials, labels: [.init(component: base, text: "Rate"),
                                                     .init(component: bonus, text: "Night")])
    }

    private func event(_ rule: PayTimeline.Version?, retiring: UUID? = nil, at time: Double = 0,
                       reason: String? = nil) -> PayTimeline.Change {
        .init(id: UUID(), recorded: at(time), retiring: retiring, replacement: rule, historicalReason: reason)
    }

    @Test func historyPreservesMultilineCorrectionExplanations() throws {
        for separator in ["\n", "\r\n", "\t"] {
            var book = PayTimeline(profile: profile)
            let reason = "Correction" + separator + "Additional hour"
            try book.apply(event(version(5), at: 20, reason: reason))
            let data = try JSONEncoder().encode(book)
            let restored = try JSONDecoder().decode(PayTimeline.self, from: data)
            #expect(restored == book)
            #expect(restored.history.first?.historicalReason == reason)
            #expect(!reason.hasPayLabel)
        }
    }

    @Test func replacementAndCancellationPreserveAppliedSnapshots() throws {
        let first = try version(10)
        let next = try version(30, rate: "400")
        let revised = try version(40, rate: "410")
        var book = PayTimeline(profile: profile)
        let initial = event(first)
        #expect(try book.apply(initial))
        #expect(try !book.apply(initial))
        try book.apply(event(next))
        let old = try book.slices(in: span(0, 60))
        #expect(old.map { $0.version?.id } == [nil, first.id, next.id])
        #expect(old.map { $0.interval.seconds } == [10, 20, 30])
        try book.apply(event(revised, retiring: next.id, at: 12))
        #expect(try book.slices(in: span(10, 40)).map(\.version) == [first])
        #expect(try book.slices(in: span(40, 60)).map(\.version) == [revised])
        try book.apply(event(nil, retiring: revised.id, at: 15))
        #expect(try book.slices(in: span(10, 60)).map(\.version) == [first])
        #expect(old.last?.version == next)
        #expect(throws: PayTimeline.Issue.duplicate) { try book.apply(event(next, at: 16)) }
        let copy = try JSONDecoder().decode(PayTimeline.self, from: JSONEncoder().encode(book))
        #expect(copy == book && copy.history.count == 4)
        #expect(copy.history[1].replacement == next)
    }

    @Test func correctionRequiresReasonAndFailedChangesAreAtomic() throws {
        var book = PayTimeline(profile: profile)
        let first = try version(0)
        try book.apply(event(first))
        let before = book
        let bad = try version(25, useNight: false)
        #expect(throws: PayTimeline.Issue.missingNight) {
            try book.apply(event(bad, retiring: first.id, at: 15, reason: "A"))
        }
        #expect(throws: PayTimeline.Issue.historyNeedsReview) { try book.apply(event(nil, retiring: first.id, at: 20)) }
        #expect(throws: PayTimeline.Issue.historyNeedsReview) { try book.apply(event(version(5), at: 20, reason: " ")) }
        #expect(book == before)
        try book.apply(event(version(5), at: 20, reason: "Reviewed"))
        #expect(book.active.count == 2 && book.history.last?.historicalReason == "Reviewed")
        let badScale = Data(#"{"mode":"nearestEven","scale":-1}"#.utf8)
        #expect(throws: PayError.invalidScale) { try JSONDecoder().decode(PayRounding.self, from: badScale) }
        let corrupt = try JSONEncoder().encode([before.history[0], before.history[0]])
        let payload = Data(("{\"profile\":\"" + profile.uuidString + "\",\"history\":" +
                            String(decoding: corrupt, as: UTF8.self) + "}").utf8)
        #expect(throws: PayTimeline.Issue.duplicate) { try JSONDecoder().decode(PayTimeline.self, from: payload) }
    }

    @Test func realNightAndBreakCrossYearEndWithNoDoubleDeduction() throws {
        // Reference instant is 2001-01-01 midnight UTC.
        let date = try #require(LocalDay(year: 2001, month: 1, day: 1))
        let rule = try version(-20000, specials: [date])
        var book = PayTimeline(profile: profile)
        try book.apply(event(rule, at: -20000))
        let range = try span(-14400, 28800)
        let overtime = try span(3 * 3600, 8 * 3600)
        for paid in [true, false] {
            let rest = try PayClock.Rest(interval: span(-900, 900), paid: paid)
            let work = PayClock.Work(interval: range, breaks: [rest])
            let marks: [PayMark: IntervalSet] = [.overtime: IntervalSet([overtime]), .custom("A"): IntervalSet([range])]
            let result = try PayClock.project(in: range, timeline: book, work: [work], eligibility: marks)
            let segments = try #require(result.first?.segments)
            let gross = try PayCalculator(rule.rules).calculate(PayFacts(segments: segments)).gross
            #expect(gross?.amount.decimal == (paid ? 4760 : 4550))
            #expect(segments.allSatisfy { $0.marks.contains(.custom("A")) })
            let overlap = segments.filter { $0.marks.isSuperset(of: [.specialDay, .night, .overtime]) }
            #expect(overlap.reduce(0) { $0 + $1.milliseconds } == 3 * 3_600_000)
            let pages = try [span(-14400, 0), span(0, 28800)].flatMap {
                try PayClock.project(in: $0, timeline: book, work: [work], eligibility: marks)
            }
            #expect(pages.flatMap(\.segments) == segments)
        }
    }

    @Test func splitAtRateChangeKeepsExactlyOneMillisecondClock() throws {
        var book = PayTimeline(profile: profile)
        try book.apply(event(version(0, rate: "100")))
        try book.apply(event(version(3600.0006, rate: "200")))
        let range = try span(0.0002, 7200.0004)
        let work = PayClock.Work(interval: range, breaks: [])
        let pieces = try PayClock.project(in: range, timeline: book, work: [work], eligibility: [:])
        #expect(pieces.flatMap(\.segments).map(\.milliseconds) == [3_600_001, 3_599_999])
        let totals = try pieces.map { part in
            let version = try #require(part.slice.version)
            return try PayCalculator(version.rules).calculate(PayFacts(segments: part.segments))
        }
        #expect(totals.map { $0.base?.amount.decimal } == [100, 200])
        // Both hours from 00:00 through 02:00 UTC earn the configured night premium.
        #expect(totals.map { $0.gross?.amount.decimal } == [120, 240])
    }

    @Test func elapsedHoursFollowBothDaylightTransitions() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = WorkCalendar(timeZone: zone)
        let rule = try version(0, zone: zone.identifier)
        var book = PayTimeline(profile: profile)
        try book.apply(event(rule))
        for (month, day, expected) in [(3, 9, 7), (11, 2, 9)] {
            let date = try #require(LocalDay(year: 2024, month: month, day: day))
            let range = try clock.interval(on: date, start: #require(WallTime(hour: 22)),
                                           end: #require(WallTime(hour: 6)), endDayOffset: 1).interval
            let result = try PayClock.project(in: range, timeline: book,
                                               work: [.init(interval: range, breaks: [])], eligibility: [:])
            #expect(result.flatMap(\.segments) == [.init(milliseconds: Int64(expected) * 3_600_000, marks: [.night])])
        }
    }

    @Test func missingEligibilityIsDistinctFromNoEligibleTime() throws {
        let period = try span(0, 3600)
        let work = PayClock.Work(interval: period, breaks: [])
        for mark in [PayMark.overtime, .custom("Duty")] {
            let rule = try version(0, rate: "100", mark: mark)
            var book = PayTimeline(profile: profile)
            try book.apply(event(rule))
            #expect(throws: PayClock.Issue.missingEligibility(mark)) {
                try PayClock.project(in: period, timeline: book, work: [work], eligibility: [:])
            }
            for (windows, expected) in [([WorkInterval](), 100), ([period], 120)] {
                let result = try PayClock.project(in: period, timeline: book, work: [work],
                                                  eligibility: [mark: IntervalSet(windows)])
                let value = try PayCalculator(rule.rules).calculate(PayFacts(segments: result.flatMap(\.segments)))
                #expect(value.gross?.amount.decimal == Decimal(expected))
            }
        }
    }

    @Test func invalidZoneOrMissingDateCannotBeSavedOrReplayed() throws {
        var book = PayTimeline(profile: profile)
        for zone in ["UTC\0X", "UTC\n", "GMT+00:99"] {
            #expect(throws: PayTimeline.Issue.invalidTime) { try book.apply(event(version(0, zone: zone))) }
        }
        let skipped = try #require(LocalDay(year: 2011, month: 12, day: 30))
        #expect(throws: WorkCalendar.ResolutionError.nonexistentDay(skipped)) {
            try book.apply(event(version(0, zone: "Pacific/Apia", specials: [skipped])))
        }
        #expect(book.active.isEmpty)
        try book.apply(event(version(0)))
        let input = String(decoding: try JSONEncoder().encode(book), as: UTF8.self)
        let corrupted = input.replacingOccurrences(of: "UTC", with: "UTC\\u0000X")
        #expect(throws: PayTimeline.Issue.invalidTime) {
            try JSONDecoder().decode(PayTimeline.self, from: Data(corrupted.utf8))
        }
    }

    @Test func overlappingOrInvalidInputsCannotSilentlyChangePay() throws {
        let period = try span(0, 10)
        let book = PayTimeline(profile: profile)
        func evaluate(_ rows: [PayClock.Work]) throws -> [PayClock.Portion] {
            try PayClock.project(in: period, timeline: book, work: rows, eligibility: [:])
        }
        let row = PayClock.Work(interval: period, breaks: [])
        #expect(throws: PayClock.Issue.overlappingInputs) { try evaluate([row, row]) }
        let pause = try PayClock.Rest(interval: span(0, 3), paid: false)
        #expect(throws: PayClock.Issue.conflictingRest) { try evaluate([.init(interval: period, breaks: [pause, pause])]) }
        #expect(throws: PayClock.Issue.restOutsideWork) {
            try evaluate([.init(interval: span(1, 8), breaks: [pause])])
        }
        #expect(throws: PayClock.Issue.reservedMark) {
            try PayClock.project(in: period, timeline: book, work: [row], eligibility: [.night: IntervalSet([])])
        }
        let missing = try evaluate([row])
        #expect(missing.count == 1 && missing.first?.slice.version == nil)
    }
}
