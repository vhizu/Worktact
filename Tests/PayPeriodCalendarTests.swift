import Foundation
import Testing
@testable import Worktact

enum SplitPeriodFixture {
    /// Midnight occurs twice. The minute between the two starts belongs
    /// to November, followed by 59 minutes belonging to October.
    static func report(month: Int, archived: Bool = false, conflict: Bool = false,
                       legacyReceipts: Bool = false) throws -> PayStatement {
        let zone = "America/St_Johns"
        let day = try #require(LocalDay(year: 2009, month: month, day: 1))
        let boundary = try #require(LocalDay(year: 2009, month: 11, day: 1))
        let anchor = try WorkCalendar(timeZone: .gmt).dayInterval(on: boundary).start.addingTimeInterval(9000)
        let span = try #require(WorkInterval(start: anchor.addingTimeInterval(-60), end: anchor.addingTimeInterval(120)))
        let owner = UUID()
        let currency = try PayCurrency("USD")
        let calendar = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .monthly(startDay: 1), payments: [])
        let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: day, currency: currency)
        let rate = try PayMoney(amount: PayNumber("60"), currency: currency)
        let component = UUID()
        let rules = try PayRules(currency: currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [.init(id: component, formula: .hourly(rate))],
                                 additions: [], deductions: [])
        let start = Date(timeIntervalSinceReferenceDate: 0)
        let version = PayTimeline.Version(id: UUID(), effective: start, rules: rules, zone: zone,
                                          night: nil, specialDays: [], labels: [.init(component: component, text: "Rate")])
        let change = PayTimeline.Change(id: UUID(), recorded: start, retiring: nil, replacement: version,
                                        historicalReason: nil)
        var book = PayBook(profile: owner)
        try book.append(.init(id: calendar.id, profile: owner, recorded: start, entry: .calendar(calendar, credit: .end)))
        try book.append(.init(id: change.id, profile: owner, recorded: start, entry: .change(change)))
        let fact = PayWorkSource.Fact(id: UUID(), link: nil, stage: .closed(.init(interval: span, breaks: [])))
        if legacyReceipts {
            // Replay individually valid historical postings. The combined
            // amount is wider than a single new entry can be.
            let amount = try PayNumber("999999999999999999.87654321")
            for index in 0..<1003 {
                let payment = PaySettlement.Payment(id: UUID(), amount: .init(amount: amount, currency: currency),
                                                    allocations: [bucket.id: amount])
                let recorded = anchor.addingTimeInterval(Double(index))
                let receipt = PayEvent.Receipt(payment: payment, received: recorded, purpose: "Example", destinations: [bucket])
                try book.append(.init(id: payment.id, profile: owner, recorded: recorded, entry: .receipt(receipt)),
                                historical: true)
            }
        }
        var source = PayWorkSource(profile: owner, plans: [], facts: [fact])
        source.historyOnly = archived
        let now = anchor.addingTimeInterval((conflict ? 1 : 36) * 86400)
        if conflict {
            let later = try #require(WorkInterval(start: now, end: now.addingTimeInterval(3600)))
            source.plans = [.init(link: "A", interval: later), .init(link: "B", interval: later)]
        }
        return try PayStatement(book: book, bucket: bucket, name: "Example", source: source, labels: [:], asOf: now)
    }
}

struct PayPeriodCalendarTests {
    @Test func archivedAndUnavailableReportsKeepDistinctScopeAndExactLegacyBalances() throws {
        let paid = try PayReceiptTotal(stored: "1002999999999999999876.17283963")
        let archived = try SplitPeriodFixture.report(month: 11, archived: true, legacyReceipts: true)
        #expect(archived.forecast == .archived)
        #expect(archived.rows.allSatisfy { $0.stage == .actual })
        let amount = try #require(archived.rows.first { $0.kind == .balance }?.amount)
        #expect(amount.decimal == 1 - paid.decimal)
        var csv = Data()
        try archived.csv { csv.append($0) }
        #expect(String(decoding: csv, as: UTF8.self).contains(",-1002999999999999999875.17283963,"))
        let conflict = try SplitPeriodFixture.report(month: 11, conflict: true)
        #expect(conflict.forecast == .unavailable)
        #expect(conflict.rows.filter { $0.kind == .unavailableForecast }.count == 1)
        #expect(try SplitPeriodFixture.report(month: 11).forecast == .calculated)
    }

