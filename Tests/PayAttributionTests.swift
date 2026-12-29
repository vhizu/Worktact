import Foundation
import Testing
@testable import Worktact

struct PayAttributionTests {
    private let first = LocalDay(year: 2001, month: 1, day: 1)!
    private let currency = try! PayCurrency("RUB")
    private let hour: Int64 = 3_600_000

    private func at(_ hours: Double) -> Date { Date(timeIntervalSinceReferenceDate: hours * 3600) }

    private func span(_ start: Double, _ end: Double) -> WorkInterval {
        WorkInterval(start: at(start), end: at(end))!
    }

    private func closed(_ span: WorkInterval, rests: [PayClock.Rest] = []) -> PayWorkSource.Fact {
        .init(id: UUID(), link: nil, stage: .closed(.init(interval: span, breaks: rests)))
    }

    private func money(_ text: String) throws -> PayMoney {
        try PayMoney(amount: PayNumber(text), currency: currency)
    }

    private func version(_ rate: String?, from date: Date? = nil, marks: [PayMark] = [],
                         zone: String = "UTC", special: Set<LocalDay> = [], extras: Bool = false,
                         priority: Bool = false) throws -> PayTimeline.Version {
        let hourly = UUID()
        var base: [PayComponent<PayBase>] = []
        if let rate { base.append(try .init(id: hourly, formula: .hourly(money(rate)))) }
        var added: [PayComponent<PayAddition>] = try marks.map { mark in
            let price: PayPremium = mark == .specialDay
                ? .hourly(try money("60")) : .percent(try PayNumber("20"), hourlyBase: hourly)
            return .init(id: UUID(), formula: .premium(requiring: [mark], rate: price))
        }
        let overlap: PayOverlap = priority ? .highestFirst(added.map(\.id)) : .stack
        if extras {
            base.append(try .init(id: UUID(), formula: .salary(money("500"), basis: .full)))
            base.append(try .init(id: UUID(), formula: .piece(money("5"), unit: "Q")))
            added.append(try .init(id: UUID(), formula: .fixed(money("10"), basis: .period(.full))))
            added.append(try .init(id: UUID(), formula: .percent(PayNumber("10"), of: .grossSoFar)))
        }
        let rules = try PayRules(currency: currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: overlap, bases: base, additions: added, deductions: [])
        let labels = (base.map(\.id) + added.map(\.id)).map { PayTimeline.Version.Label(component: $0, text: "Test") }
        return .init(id: UUID(), effective: date ?? at(0), rules: rules, zone: zone,
                     night: .init(start: WallTime(hour: 22)!, end: WallTime(hour: 6)!),
                     specialDays: special, labels: labels)
    }

