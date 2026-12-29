import Foundation
import Testing
@testable import Worktact

struct PayProjectionTests {
    private let profile = UUID()
    private let first = LocalDay(year: 2001, month: 1, day: 1)!
    private let currency = try! PayCurrency("RUB")

    private func at(_ hours: Int) -> Date {
        Date(timeIntervalSinceReferenceDate: Double(hours * 3600))
    }

    private func span(_ a: Int, _ b: Int) -> WorkInterval {
        WorkInterval(start: at(a), end: at(b))!
    }

    private func start(_ credit: PayCredit = .end) throws -> (PayBook, PayBucket) {
        var book = PayBook(profile: profile)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
            scheme: .repeatingDays(anchor: first, length: 2), payments: [])
        try book.append(.init(id: calendar.id, profile: profile, recorded: at(-1), entry: .calendar(calendar, credit: credit)))
        return (book, PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency))
    }

    @discardableResult
    private func add(_ rate: String, to book: inout PayBook, hour: Int = 0, salary: String? = nil,
                     premium: PayMark? = nil, piece: Bool = false, code: String = "RUB",
                     rejectNightOverlap: Bool = false, zone: String = "UTC", customNight: NightBand? = nil) throws -> UUID {
        let base = UUID(), additional = UUID(), identifier = UUID(), event = UUID()
        let unit = try PayCurrency(code)
        let amount = try PayMoney(amount: PayNumber(rate), currency: unit)
        var bases: [PayComponent<PayBase>] = [.init(id: base, formula: .hourly(amount))]
        if let salary {
            let full = try PayMoney(amount: PayNumber(salary), currency: unit)
            bases.append(.init(id: UUID(), formula: .salary(full, basis: .full)))
        }
        if piece {
            bases.append(.init(id: UUID(), formula: .piece(amount, unit: "Q")))
            bases.append(.init(id: UUID(), formula: .fixed(amount, basis: .perUnit("A"))))
        }
        var extras = [PayComponent<PayAddition>]()
        if let premium {
            extras.append(try .init(id: additional, formula: .premium(requiring: [premium],
                rate: .percent(PayNumber("20"), hourlyBase: base))))
        }
        if rejectNightOverlap {
            extras.append(try .init(id: UUID(), formula: .premium(requiring: [.night],
                rate: .percent(PayNumber("30"), hourlyBase: base))))
        }
        let rules = try PayRules(currency: unit, rounding: .init(scale: 2, mode: .nearestEven),
            overlap: rejectNightOverlap ? .reject : .stack, bases: bases, additions: extras, deductions: [])
        let labels = (bases.map(\.id) + extras.map(\.id)).map { PayTimeline.Version.Label(component: $0, text: "Line") }
        let band = NightBand(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!)
        let version = PayTimeline.Version(id: identifier, effective: at(hour), rules: rules, zone: zone,
                                          night: customNight ?? band, specialDays: [], labels: labels)
        let change = PayTimeline.Change(id: event, recorded: at(0), retiring: nil, replacement: version, historicalReason: nil)
        try book.append(.init(id: event, profile: profile, recorded: at(0), entry: .change(change)))
        return identifier
    }

    private func closed(_ a: Int, _ b: Int, _ link: String? = nil,
                        breaks: [PayClock.Rest] = []) -> PayWorkSource.Fact {
        .init(id: UUID(), link: link, stage: .closed(.init(interval: span(a, b), breaks: breaks)))
    }

    private func report(_ book: PayBook, _ bucket: PayBucket, now: Int,
                        facts: [PayWorkSource.Fact] = [], plans: [PayWorkSource.Plan] = []) throws -> PayProjection {
        try PayProjection(book: book, bucket: bucket,
                          source: .init(profile: profile, plans: plans, facts: facts), asOf: at(now))
    }

    @Test func workedOverridesItsPlanAndClosedWorkNeverReopens() throws {
        var (book, period) = try start()
        try add("350", to: &book, premium: .night)
        let plans = [PayWorkSource.Plan(link: "A", interval: span(20, 32)),
                     .init(link: "B", interval: span(33, 35)), .init(link: "C", interval: span(36, 40))]
        let rest = PayClock.Rest(interval: WorkInterval(start: at(24), end: at(24).addingTimeInterval(1800))!, paid: false)
        let active = PayWorkSource.Fact(id: UUID(), link: "A", stage: .active(start: at(20), expectedEnd: at(32),
                                                                              breaks: [rest]))
        let skip = PayWorkSource.Fact(id: UUID(), link: "B", stage: .cancelled)
        let open = try report(book, period, now: 26, facts: [active, skip], plans: plans)
        #expect(open.actual.estimate.gross?.amount.decimal == 2170)
        #expect(open.combined?.estimate.gross?.amount.decimal == 5950)
        #expect(open.remainingGross?.amount.decimal == 3780)
        let ended = try report(book, period, now: 26, facts: [closed(20, 26, "A", breaks: [rest]), skip], plans: plans)
        #expect(ended.remainingGross?.amount.decimal == 1400)
        let control = try report(book, period, now: 32, facts: [closed(20, 32, "A")])
        #expect(control.actual.estimate.gross?.amount.decimal == 4760)
        let corrected = try report(book, period, now: 32, facts: [closed(20, 32, "A", breaks: [rest])])
        #expect(corrected.actual.estimate.gross?.amount.decimal == 4550)
        #expect(corrected.actual.milliseconds == 41_400_000)
    }

    @Test func creditBelongsToOneSelectedVersionOnce() throws {
        for credit in [PayCredit.beginning, .end] {
            var (book, period) = try start(credit)
            try add("100", to: &book, salary: "500")
            try add("200", to: &book, hour: 10, salary: "800")
            let worked = [closed(8, 12), closed(16, 20)]
            let preview = try report(book, period, now: 22, facts: worked)
            #expect(preview.actual.estimate.gross?.amount.decimal == (credit == .beginning ? 1900 : 1400))
            #expect(preview.remainingGross?.amount.decimal == (credit == .beginning ? 0 : 800))
            let complete = try report(book, period, now: 48, facts: worked)
            #expect(complete.actual.estimate.gross?.amount.decimal == (credit == .beginning ? 1900 : 2200))
            #expect(complete.remainingGross?.amount.decimal == 0)
            #expect(complete.actual.milliseconds == 28_800_000)
        }
    }

    @Test func conflictingPlanDoesNotDestroyKnownActuals() throws {
        var (book, period) = try start()
        try add("30", to: &book)
        let entries = [closed(1, 4)]
        let plans = [PayWorkSource.Plan(link: "X", interval: span(12, 16)), .init(link: "Y", interval: span(15, 17))]
        let estimate = try report(book, period, now: 10, facts: entries, plans: plans)
        #expect(estimate.actual.hourlyAverage == 30)
        #expect(estimate.forecastOverlap && estimate.combined == nil && estimate.remainingGross == nil)
        #expect(throws: PayClock.Issue.overlappingInputs) {
            try report(book, period, now: 10, facts: entries + [closed(2, 3)])
        }
        #expect(throws: PayBook.Issue.duplicate) {
            try report(book, period, now: 10, facts: [closed(1, 2, "Z"), closed(2, 3, "Z")])
        }
    }

    @Test func unrelatedCurrenciesAndUncoveredHoursStaySeparate() throws {
        var (book, period) = try start()
        try add("30", to: &book, hour: 1)
        try add("12", to: &book, hour: 5, code: "EUR")
        let eur = try PayBucket(id: UUID(), calendar: period.calendar, first: first, currency: PayCurrency("EUR"))
        let worked = [closed(2, 8)]
        let rubReport = try report(book, period, now: 10, facts: worked)
        let eurReport = try report(book, eur, now: 10, facts: worked)
        #expect(rubReport.actual.estimate.gross?.amount.decimal == 90)
        #expect(eurReport.actual.estimate.gross?.amount.decimal == 36)
        let missing = try report(book, period, now: 10, facts: [closed(0, 4)])
        #expect(missing.actual.estimate.gross == nil && missing.actual.uncovered.seconds == 3600)
        #expect(try report(book, period, now: 10).actual.hourlyAverage == nil)
    }

    @Test func todayNeverPresentsAPastOrFutureOneOffStatementAsCurrent() throws {
        var (book, _) = try start()
        let user = WorkProfile(id: profile, name: "Test", zone: "UTC")
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .custom(first: first, last: first), payments: [])
        try book.append(.init(id: calendar.id, profile: profile, recorded: at(-1), entry: .calendar(calendar, credit: .end)))
        for hour in [-1, 0, 23, 24, 36] {
            let window = try PayWindow(profile: user, book: book, request: .init(), now: at(hour))
            #expect(window.calendar?.id == calendar.id)
            #expect(window.isCurrent(at: at(hour)) == (0..<24).contains(hour))
        }
    }

    @Test func overflowingReceiptRejectsAtomicallyOnWriteAndReplay() throws {
        for allocated in [false, true] {
            var (book, bucket) = try start()
            func event(_ text: String, _ code: String) throws -> PayEvent {
                let value = try PayMoney(amount: PayNumber(text), currency: PayCurrency(code))
                let split = allocated && code == "RUB"
                let payment = PaySettlement.Payment(id: UUID(), amount: value, allocations: split ? [bucket.id: value.amount] : [:])
                let receipt = PayEvent.Receipt(payment: payment, received: at(1), purpose: "Test", destinations: split ? [bucket] : [])
                return PayEvent(id: payment.id, profile: profile, recorded: at(1), entry: .receipt(receipt))
            }
            try book.append(event("999999999999999999", "RUB"))
            try book.append(event("1", "EUR"))
            let original = book
            let overflow = try event("1", "RUB")
            #expect(throws: PayError.precisionLimit) { try book.append(overflow) }
            #expect(book == original)
            #expect(throws: PayError.precisionLimit) { try PayBook(profile: profile, replay: original.history + [overflow]) }
            try book.append(event("0.99999999", "RUB"))
        }
    }

    @Test func receiptsAndAdjustmentsAreScopedAndReplayIsValidated() throws {
        var (book, period) = try start()
        try add("50", to: &book)
        let paid = try PayMoney(amount: PayNumber("150"), currency: currency)
        let payment = try PaySettlement.Payment(id: UUID(), amount: paid, allocations: [period.id: PayNumber("130")])
        let receipt = PayEvent.Receipt(payment: payment, received: at(1), purpose: "Partial", destinations: [period])
        let event = PayEvent(id: payment.id, profile: profile, recorded: at(2), entry: .receipt(receipt))
        #expect(try book.append(event))
        #expect(try !book.append(event))
        let delta = try PayMoney(amount: PayNumber("20"), currency: currency)
        let refund = PaySettlement.Adjustment(id: UUID(), period: period.id, amount: delta,
                                               direction: .increaseGross, reason: "Correction")
        try book.append(.init(id: refund.id, profile: profile, recorded: at(3),
                              entry: .adjustment(refund, date: at(3), destination: period)))
        let bytes = try JSONEncoder().encode(book.history)
        let replay = try PayBook(profile: profile, replay: JSONDecoder().decode([PayEvent].self, from: bytes))
        #expect(replay == book)
        #expect(throws: PayBook.Issue.invalidTime) { try report(replay, period, now: 0) }
        let summary = try report(replay, period, now: 4, facts: [closed(0, 2)])
        #expect(summary.actual.estimate.gross?.amount.decimal == 100)
        #expect(summary.actual.settlement.net?.amount.decimal == 120)
        #expect(summary.actual.settlement.balance?.amount.decimal == -10)
        #expect(summary.actual.settlement.unallocated.amount.decimal == 20)
        #expect(throws: PayBook.Issue.duplicate) { try PayBook(profile: profile, replay: book.history + [event]) }
        #expect(throws: PayBook.Issue.wrongProfile) { try PayBook(profile: UUID(), replay: book.history) }
        let wrong = PayBucket(id: UUID(), calendar: period.calendar, first: first, currency: currency)
        #expect(throws: PayBook.Issue.unknownPeriod) { try report(replay, wrong, now: 4) }
    }

    @Test func incompatibleFuturePremiumsPreserveKnownEarnings() throws {
        var (book, period) = try start()
        let id = try add("100", to: &book, premium: .overtime, rejectNightOverlap: true)
        let input = PayInputs(version: id, fields: [.afterPaidMilliseconds(3_600_000)])
        try book.append(.init(id: UUID(), profile: profile, recorded: at(12),
                              entry: .factors(input, destination: period, replacing: nil)))
        let value = try report(book, period, now: 13, facts: [closed(10, 11)],
                               plans: [.init(link: "Night", interval: span(22, 23))])
        #expect(value.actual.settlement.gross?.amount.decimal == 100)
        #expect(value.combined == nil && value.remainingGross == nil)
        guard case let .calculation(.overlappingPremiums(conflicts)) = value.forecastIssue else {
            Issue.record("Expected an explicit forecast error")
            return
        }
        #expect(conflicts.count == 2)
        #expect(throws: PayError.self) {
            try report(book, period, now: 24, facts: [closed(10, 11), closed(22, 23)])
        }
    }

    @Test func missingNightBoundaryInFutureCannotHideAmountsAlreadyEarned() throws {
        let zone = "Europe/Berlin"
        let first = LocalDay(year: 2024, month: 3, day: 31)!
        var book = PayBook(profile: profile)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: zone, scheme: .custom(first: first, last: first), payments: [])
        try book.append(.init(id: calendar.id, profile: profile, recorded: at(-1), entry: .calendar(calendar, credit: .end)))
        let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency)
        let start = WallTime(hour: 2, minute: 30)!
        try add("100", to: &book, premium: .night, zone: zone, customNight: NightBand(start: start, end: WallTime(hour: 5)!))
        let day = try book.period(for: bucket).range.start
        let hour = Int(day.timeIntervalSinceReferenceDate / 3600)
        let result = try report(book, bucket, now: hour + 1, facts: [closed(hour, hour + 1)],
                                plans: [.init(link: "Future", interval: span(hour + 2, hour + 3))])
        #expect(result.actual.settlement.gross?.amount.decimal == 100)
        #expect(result.forecastIssue == .calendar(.nonexistentTime(first, start)))
    }

    @Test func quantitiesRemainMissingUntilExplicitAndOldInputsCannotOverwrite() throws {
        var (book, period) = try start()
        let version = try add("10", to: &book, piece: true)
        let entries = [closed(2, 4)]
        let unknown = try report(book, period, now: 7, facts: entries)
        #expect(unknown.actual.estimate.gross == nil)
        let input = try PayInputs(version: version, fields: [.quantity("Q", earned: PayNumber("4.5"), remaining: nil),
                                                             .units("A", earned: [UUID()], remaining: [])])
        let update = PayEvent(id: UUID(), profile: profile, recorded: at(7),
                              entry: .factors(input, destination: period, replacing: nil))
        try book.append(update)
        let current = try report(book, period, now: 7, facts: entries)
        #expect(current.actual.estimate.gross?.amount.decimal == 75)
        #expect(current.combined?.estimate.gross == nil)
        let ended = try report(book, period, now: 48, facts: entries)
        #expect(ended.combined?.estimate.gross?.amount.decimal == 75)
        #expect(ended.remainingGross?.amount.decimal == 0)
        let next = PayEvent(id: UUID(), profile: profile, recorded: at(8), entry: update.entry)
        let original = book
        #expect(throws: PayBook.Issue.stale) { try book.append(next) }
        #expect(book == original)
    }

    @Test func overtimeThresholdUsesPaidHoursOnly() throws {
        var (book, period) = try start()
        let version = try add("60", to: &book, premium: .overtime)
        let work = [closed(1, 5, breaks: [.init(interval: span(2, 3), paid: false)]), closed(8, 11)]
        let unknown = try report(book, period, now: 12, facts: work)
        #expect(unknown.actual.estimate.gross == nil && unknown.actual.missingEligibility.contains(.overtime))
        #expect(unknown.actual.estimate.base?.amount.decimal == 360)
        let fourPaidHours: Int64 = 14_400_000
        let input = PayInputs(version: version, fields: [.afterPaidMilliseconds(fourPaidHours)])
        try book.append(.init(id: UUID(), profile: profile, recorded: at(7),
                              entry: .factors(input, destination: period, replacing: nil)))
        let current = try report(book, period, now: 12, facts: work)
        #expect(current.actual.estimate.gross?.amount.decimal == 384)
        #expect(current.actual.milliseconds == 21_600_000)
    }

    @Test func unitIdentityCannotPayTwiceAcrossRateChange() throws {
        var (book, period) = try start()
        let first = try add("10", to: &book, piece: true)
        let second = try add("20", to: &book, hour: 15, piece: true)
        let unit = UUID()
        func record(_ version: UUID, _ units: [UUID], replacing: UUID? = nil) -> PayEvent {
            let input = PayInputs(version: version, fields: [.units("A", earned: units, remaining: [])])
            return PayEvent(id: UUID(), profile: profile, recorded: at(18),
                            entry: .factors(input, destination: period, replacing: replacing))
        }
        let earlier = record(first, [unit])
        try book.append(earlier)
        let snapshot = book
        #expect(throws: PayBook.Issue.duplicate) { try book.append(record(second, [unit])) }
        #expect(book == snapshot)
        try book.append(record(first, [], replacing: earlier.id))
        try book.append(record(second, [unit]))
        #expect(try PayBook(profile: profile, replay: book.history) == book)
    }

    @Test func futurePieceRateCannotInvalidateOrCreateExistingEarnings() throws {
        var (book, period) = try start()
        try add("100", to: &book)
        let version = try add("7", to: &book, hour: 15, piece: true)
        let earned = try report(book, period, now: 5, facts: [closed(1, 3)])
        #expect(earned.actual.settlement.gross?.amount.decimal == 200)
        #expect(earned.combined?.settlement.gross == nil)
        let early = try PayInputs(version: version, fields: [.quantity("Q", earned: PayNumber("10"), remaining: nil)])
        let event = PayEvent(id: UUID(), profile: profile, recorded: at(4),
                             entry: .factors(early, destination: period, replacing: nil))
        let previous = book
        #expect(throws: PayBook.Issue.invalidTime) { try book.append(event) }
        #expect(book == previous)
    }

    @Test func retiredRuleReleasesUnitsWithoutRewritingHistory() throws {
        var (book, period) = try start()
        let old = try add("1", to: &book, piece: true)
        let replacement = try add("2", to: &book, hour: 3, piece: true)
        let identity = UUID()
        func posting(_ version: UUID) -> PayEvent {
            let data = PayInputs(version: version, fields: [.units("A", earned: [identity], remaining: [])])
            return PayEvent(id: UUID(), profile: profile, recorded: at(4),
                            entry: .factors(data, destination: period, replacing: nil))
        }
        let original = posting(old)
        try book.append(original)
        let retired = PayTimeline.Change(id: UUID(), recorded: at(4), retiring: old,
                                         replacement: nil, historicalReason: "Replace")
        try book.append(.init(id: retired.id, profile: profile, recorded: retired.recorded, entry: .change(retired)))
        try book.append(posting(replacement))
        #expect(book.history.contains(original))
        #expect(try PayBook(profile: profile, replay: book.history) == book)
    }

    @Test func onlyOverlapInsideTheChosenPeriodBlocksItsForecast() throws {
        var (book, period) = try start()
        try add("50", to: &book)
        let planned = [PayWorkSource.Plan(link: "X", interval: span(47, 51)),
                       .init(link: "Y", interval: span(50, 53))]
        let prior = [closed(-6, -1), closed(-3, 1)]
        let value = try report(book, period, now: 3, facts: prior, plans: planned)
        #expect(value.actual.settlement.gross?.amount.decimal == 50)
        #expect(!value.forecastOverlap && value.remainingGross?.amount.decimal == 50)
    }

    @Test func nextPeriodHasOnlyRemainingGrossBeforeItBegins() throws {
        var (book, period) = try start()
        let next = PayBucket(id: UUID(), calendar: period.calendar, first: first.adding(days: 2)!, currency: currency)
        #expect(try report(book, next, now: 47).actual.settlement.gross == nil)
        try add("100", to: &book)
        for time in [47, 48] {
            let preview = try report(book, next, now: time, plans: [.init(link: "Next", interval: span(50, 52))])
            #expect(preview.actual.settlement.gross?.amount.decimal == 0)
            #expect(preview.remainingGross?.amount.decimal == 200)
        }
    }

    @Test func identicalWindowsRequireTheCorrectMarkPositionAndUnchangedSelection() {
        let intervals = (0..<3).map { _ in PayFactorsDraft.Range(start: at(2), end: at(4)) }
        let selected = intervals[1]
        let key = PayMark.custom("Overtime")
        let base = PayFactorsDraft.Row(key: .eligibility(key), mode: .windows, periods: intervals)
        var row = base
        row.removeWindow(selected, at: 1, for: .overtime)
        row.removeWindow(selected, at: 0, for: key)
        row.removeWindow(selected, at: -1, for: key)
        row.removeWindow(selected, at: 3, for: key)
        #expect(row == base)

        row.periods[1].end = at(5)
        row.removeWindow(selected, at: 1, for: key)
        #expect(row.periods.count == 3 && row.periods[1].end == at(5))
        row = base
        row.mode = .entire
        row.removeWindow(selected, at: 1, for: key)
        #expect(row.periods == intervals)
        row.mode = .windows
        row.removeWindow(selected, at: 1, for: key)
        row.removeWindow(selected, at: 1, for: key)
        #expect(row.periods == [intervals[0], intervals[2]])
    }

    @Test func changingOneShareFieldKeepsExactMinutesAndInheritedWindows() throws {
        var (book, period) = try start()
        let id = try add("100", to: &book, premium: .overtime, piece: true)
        let old = PayInputs(version: id, fields: [.eligible(.overtime, [span(0, 24)])])
        let event = PayEvent(id: UUID(), profile: profile, recorded: at(0),
                             entry: .factors(old, destination: period, replacing: nil))
        try book.append(event)
        try add("200", to: &book, hour: 15)
        let view = try report(book, period, now: 1)
        var draft = try PayFactorsDraft(component: #require(view.actual.components.first), stored: old)
        let index = try #require(draft.rows.firstIndex { $0.key == .quantity("Q") })
        draft.rows[index].actual = "2"
        let new = try draft.validated()
        try book.append(.init(id: UUID(), profile: profile, recorded: at(1),
                              entry: .factors(new, destination: period, replacing: event.id)))
        #expect(new.fields.contains(.eligible(.overtime, [span(0, 24)])))
        let wider = PayInputs(version: id, fields: [.eligible(.overtime, [span(0, 30)])])
        #expect(throws: PayBook.Issue.invalidInputs) {
            try wider.validate(version: draft.version, coverage: draft.coverage, previous: old)
        }
        let original = PayFactorsDraft.Row(key: .share(.actualMilliseconds), actual: "0.016666666666666666",
                                           future: "0.03333333333333333", target: "1")
        var row = original
        row.future = "0.5"
        let stored = try PayInputs.Input.share(.actualMilliseconds, earned: PayNumber("60000"),
                                               projected: PayNumber("120000"), target: PayNumber("3600000"))
        let changed = try row.input(in: draft.coverage, original: original, previous: stored)
        #expect(try changed == .share(.actualMilliseconds, earned: PayNumber("60000"),
                                      projected: PayNumber("1800000"), target: PayNumber("3600000")))
    }

    @Test func statementPreservesUnknownInputsAndEscapesShiftAndProfileLabels() throws {
        var (book, period) = try start()
        try add("350", to: &book, premium: .night)
        let entry = closed(20, 32, "A", breaks: [.init(interval: span(22, 23), paid: false)])
        let source = PayWorkSource(profile: profile, plans: [.init(link: "A", interval: span(20, 33))], facts: [entry])
        let result = try PayStatement(book: book, bucket: period, name: "=3+1", source: source,
                                      labels: [.fact(entry.id): "\t@A,\"B\""], asOf: at(32))
        let actual = result.rows.filter { $0.stage == .actual }
        #expect(actual.first { $0.kind == .gross }?.amount?.decimal == 4340)
        #expect(actual.first { $0.kind == .addition }?.value?.decimal == 25_200_000)
        #expect(actual.first { $0.kind == .unpaidBreak }?.value?.decimal == 3_600_000)
        #expect(actual.first { $0.kind == .paidTime }?.value?.decimal == 39_600_000)
        #expect(result.rows.filter { $0.stage == .plan && $0.kind == .shift }.count == 1)
        #expect(!result.rows.contains { $0.stage == .remainingForecast && $0.kind == .shift })
        var data = Data()
        try result.csv { data.append($0) }
        let file = String(decoding: data, as: UTF8.self)
        #expect(file.contains("\"'=3+1\"") && file.contains("\"'\t@A,\"\"B\"\"\""))
        #expect(file.contains("\"combinedForecast\"") && file.contains("\"RUB\""))
        try add("300", to: &book, hour: 25, piece: true)
        let incomplete = try PayStatement(book: book, bucket: period, name: "A", source: source, labels: [:], asOf: at(32))
        #expect(incomplete.rows.contains { $0.kind == .gross && $0.incomplete && $0.amount == nil })
        #expect(incomplete.rows.contains { $0.kind == .base && $0.customUnit && $0.unit == "Q" })
        #expect(!incomplete.rows.contains { $0.kind == .shift && $0.customUnit })
    }

    @Test func browsingDoesNotRegisterPeriodsAndCommittedPaymentsKeepIdentity() throws {
        var user = WorkProfile(id: profile, name: "A", zone: "UTC")
        user.revision = 1
        var (book, _) = try start()
        try add("350", to: &book, premium: .night)
        let entries = [closed(20, 32)]
        let read: (PayPeriodCalendar.Period) throws -> (PayWorkSource, [PayWorkSource.Origin: String]) = { _ in
            (PayWorkSource(profile: profile, plans: [], facts: entries), [:])
        }
        let page = try PayPage(profile: user, book: book, workRevision: 1, request: .init(), now: at(33), read: read)
        let key = try #require(page.window.bucket)
        #expect(page.window.choices.count == 3 && book.buckets.isEmpty)
        #expect(try page.window.postingOptions(book: book, locale: Locale(identifier: "ru_RU")).count == 3)
        #expect(try page.projection().actual.settlement.net?.amount.decimal == 4760)
        let paid = try PayNumber("5000")
        let receipt = PaySettlement.Payment(id: UUID(), amount: PayMoney(amount: paid, currency: currency),
                                            allocations: [key.id: paid])
        try book.append(page.receipt(receipt, received: at(34), purpose: "A", recorded: at(34)))
        let next = try PayPage(profile: user, book: book, workRevision: 1, request: .init(), now: at(35), read: read)
        #expect(next.window.bucket == key && next.revision != page.revision)
        #expect(try next.projection().actual.settlement.balance?.amount.decimal == -240)
        #expect(try next.report().rows.contains { $0.kind == .receipt && $0.amount == paid })
        #expect(throws: PayBook.Issue.wrongCurrency) {
            try PayWindow(profile: user, book: book, request: .init(currency: "EUR"), now: at(36))
        }
        let other = PayWorkSource(profile: UUID(), plans: [], facts: [])
        #expect(throws: PayBook.Issue.wrongProfile) {
            try PayPage(profile: user, book: book, workRevision: 1, request: .init(), now: at(35)) { _ in (other, [:]) }
        }
    }

    @Test func firstHistoricalRateCanReadHoursBeforeChoosingCurrency() throws {
        let user = WorkProfile(id: profile, name: "A", zone: "UTC")
        let (book, _) = try start()
        let fact = closed(1, 3)
        let page = try PayPage(profile: user, book: book, workRevision: 1, request: .init(), now: at(4)) { _ in
            (PayWorkSource(profile: profile, plans: [], facts: [fact]), [:])
        }
        #expect(page.window.currency == nil)
        #expect(page.work.facts.first?.id == fact.id)
    }

    @Test func registeredPeriodKeepsCurrentWorkAndArchivedHistoryReadOnly() throws {
        var user = WorkProfile(id: profile, name: "A", zone: "UTC")
        var (book, bucket) = try start()
        try add("100", to: &book)
        let paid = try PayNumber("10")
        let receipt = PaySettlement.Payment(id: UUID(), amount: PayMoney(amount: paid, currency: currency),
                                            allocations: [bucket.id: paid])
        let record = PayEvent.Receipt(payment: receipt, received: at(4), purpose: "A", destinations: [bucket])
        try book.append(.init(id: receipt.id, profile: profile, recorded: at(4), entry: .receipt(record)))
        func page(_ end: Int) throws -> PayPage {
            try PayPage(profile: user, book: book, workRevision: Int64(end), request: .init(), now: at(5)) { _ in
                (PayWorkSource(profile: profile, plans: [], facts: [closed(1, end)]), [:])
            }
        }
        let before = try page(3)
        let updated = try page(2)
        #expect(before.window.bucket == updated.window.bucket)
        #expect(before.readID != updated.readID)
        #expect(try PayAttribution(page: before).rows.first?.timedGross?.amount.decimal == 200)
        #expect(try PayAttribution(page: updated).rows.first?.timedGross?.amount.decimal == 100)
        let foreign = try PayMoney(amount: paid, currency: PayCurrency("EUR"))
        let delta = PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: foreign,
                                             direction: .increaseGross, reason: "A")
        #expect(throws: PayBook.Issue.wrongCurrency) { try updated.adjustment(delta, date: at(4), recorded: at(5)) }
        user.archived = true
        let archived = try page(2)
        #expect(try archived.projection().actual.settlement.balance?.amount.decimal == 90)
        #expect(try !archived.report().rows.isEmpty)
        #expect(throws: PayBook.Issue.wrongProfile) {
            try archived.receipt(receipt, received: at(4), purpose: "A", recorded: at(5))
        }
    }

    @Test(arguments: [PayCredit.beginning, .end])
    func archiveKeepsActualSalaryButOmitsFuturePlannedHoursAndForecasts(_ credit: PayCredit) throws {
        var user = WorkProfile(id: profile, name: "A", zone: "UTC")
        var (book, _) = try start(credit)
        try add("350", to: &book, salary: "10")
        func page() throws -> PayPage {
            let gaps: [ProfileArchiveGap] = user.archived ? [.init(start: at(5), end: nil)] : []
            return try PayPage(profile: user, book: book, workRevision: 1, request: .init(), now: at(5), archiveGaps: gaps) { _ in
                (PayWorkSource(profile: profile, plans: [.init(link: "A", interval: span(8, 16))],
                               facts: [closed(1, 3)]), [:])
            }
        }
        let live = try page().projection()
        let due: Decimal = credit == .beginning ? 710 : 700
        #expect(live.actual.settlement.gross?.amount.decimal == due)
        #expect(live.combined?.settlement.gross?.amount.decimal == 3510)
        #expect(live.remainingGross?.amount.decimal == 3510 - due)
        user.archived = true
        let archive = try page()
        let history = try archive.projection()
        #expect(history.actual.settlement.gross?.amount.decimal == due)
        #expect(history.combined == nil && history.remainingGross == nil && history.forecastIssue == .archived)
        let statement = try archive.report()
        #expect(!statement.rows.isEmpty)
        #expect(statement.rows.allSatisfy { $0.stage == .actual })
    }

    @Test func factorDraftRetainsIDsAndUntouchedSubsecondThreshold() throws {
        var (book, period) = try start()
        let id = try add("10", to: &book, premium: .overtime, piece: true)
        let projection = try report(book, period, now: 3)
        let line = try #require(projection.actual.components.first)
        let key = UUID()
        let before = PayInputs(version: id, fields: [
            .units("A", earned: [key], remaining: []), .afterPaidMilliseconds(1)
        ])
        var draft = PayFactorsDraft(component: line, stored: before)
        let row = try #require(draft.rows.firstIndex { $0.key == .quantity("Q") })
        draft.rows[row].actual = "1,20"
        draft.rows[row].future = "0"
        let result = try draft.validated()
        #expect(result.units == [key])
        #expect(result.fields.contains(.afterPaidMilliseconds(1)))
        #expect(try result.fields.contains(.quantity("Q", earned: PayNumber("1.20"), remaining: .zero)))
        draft.rows[row].actual = "-1"
        #expect(throws: PayDraftIssue.number) { try draft.validated() }
    }
}