    @Test func disconnectedStatementIntervalsNeverRepeatMoneyOrIncludeTheAdjacentMonth() throws {
        let october = try SplitPeriodFixture.report(month: 10)
        let november = try SplitPeriodFixture.report(month: 11)
        for a in october.period.coverage.spans {
            for b in november.period.coverage.spans { #expect(a.intersection(b) == nil) }
        }
        for (report, expected) in [(october, 2), (november, 1)] {
            let spans = report.period.coverage.spans
            #expect(spans.count == 2)
            let exact = try spans.map { try CSVRows.timestamp($0.start) + "/" + CSVRows.timestamp($0.end) }
                .joined(separator: "|")
            var data = Data()
            try report.csv { data.append($0) }
            let records = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
            let header = try #require(records.first)
            #expect(header.hasSuffix("\"period_fragments_utc\",\"row_fragments_utc\",\"amount\",\"status\""))
            for kind in [PayStatement.Kind.gross, .base] {
                let selected = report.rows.filter { $0.kind == kind && $0.stage == .actual }
                #expect(selected.count == 1)
                let row = try #require(selected.first)
                #expect(row.amount?.decimal == Decimal(expected))
                #expect(row.timing.spans == spans && row.timing.start == nil && row.timing.end == nil)
                let csv = records.filter { $0.contains("\"actual\",\"\(kind.rawValue)\"") }
                #expect(csv.count == 1)
                let line = try #require(csv.first)
                let columns = line.split(separator: ",", omittingEmptySubsequences: false)
                try #require(columns.count == 24)
                #expect(columns[4].isEmpty && columns[5].isEmpty)
                #expect(columns[11].isEmpty && columns[12].isEmpty)
                #expect(columns[22] == String(expected) && columns[23] == "\"known\"")
                #expect(columns[20] == "\"\(exact)\"" && columns[21] == "\"\(exact)\"")
            }
            let shifts = report.rows.filter { $0.kind == .shift && $0.stage == .actual }
            #expect(shifts.count == expected)
            #expect(shifts.allSatisfy { $0.timing.start != nil && $0.timing.end != nil })
        }
    }

    private let utc = WorkCalendar(timeZone: .gmt)
    private func day(_ year: Int, _ month: Int, _ day: Int) throws -> LocalDay {
        try #require(LocalDay(year: year, month: month, day: day))
    }

    @Test func nominalBoundarySurvivesASkippedDateInReportingAndNavigation() throws {
        let zone = "Pacific/Apia"
        let owner = WorkProfile(name: "Test", zone: zone)
        let skipped = try day(2011, 12, 30)
        #expect(throws: WorkCalendar.ResolutionError.nonexistentDay(skipped)) {
            try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .custom(first: skipped, last: skipped), payments: [])
        }
        let last = try day(2011, 12, 31)
        let stamp = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone))).dayInterval(on: last).start
        let schemes: [PayPeriodCalendar.Scheme] = [
            .custom(first: skipped, last: last), .monthly(startDay: 30),
            .repeatingDays(anchor: try day(2011, 12, 28), length: 2)
        ]
        for scheme in schemes {
            let calendar = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: scheme, payments: [])
            let period = try #require(try calendar.period(containing: stamp))
            #expect(period.first == skipped)
            let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: skipped, currency: try PayCurrency("RUB"))
            #expect(try bucket.resolve(in: calendar) == period)
            var book = PayBook(profile: owner.id)
            try book.append(.init(id: calendar.id, profile: owner.id, recorded: stamp, entry: .calendar(calendar, credit: .end)))
            let window = try PayWindow(profile: owner, book: book, request: .init(day: skipped), now: stamp)
            #expect(window.period == period)
            if let earlier = window.earlier {
                let previous = try PayWindow(profile: owner, book: book, request: .init(day: earlier), now: stamp)
                #expect(previous.later == skipped)
            }
        }
    }

    @Test func monthEndsDoNotDriftAndPaymentsAreSeparate() throws {
        let first = PayDueRule(id: UUID(), label: "A", date: .relative(to: .first, days: 14), reminder: nil)
        let time = try #require(WallTime(hour: 9, minute: 15))
        let second = PayDueRule(id: UUID(), label: "B", date: .month(of: .last, offset: 1, day: 5),
                                reminder: time)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 31),
                                             payments: [first, second])
        let stamp = try utc.dayInterval(on: day(2024, 2, 1)).start
        let jan = try #require(try calendar.period(containing: stamp))
        #expect(try jan.first == day(2024, 1, 31))
        #expect(try jan.last == day(2024, 2, 28))
        let feb = try #require(try calendar.period(containing: jan.range.end))
        #expect(try feb.first == day(2024, 2, 29))
        #expect(try feb.last == day(2024, 3, 30))
        #expect(try calendar.period(containing: feb.range.end)?.first == day(2024, 3, 31))
        let due = try calendar.dueDates(for: jan)
        #expect(try due.map(\.due) == [day(2024, 2, 14), day(2024, 3, 5)])
        #expect(due.first?.reminder == nil)
        let trigger = try #require(due.last?.reminder)
        #expect(utc.wallTime(at: trigger) == WallTime(hour: 9, minute: 15))
        let data = try JSONEncoder().encode(calendar)
        #expect(try ArchiveJSON.decode(PayPeriodCalendar.self, from: data) == calendar)
    }

    @Test func monthlyPayrollAndSpecialDaysUseTheExactCalendarDate() throws {
        let zone = "America/St_Johns"
        let book = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .monthly(startDay: 1), payments: [])
        let special = try day(2009, 10, 31)
        let anchor = try utc.dayInterval(on: day(2009, 11, 1)).start.addingTimeInterval(9000)
        let work = try #require(WorkInterval(start: anchor.addingTimeInterval(-60), end: anchor.addingTimeInterval(120)))
        let oct = try #require(try book.period(containing: work.end))
        let nov = try #require(try book.period(containing: anchor))
        #expect(oct.last == special && !oct.coverage.contains(anchor))
        #expect(nov.first == special.adding(days: 1) && !nov.coverage.contains(work.start))
        let currency = try PayCurrency("USD")
        let rate = try PayMoney(amount: PayNumber("60"), currency: currency)
        let base = UUID(), extra = UUID()
        let rules = try PayRules(currency: currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .stack, bases: [.init(id: base, formula: .hourly(rate))],
                                 additions: [.init(id: extra, formula: .premium(requiring: [.specialDay], rate: .hourly(rate)))],
                                 deductions: [])
        let v = PayTimeline.Version(id: UUID(), effective: oct.range.start, rules: rules, zone: zone,
                                    night: nil, specialDays: [special], labels: [.init(component: base, text: "Rate"),
                                                                              .init(component: extra, text: "Extra")])
        let history = try v.editorTimeline()
        for (period, expected) in [(oct, "4"), (nov, "1")] {
            let pages = try PayClock.project(in: period, timeline: history, work: [.init(interval: work, breaks: [])],
                                             eligibility: [:])
            let result = try PayCalculator(snapshot: v).calculate(PayFacts(segments: pages.flatMap(\.segments)))
            #expect(try result.net?.amount == PayNumber(expected))
        }
    }

    @Test func nightPayIncludesTheMinuteBeforeMidnightRollback() throws {
        let zone = "America/St_Johns"
        let book = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .monthly(startDay: 1), payments: [])
        let anchor = try utc.dayInterval(on: day(2009, 11, 1)).start.addingTimeInterval(9000)
        let work = try #require(WorkInterval(start: anchor, end: anchor.addingTimeInterval(60)))
        let period = try #require(try book.period(containing: anchor))
        let currency = try PayCurrency("USD")
        let rate = try PayMoney(amount: PayNumber("60"), currency: currency)
        let base = UUID(), extra = UUID()
        let rules = try PayRules(currency: currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .stack, bases: [.init(id: base, formula: .hourly(rate))],
                                 additions: [.init(id: extra, formula: .premium(requiring: [.night], rate: .hourly(rate)))],
                                 deductions: [])
        let night = try NightBand(start: #require(WallTime(hour: 0)), end: #require(WallTime(hour: 6)))
        let v = PayTimeline.Version(id: UUID(), effective: period.range.start, rules: rules, zone: zone,
                                    night: night, specialDays: [], labels: [.init(component: base, text: "Rate"),
                                                                           .init(component: extra, text: "Extra")])
        let pages = try PayClock.project(in: period, timeline: v.editorTimeline(),
                                         work: [.init(interval: work, breaks: [])], eligibility: [:])
        let result = try PayCalculator(snapshot: v).calculate(PayFacts(segments: pages.flatMap(\.segments)))
        #expect(try result.net?.amount == PayNumber("2"))
    }

    @Test func everyMonthlyStartSharesOneBoundaryAcrossYearAndLeapDay() throws {
        let reference = try utc.dayInterval(on: day(2023, 12, 31)).start
        for start in 1...31 {
            let book = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: start), payments: [])
            var cursor = reference
            for _ in 0..<16 {
                let period = try #require(try book.period(containing: cursor))
                let next = try #require(try book.period(containing: period.range.end))
                #expect(period.range.end == next.range.start)
                #expect(period.last.adding(days: 1) == next.first)
                #expect(try book.period(containing: cursor) == period)
                cursor = period.range.end
            }
        }
    }

    @Test func periodsUseCivilDaysBeforeTheAnchorAndAcrossDST() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = WorkCalendar(timeZone: zone)
        let anchor = try day(2024, 3, 11)
        let book = try PayPeriodCalendar(id: UUID(), zone: zone.identifier,
                                         scheme: .repeatingDays(anchor: anchor, length: 14), payments: [])
        let end = try clock.dayInterval(on: anchor).start
        let prior = try #require(try book.period(containing: end.addingTimeInterval(-1)))
        #expect(try prior.first == day(2024, 2, 26))
        #expect(prior.range.seconds == 335 * 3600)
        #expect(try book.period(containing: end)?.range.seconds == 336 * 3600)
        let fall = try clock.dayInterval(on: day(2024, 11, 3)).start
        #expect(try book.period(containing: fall)?.range.seconds == 337 * 3600)
    }

    @Test func customPeriodRejectsOutsideInstantsAndExposesBothOffsets() throws {
        let first = try day(2024, 11, 3)
        let last = try day(2024, 11, 5)
        let time = try #require(WallTime(hour: 1, minute: 30))
        let event = PayDueRule(id: UUID(), label: "A", date: .relative(to: .first, days: 0),
                               reminder: time)
        let zone = "America/New_York"
        let book = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .custom(first: first, last: last),
                                         payments: [event])
        let other = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: book.scheme, payments: [])
        let stamp = try utc.dayInterval(on: last).start
        let period = try #require(try book.period(containing: stamp))
        #expect(try book.period(containing: period.range.start.addingTimeInterval(-1)) == nil)
        #expect(try book.period(containing: period.range.end) == nil)
        let trigger = try #require(try book.dueDates(for: period).first)
        let a = try #require(trigger.reminder)
        let b = try #require(trigger.alternative)
        #expect(b.timeIntervalSince(a) == 3600)
        #expect(throws: PayPeriodCalendar.Problem.wrongPeriod) { try other.dueDates(for: period) }
    }

    @Test func halfHourFoldProvidesAnAlternativeReminder() throws {
        let date = try day(2024, 4, 7)
        let time = try #require(WallTime(hour: 1, minute: 45))
        let event = PayDueRule(id: UUID(), label: "A", date: .relative(to: .first, days: 0), reminder: time)
        let book = try PayPeriodCalendar(id: UUID(), zone: "Australia/Lord_Howe",
                                         scheme: .custom(first: date, last: date), payments: [event])
        let instant = try utc.dayInterval(on: date).start
        let period = try #require(try book.period(containing: instant))
        let due = try #require(try book.dueDates(for: period).first)
        let actual = try #require(due.reminder)
        #expect(due.alternative == actual.addingTimeInterval(1800))
    }

    @Test func gapAndDamagedConfigurationCannotProduceInventedReminders() throws {
        let date = try day(2024, 3, 10)
        let wall = try #require(WallTime(hour: 2, minute: 30))
        let gap = PayDueRule(id: UUID(), label: "Test", date: .relative(to: .last, days: 0), reminder: wall)
        let rule = PayPeriodCalendar.Scheme.custom(first: date, last: date)
        let book = try PayPeriodCalendar(id: UUID(), zone: "America/New_York", scheme: rule, payments: [gap])
        let instant = try utc.dayInterval(on: date).start.addingTimeInterval(43200)
        let period = try #require(try book.period(containing: instant))
        #expect(throws: WorkCalendar.ResolutionError.nonexistentTime(date, wall)) { try book.dueDates(for: period) }
        #expect(throws: PayPeriodCalendar.Problem.invalidPayment) {
            try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: rule, payments: [gap, gap])
        }
        for length in [0, -1, Int.max, Int.min] {
            #expect(throws: PayPeriodCalendar.Problem.invalidRule) {
                try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                      scheme: .repeatingDays(anchor: date, length: length), payments: [])
            }
        }
    }
}