    private func report(_ versions: [PayTimeline.Version], facts: [PayWorkSource.Fact],
                        names: [UUID: String] = [:], inputs: [PayInputs] = [],
                        zone: String = "UTC", day: LocalDay? = nil, now: Date? = nil, correction: Bool = false)
        throws -> PayAttribution {
        let start = day ?? first
        let finish = now ?? at(48)
        let profile = WorkProfile(name: "Test", zone: "UTC")
        var book = PayBook(profile: profile.id)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: zone,
            scheme: .custom(first: start, last: #require(start.adding(days: 1))), payments: [])
        let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: start, currency: currency)
        let recorded = at(-1)
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: recorded,
                              entry: .calendar(calendar, credit: .beginning)))
        for item in versions {
            let event = PayTimeline.Change(id: UUID(), recorded: recorded, retiring: nil,
                                           replacement: item, historicalReason: nil)
            try book.append(.init(id: event.id, profile: profile.id, recorded: recorded, entry: .change(event)))
        }
        for input in inputs {
            try book.append(.init(id: UUID(), profile: profile.id, recorded: finish,
                                  entry: .factors(input, destination: bucket, replacing: nil)))
        }
        if correction {
            let delta = try PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: money("15"),
                                                     direction: .reduceGross, reason: "Correction")
            try book.append(.init(id: delta.id, profile: profile.id, recorded: finish,
                                  entry: .adjustment(delta, date: finish, destination: bucket)))
        }
        let page = try PayPage(profile: profile, book: book, workRevision: 1, request: PayRequest(), now: finish) { _ in
            let labels = Dictionary(uniqueKeysWithValues: names.map { (PayWorkSource.Origin.fact($0.key), $0.value) })
            return (PayWorkSource(profile: profile.id, plans: [], facts: facts), labels)
        }
        let projection = try page.projection()
        let result = try PayAttribution(page: page)
        #expect(result.rows.reduce(Int64(0)) { $0 + $1.milliseconds } == projection.actual.milliseconds)
        if let gross = projection.actual.settlement.gross {
            var total = try #require(result.nonTimedGross).amount
            for row in result.rows {
                let timed = try #require(row.timedGross)
                #expect(timed.currency == currency)
                total = try total.adding(timed.amount)
            }
            #expect(total == gross.amount)
        } else {
            #expect(result.nonTimedGross == nil)
        }
        return result
    }

    private func income(_ versions: [PayTimeline.Version], active: PayWorkSource.Fact,
                        prior: [PayWorkSource.Fact] = [], now: Date, staleRead: Bool = false,
                        inputs: [PayInputs] = []) async throws -> PayToday {
        let profile = WorkProfile(name: "Sample", zone: "UTC")
        var book = PayBook(profile: profile.id)
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC",
                                              scheme: .repeatingDays(anchor: first, length: 1), payments: [])
        let recorded = at(-1)
        try book.append(.init(id: calendar.id, profile: profile.id, recorded: recorded,
                              entry: .calendar(calendar, credit: .beginning)))
        for item in versions {
            let event = PayTimeline.Change(id: UUID(), recorded: recorded, retiring: nil,
                                           replacement: item, historicalReason: nil)
            try book.append(.init(id: event.id, profile: profile.id, recorded: recorded, entry: .change(event)))
        }
        let bucket = PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency)
        for input in inputs {
            try book.append(.init(id: UUID(), profile: profile.id, recorded: now,
                                  entry: .factors(input, destination: bucket, replacing: nil)))
        }
        let ledger = book
        @Sendable func load(_ request: PayRequest, revision: Int64) throws -> PayPage {
            try PayPage(profile: profile, book: ledger, workRevision: revision, request: request, now: now) { _ in
                (PayWorkSource(profile: profile.id, plans: [], facts: prior + [active]), [:])
            }
        }
        return try await PayToday.prepare(load(.init(), revision: 5), shift: active.id) { owner, request in
            #expect(owner == profile.id && request.calendar == calendar.id)
            #expect(request.valuation == now)
            return try load(request, revision: staleRead ? 6 : 5)
        }
    }

    @Test func todayOnlyCreditsSelectedElapsedTimeAndKeepsOvertimeFromEarlierWork() async throws {
        let rule = try version("100", marks: [.overtime])
        let input = PayInputs(version: rule.id, fields: [.afterPaidMilliseconds(3 * hour)])
        let rest = PayClock.Rest(interval: span(4, 5), paid: false)
        let active = PayWorkSource.Fact(id: UUID(), link: nil,
                                        stage: .active(start: at(3), expectedEnd: at(10), breaks: [rest]))
        let result = try await income([rule], active: active, prior: [closed(span(0, 2))], now: at(6), inputs: [input])
        #expect(try result.shift == .time([money("220")], otherComponents: false))
        #expect(try result.value?.actual.settlement.gross == money("420"))
        let wrong = try await PayToday.prepare(result.page, shift: UUID()) { _, _ in throw PayBook.Issue.stale }
        #expect(wrong.shift == .unavailable)
        let idle = try await PayToday.prepare(result.page, shift: nil) { _, _ in throw PayBook.Issue.stale }
        #expect(idle.shift == nil)
    }

    @Test func todayCrossesMidnightWithoutUsingAnotherRevisionOrForecast() async throws {
        let rate = try version("100", marks: [.night])
        let active = PayWorkSource.Fact(id: UUID(), link: nil,
                                        stage: .active(start: at(22), expectedEnd: at(31), breaks: []))
        let result = try await income([rate], active: active, now: at(26))
        #expect(try result.shift == .time([money("480")], otherComponents: false))
        #expect(try result.value?.actual.settlement.gross == money("240"))
        let stale = try await income([rate], active: active, now: at(26), staleRead: true)
        #expect(stale.shift == .unavailable)
    }

    @Test func todaySeparatesCurrencyChangesWithinOneShift() async throws {
        let usd = try PayMoney(amount: PayNumber("8"), currency: PayCurrency("USD"))
        let base = PayComponent<PayBase>(id: UUID(), formula: .hourly(usd))
        let rules = try PayRules(currency: usd.currency, rounding: .init(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: [base], additions: [], deductions: [])
        let later = PayTimeline.Version(id: UUID(), effective: at(4), rules: rules, zone: "UTC", night: nil,
                                        specialDays: [], labels: [.init(component: base.id, text: "Sample")])
        let active = PayWorkSource.Fact(id: UUID(), link: nil,
                                        stage: .active(start: at(2), expectedEnd: nil, breaks: []))
        let result = try await income([version("10"), later], active: active, now: at(5))
        #expect(try result.shift == .time([money("20"), usd], otherComponents: false))
    }

    @Test func todayDoesNotAllocatePeriodPayOrSubstituteZeroForMissingInputs() async throws {
        let active = PayWorkSource.Fact(id: UUID(), link: nil, stage: .active(start: at(1), expectedEnd: nil, breaks: []))
        let piece = try await income([version(nil, extras: true)], active: active, now: at(3))
        #expect(piece.shift == .periodOnly)
        let mixed = try await income([version("10", extras: true)], active: active, now: at(3))
        #expect(try mixed.shift == .time([money("20")], otherComponents: true))
        let gap = try await income([version("10", from: at(2))], active: active, now: at(3))
        #expect(gap.shift == .unavailable)
        let pending = try await income([version("10", marks: [.overtime])], active: active, now: at(3))
        #expect(pending.shift == .unavailable)
        let paused = PayWorkSource.Fact(id: UUID(), link: nil,
                                        stage: .active(start: at(1), expectedEnd: nil,
                                                       breaks: [.init(interval: span(1, 3), paid: false)]))
        let rest = try await income([version("10")], active: paused, now: at(3))
        #expect(rest.shift == .noPaidTime)
    }

    @Test func namesAreNotIdentitiesAndDifferentVersionsCanShareOneType() throws {
        let a = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001")!
        let b = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000002")!
        let v1 = UUID(), v2 = UUID(), other = UUID()
        let types = [v1: a, v2: a, other: b]
        var facts = [closed(span(1, 2)), closed(span(2, 4)), closed(span(5, 6)), closed(span(7, 8))]
        facts[0].shiftType = .resolve(v1, types: types)
        facts[1].shiftType = .resolve(other, types: types)
        facts[2].shiftType = .resolve(v2, types: types)
        let names = [facts[0].id: "X", facts[1].id: "X", facts[2].id: " x ", facts[3].id: "X"]
        let result = try report([version("100")], facts: facts, names: names)
        let groups = Dictionary(grouping: result.rows, by: \.shiftType)
        #expect(groups.count == 3)
        #expect(groups[.type(a)]?.count == 2)
        #expect(groups[.type(b)]?.first?.timedGross?.amount.decimal == 200)
        #expect(groups[.untyped]?.first?.timedGross?.amount.decimal == 100)
        let titles = result.typeNames(reserving: "None")
        #expect(titles[.untyped] == "None")
        #expect(titles[.type(a)] == "#" + a.uuidString + " ·  x ")
        #expect(titles[.type(b)] == "#" + b.uuidString + " · X")
        #expect(PayShiftIdentity.resolve(a, types: [:]) != .type(a))
    }

    @Test func invisibleCharactersCannotMergeOrHideGroupNames() throws {
        let labels = ["Night", "Ni\u{200B}ght", "\u{2800}", "No\u{200B}ne", "None"]
        var facts = [closed(span(1, 2)), closed(span(2, 3)), closed(span(3, 4)), closed(span(4, 5)), closed(span(5, 6))]
        for index in 0..<4 { facts[index].shiftType = .type(UUID()) }
        let names = Dictionary(uniqueKeysWithValues: zip(facts.map(\.id), labels))
        let result = try report([version("100")], facts: facts, names: names)
        let titles = result.typeNames(reserving: "None")
        let visible = Set(titles.values.map(DisplayLabel.normalized))
        #expect(visible.count == 5 && !visible.contains("") && titles[.untyped] == "None")
    }

    @Test func controlAndUnpaidBreakAcrossNight() throws {
        let rule = try version("350", marks: [.night])
        let work = span(20, 32)
        let paid = PayClock.Rest(interval: span(21, 22), paid: true)
        let full = try report([rule], facts: [closed(work, rests: [paid])])
        #expect(full.rows.map(\.day) == [first, first.adding(days: 1)!])
        #expect(full.rows.map(\.milliseconds) == [4 * hour, 8 * hour])
        #expect(try full.rows.map(\.timedGross) == [money("1540"), money("3220")])
        let unpaid = PayClock.Rest(interval: span(24, 24.5), paid: false)
        let shorter = try report([rule], facts: [closed(work, rests: [paid, unpaid])])
        #expect(try shorter.rows.map(\.timedGross) == [money("1540"), money("3010")])
        #expect(try shorter.nonTimedGross == money("0"))
    }

    @Test func overtimeUsesEveryPaidHourAcrossBreaksAndDifferentTypes() throws {
        let rule = try version("60", marks: [.overtime])
        let a = closed(span(1, 5), rests: [.init(interval: span(2, 3), paid: false)])
        let b = closed(span(8, 11))
        let c = closed(span(12, 13))
        let input = PayInputs(version: rule.id, fields: [.afterPaidMilliseconds(4 * hour)])
        let report = try report([rule], facts: [c, b, a], names: [a.id: "A", b.id: "B"], inputs: [input])
        #expect(report.rows.map(\.name) == ["A", "B", ""])
        #expect(report.rows.map(\.shift) == [a.id, b.id, c.id])
        #expect(report.rows.map(\.milliseconds) == [3 * hour, 3 * hour, hour])
        #expect(try report.rows.map(\.timedGross) == [money("180"), money("204"), money("72")])
    }

    @Test func crossingVersionResetsOvertimeAndActiveWorkStopsAtNow() throws {
        let earlier = try version("100", marks: [.overtime])
        let later = try version("200", from: at(4), marks: [.overtime])
        let inputs = [earlier, later].map { PayInputs(version: $0.id, fields: [.afterPaidMilliseconds(hour)]) }
        let active = PayWorkSource.Fact(id: UUID(), link: nil, stage: .active(start: at(2), expectedEnd: at(10), breaks: []))
        let skip = PayWorkSource.Fact(id: UUID(), link: nil, stage: .cancelled)
        let report = try report([earlier, later], facts: [active, skip], inputs: inputs, now: at(7))
        #expect(report.rows.map(\.version) == [earlier.id, later.id])
        #expect(report.rows.map(\.shift) == [active.id, active.id])
        #expect(try report.rows.map(\.timedGross) == [money("220"), money("680")])
    }

    @Test func cumulativeRoundingAtAdjacentShiftBoundaries() throws {
        let rule = try version("0.01")
        let facts = (0..<4).map { closed(span(Double($0) / 2, Double($0 + 1) / 2)) }
        let result = try report([rule], facts: facts.reversed())
        #expect(result.rows.map(\.shift) == facts.map(\.id))
        #expect(try result.rows.map(\.timedGross) == [money("0"), money("0.01"), money("0.01"), money("0")])
        #expect(try result.nonTimedGross == money("0"))
    }

    @Test func premiumPrioritySurvivesShiftAndDayBoundaries() throws {
        let facts = [closed(span(20, 23)), closed(span(23, 25))]
        for priority in [false, true] {
            let rule = try version("100", marks: [.overtime, .night], priority: priority)
            let input = PayInputs(version: rule.id, fields: [.afterPaidMilliseconds(hour)])
            let value = try report([rule], facts: facts, inputs: [input])
            let amounts = priority ? ["340", "120", "120"] : ["360", "140", "140"]
            #expect(try value.rows.map(\.timedGross) == amounts.map(money))
        }
    }

    @Test func eligibilityWindowsClipOnceAcrossContiguousShiftsAndPeriodEdges() throws {
        let mark = PayMark.custom("duty")
        let rule = try version("100", marks: [mark])
        let input = PayInputs(version: rule.id, fields: [.eligible(mark, [span(1, 2.5), span(3, 4)])])
        let value = try report([rule], facts: [closed(span(-2, 1.5)), closed(span(1.5, 4)), closed(span(46, 50))],
                               inputs: [input], now: at(50))
        #expect(value.rows.map(\.milliseconds) == [hour * 3 / 2, hour * 5 / 2, hour * 2])
        #expect(try value.rows.map(\.timedGross) == [money("160"), money("290"), money("200")])
    }

    @Test func sharedBoundariesQuantizeOnceEvenForSubmillisecondInstants() throws {
        let a = Date(timeIntervalSinceReferenceDate: 0.0004)
        let b = Date(timeIntervalSinceReferenceDate: 0.0016)
        let c = Date(timeIntervalSinceReferenceDate: 0.0034)
        let first = try closed(#require(WorkInterval(start: a, end: b)))
        let second = try closed(#require(WorkInterval(start: b, end: c)))
        let value = try report([version("36000")], facts: [first, second])
        #expect(value.rows.map(\.milliseconds) == [2, 1])
        #expect(try value.rows.map(\.timedGross) == [money("0.02"), money("0.01")])
    }

    @Test func periodPayAndGrossCorrectionStayOffShifts() throws {
        let rule = try version("100", extras: true)
        let work = [closed(span(1, 3))]
        let pending = try report([rule], facts: work)
        #expect(try pending.rows.map(\.timedGross) == [money("200")])
        #expect(pending.nonTimedGross == nil)
        let input = try PayInputs(version: rule.id, fields: [.quantity("Q", earned: PayNumber("4"), remaining: nil)])
        let value = try report([rule], facts: work, inputs: [input], correction: true)
        #expect(try value.rows.map(\.timedGross) == [money("200")])
        #expect(try value.nonTimedGross == money("588"))
    }

    @Test func fixedOnlyPayIsNotDividedEvenWhenThereAreNoHours() throws {
        let rule = try version(nil, extras: true)
        let input = PayInputs(version: rule.id, fields: [.quantity("Q", earned: .zero, remaining: nil)])
        let idle = try report([rule], facts: [], inputs: [input])
        #expect(idle.rows.isEmpty)
        #expect(try idle.nonTimedGross == money("561"))
        let active = try report([rule], facts: [closed(span(1, 4))], inputs: [input])
        #expect(try active.rows.map(\.timedGross) == [money("0")])
        #expect(active.nonTimedGross == idle.nonTimedGross)
    }

    @Test func missingPremiumAndUncoveredTimeStayUnknown() throws {
        let unknown = try version("60", from: at(1), marks: [.custom("X")])
        let later = try version("50", from: at(2))
        let value = try report([unknown, later], facts: [closed(span(0, 3))])
        #expect(value.rows.map(\.milliseconds) == [hour, hour])
        #expect(try value.rows.map(\.timedGross) == [nil, money("50")])
        #expect(value.nonTimedGross == nil)
    }

    @Test func periodZoneDrivesBothDSTTransitionsEvenForUTCRates() throws {
        let zone = "Europe/Berlin"
        let clock = try WorkCalendar(timeZone: #require(TimeZone(identifier: zone)))
        for (month, day, hours) in [(3, 31, 23), (10, 27, 25)] {
            let date = try #require(LocalDay(year: 2024, month: month, day: day))
            let local = try clock.dayInterval(on: date)
            let end = local.end.addingTimeInterval(3600)
            let fact = try closed(#require(WorkInterval(start: local.start, end: end)))
            let result = try report([version("1")], facts: [fact], zone: zone, day: date, now: end)
            #expect(result.rows.map(\.day) == [date, date.adding(days: 1)!])
            #expect(result.rows.map(\.milliseconds) == [Int64(hours) * hour, hour])
            #expect(try result.rows.map(\.timedGross) == [money(String(hours)), money("1")])
        }
    }

    @Test func repeatedCivilDayMergesWithoutLosingTheInterveningMinute() throws {
        let zone = "America/St_Johns"
        let special = try #require(LocalDay(year: 2009, month: 10, day: 31))
        let next = try #require(special.adding(days: 1))
        let anchor = try WorkCalendar(timeZone: .gmt).dayInterval(on: next).start.addingTimeInterval(9000)
        let work = try #require(WorkInterval(start: anchor.addingTimeInterval(-60), end: anchor.addingTimeInterval(120)))
        let rule = try version("60", marks: [.specialDay], zone: zone, special: [special])
        let result = try report([rule], facts: [closed(work)], zone: zone, day: special, now: work.end)
        #expect(result.rows.map(\.day) == [special, next])
        #expect(result.rows.map(\.milliseconds) == [120_000, 60_000])
        #expect(try result.rows.map(\.timedGross) == [money("4"), money("1")])
    }
}
