import Foundation
import Testing
@testable import Worktact

struct PayCalendarDraftTests {
    private func day(_ year: Int, _ month: Int, _ date: Int) throws -> LocalDay {
        try #require(LocalDay(year: year, month: month, day: date))
    }

    @Test func versionPreservesEveryInputAndUsesExistingCalendarForPreview() async throws {
        let first = PayDueRule(id: UUID(), label: "A", date: .relative(to: .first, days: 14), reminder: nil)
        let second = PayDueRule(id: UUID(), label: "B", date: .month(of: .last, offset: 1, day: 5),
                                 reminder: WallTime(hour: 9, minute: 15, second: 3))
        let old = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 31),
                                       payments: [first, second])
        var draft = PayCalendarDraft(zone: old.zone, source: old, credit: .beginning)
        let model = try draft.calendar()
        #expect(model.id != old.id)
        #expect(try draft.calendar() == model)
        let check = try PayCalendarSample(calendar: model, day: day(2024, 2, 1), credit: draft.credit)
        #expect(check.hasSameTerms(as: old, credit: .beginning))
        let preview = try await check.preview()
        #expect(preview.creditDate == preview.period.range.start)
        #expect(try preview.period.first == day(2024, 1, 31))
        #expect(try preview.period.last == day(2024, 2, 28))
        #expect(try preview.dates.map(\.due) == [day(2024, 2, 14), day(2024, 3, 5)])
        #expect(try preview.dates == model.dueDates(for: preview.period))
        draft.payments[1].wantsReminder = false
        let edited = try draft.calendar()
        #expect(edited.payments[1].reminder == nil && old.payments[1].reminder?.second == 3)
        let revised = try PayCalendarSample(calendar: edited, day: check.day, credit: draft.credit)
        #expect(!revised.hasSameTerms(as: old, credit: .beginning) && edited.payments[1].id == second.id)
    }

    @Test func startsEmptyAndRejectsUnsupportedOffsets() throws {
        var draft = PayCalendarDraft(zone: "UTC", source: nil)
        #expect(draft.kind == nil && draft.payments.isEmpty)
        #expect(throws: PayCalendarIssue.scheme) { try draft.calendar() }
        draft.kind = .monthly
        #expect(throws: PayCalendarIssue.startDay) { try draft.calendar() }
        draft.startDay = 1
        var due = PayDueDraft()
        #expect(throws: PayCalendarIssue.label) { try due.rule() }
        due.label = "A"
        #expect(throws: PayCalendarIssue.dueType) { try due.rule() }
        due.kind = .relative
        #expect(throws: PayCalendarIssue.edge) { try due.rule() }
        due.edge = .first
        for text in ["", "3.5", "3660001", "-3660001", "99999999999999999999999"] {
            due.dayOffset = text
            #expect(throws: PayCalendarIssue.dayOffset) { try due.rule() }
        }
        due.dayOffset = "-7"
        #expect(try due.rule().date == .relative(to: .first, days: -7))
        due.kind = .month
        due.monthOffset = "-119988"
        #expect(throws: PayCalendarIssue.monthOffset) { try due.rule() }
        due.monthOffset = "0"
        #expect(throws: PayCalendarIssue.dayInMonth) { try due.rule() }
        due.dayInMonth = 31
        due.wantsReminder = true
        #expect(throws: PayCalendarIssue.reminder) { try due.rule() }
        due.time = WallTime(hour: 10)
        draft.payments = [due, due]
        #expect(throws: PayPeriodCalendar.Problem.invalidPayment) { try draft.calendar() }
    }

    @Test func explicitCustomDatesAndFolds() async throws {
        var draft = PayCalendarDraft(zone: "Australia/Lord_Howe", source: nil)
        draft.kind = .custom
        draft.first = try day(2024, 4, 7)
        draft.last = try day(2024, 4, 6)
        #expect(throws: PayCalendarIssue.range) { try draft.calendar() }
        draft.last = draft.first
        let due = PayDueRule(id: UUID(), label: "P", date: .relative(to: .first, days: 0),
                             reminder: WallTime(hour: 1, minute: 45))
        draft.payments = [PayDueDraft(due)]
        let model = try draft.calendar()
        let sample = try PayCalendarSample(calendar: model, day: nil, credit: .end)
        let result = try await sample.preview()
        let event = try #require(result.dates.first)
        let instant = try #require(event.reminder)
        #expect(event.alternative == instant.addingTimeInterval(1800))
        #expect(PayCalendarDraft(zone: model.zone, source: model).first == draft.first)
    }

    @Test func periodicAndGap() async throws {
        var draft = PayCalendarDraft(zone: "America/New_York", source: nil)
        draft.kind = .repeatingDays
        draft.anchor = try day(2024, 3, 10)
        draft.length = "0"
        #expect(throws: PayCalendarIssue.length) { try draft.calendar() }
        draft.length = "14"
        let model = try draft.calendar()
        let sample = try PayCalendarSample(calendar: model, day: day(2024, 3, 16), credit: .end)
        let preview = try await sample.preview()
        #expect(try preview.period.last == day(2024, 3, 23))
        #expect(preview.period.range.seconds == 335 * 3600)
        #expect(PayCalendarDraft(zone: model.zone, source: model).length == "14")
        draft.payments = [PayDueDraft(.init(id: UUID(), label: "P", date: .relative(to: .first, days: 0),
                                             reminder: WallTime(hour: 2, minute: 30)))]
        let invalid = try PayCalendarSample(calendar: draft.calendar(), day: draft.anchor, credit: .end)
        await #expect(throws: WorkCalendar.ResolutionError.self) { try await invalid.preview() }
    }

    @Test func fullCreditRequiresChoiceAndChangingOnlyThePolicyCreatesNewTerms() async throws {
        let old = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [])
        var draft = PayCalendarDraft(zone: old.zone, source: old)
        let date = try day(2024, 2, 10)
        #expect(throws: PayCalendarIssue.credit) {
            try PayCalendarSample(calendar: draft.calendar(), day: date, credit: draft.credit)
        }
        draft.credit = .end
        let change = try PayCalendarSample(calendar: draft.calendar(), day: date, credit: draft.credit)
        #expect(!change.hasSameTerms(as: old, credit: .beginning))
        #expect(change.hasSameTerms(as: old, credit: .end))
        let reviewed = try await change.preview()
        #expect(reviewed.creditDate == reviewed.period.range.end)
        #expect(try WorkCalendar(timeZone: .gmt).localDay(containing: reviewed.creditDate) == day(2024, 3, 1))
    }
}

/// One synthetic month with a closed two-hour shift and two posted operations.
/// Shared with the SQLite ledger test so both checks exercise the same edit.
struct PayScheduleFixture: Sendable {
    let profile: WorkProfile
    let now: Date
    let calendar: PayPeriodCalendar
    let work: PayWorkSource
    let bucket: PayBucket
    let book: PayBook

    init(owner: UUID = UUID(), withQuantity: Bool = false) throws {
        let epoch = Date(timeIntervalSinceReferenceDate: 0)
        let current = epoch.addingTimeInterval(4 * 3600)
        now = current
        var person = WorkProfile(id: owner, name: "Synthetic", zone: "UTC")
        person.currency = "RUB"
        profile = person
        let span = try #require(WorkInterval(start: epoch, end: epoch.addingTimeInterval(7200)))
        let fact = PayWorkSource.Fact(id: UUID(), link: nil, stage: .closed(.init(interval: span, breaks: [])))
        let source = PayWorkSource(profile: owner, plans: [], facts: [fact])
        work = source
        let due = PayDueRule(id: UUID(), label: "Pay", date: .relative(to: .first, days: 0), reminder: WallTime(hour: 8))
        calendar = try PayPeriodCalendar(id: UUID(), zone: "UTC", scheme: .monthly(startDay: 1), payments: [due])
        var ledger = PayBook(profile: owner)
        try ledger.append(.init(id: calendar.id, profile: owner, recorded: epoch, entry: .calendar(calendar, credit: .end)))
        let rate = try PayMoney(amount: PayNumber("350"), currency: PayCurrency("RUB"))
        var bases = [PayComponent<PayBase>(id: UUID(), formula: .hourly(rate))]
        if withQuantity { bases.append(.init(id: UUID(), formula: .piece(rate, unit: "Q"))) }
        let rules = try PayRules(currency: rate.currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .reject, bases: bases, additions: [], deductions: [])
        let version = PayTimeline.Version(id: UUID(), effective: epoch, rules: rules, zone: "UTC",
            night: nil, specialDays: [], labels: bases.map { .init(component: $0.id, text: "Base") })
        let change = PayTimeline.Change(id: UUID(), recorded: epoch, retiring: nil,
                                        replacement: version, historicalReason: nil)
        try ledger.append(.init(id: change.id, profile: owner, recorded: epoch, entry: .change(change)))
        let page = try PayPage(profile: person, book: ledger, workRevision: 1, request: .init(), now: current) { _ in
            (source, [:])
        }
        bucket = try #require(page.window.bucket)
        let bonus = try PayMoney(amount: PayNumber("20"), currency: rate.currency)
        let delta = PaySettlement.Adjustment(id: UUID(), period: bucket.id, amount: bonus,
                                             direction: .increaseGross, reason: "Bonus")
        let paid = PaySettlement.Payment(id: UUID(), amount: rate, allocations: [bucket.id: rate.amount])
        try ledger.append(page.adjustment(delta, date: current, recorded: current))
        try ledger.append(page.receipt(paid, received: current, purpose: "Receipt", recorded: current))
        if withQuantity {
            let fields = try PayInputs(version: version.id, fields: [.quantity("Q", earned: PayNumber("1"),
                                                                              remaining: PayNumber("2"))])
            try ledger.append(page.factors(fields))
        }
        book = ledger
    }

    func page(_ ledger: PayBook, request: PayRequest = .init()) throws -> PayPage {
        try PayPage(profile: profile, book: ledger, workRevision: Int64(ledger.history.count),
                    request: request, now: now) { _ in (work, [:]) }
    }

    func edit(_ page: PayPage, time: Int = 9) throws -> PayEvent {
        let selected = try #require(page.window.calendar)
        var draft = PayCalendarDraft(zone: selected.zone, source: selected, credit: page.book.credits[selected.id])
        draft.payments[0].time = WallTime(hour: time)
        let candidate = try PayCalendarSample(calendar: draft.calendar(), day: bucket.first, credit: draft.credit)
        #expect(!candidate.hasSameTerms(as: selected, credit: page.book.credits[selected.id]))
        return try page.calendarEvent(candidate.calendar, credit: candidate.credit, recorded: now)
    }

    func csv(_ ledger: PayBook) throws -> Data {
        let statement = try page(ledger).report()
        var data = Data()
        try statement.csv { data.append($0) }
        return data
    }
}

extension PayCalendarDraftTests {
    @Test func movingReminderKeepsAccrualsAllocationsAndCSVAcrossReplay() throws {
        let f = try PayScheduleFixture()
        let original = try f.page(f.book)
        let event = try f.edit(original)
        guard case let .calendar(revised, credit) = event.entry else { Issue.record("Expected calendar"); return }
        #expect(event.id != revised.id && revised.id == f.calendar.id && credit == .end)
        #expect(original.window.calendar == f.calendar)
        var book = f.book
        try book.append(event)
        #expect(try !book.append(event))
        #expect(book.calendars == [revised] && book.credits == f.book.credits)
        #expect(book.buckets == f.book.buckets && book.receipts == f.book.receipts)
        #expect(book.adjustments == f.book.adjustments && book.timeline == f.book.timeline)
        let history = try JSONDecoder().decode([PayEvent].self, from: JSONEncoder().encode(book.history))
        let replay = try PayBook(profile: f.profile.id, replay: history)
        #expect(replay == book && history == f.book.history + [event])
        #expect(try PayBook(profile: f.profile.id, replay: Array(history.dropLast())) == f.book)
        let updated = try f.page(replay)
        #expect(updated.revision.lastEvent == event.id && updated.window.period == original.window.period)
        #expect(updated.window.due?.first?.due == original.window.due?.first?.due)
        #expect(updated.window.due?.first?.reminder == original.window.due?.first?.reminder?.addingTimeInterval(3600))
        for page in [original, updated] {
            #expect(page.window.bucket == f.bucket)
            let totals = try page.projection().actual.settlement
            #expect(totals.gross?.amount.decimal == 720 && totals.paid.amount.decimal == 350)
            #expect(totals.balance?.amount.decimal == 370)
            let report = try page.report()
            #expect(report.bucket == f.bucket)
            #expect(report.rows.filter { $0.kind == .receipt }.compactMap { $0.amount?.decimal } == [350])
            #expect(report.rows.filter { $0.kind == .increaseGross }.compactMap { $0.amount?.decimal } == [20])
        }
        let bytes = try f.csv(replay)
        #expect(try bytes == f.csv(f.book))
        let lines = String(decoding: bytes, as: UTF8.self).components(separatedBy: "\r\n").dropFirst().filter { !$0.isEmpty }
        #expect(lines.allSatisfy { $0.contains(f.bucket.id.uuidString) && $0.contains(f.calendar.id.uuidString) })
        #expect(lines.filter { $0.contains("\"actual\",\"receipt\"") }.count == 1)
        for (kind, amount) in [("gross", 720), ("paid", 350), ("balance", 370)] {
            #expect(lines.contains { $0.contains("\"actual\",\"\(kind)\"") && $0.hasSuffix(",\(amount),\"known\"") })
        }
    }

    @Test func movingAddingRenamingAndRemovingDatesKeepsFactorsAndEveryCurrency() throws {
        let f = try PayScheduleFixture(withQuantity: true)
        var book = f.book
        let currency = try PayCurrency("EUR")
        let second = PayBucket(id: UUID(), calendar: f.calendar.id, first: f.bucket.first, currency: currency)
        let amount = try PayNumber("5")
        let payment = PaySettlement.Payment(id: UUID(), amount: .init(amount: amount, currency: currency),
                                            allocations: [second.id: amount])
        let receipt = PayEvent.Receipt(payment: payment, received: f.now, purpose: "Extra", destinations: [second])
        try book.append(.init(id: payment.id, profile: f.profile.id, recorded: f.now, entry: .receipt(receipt)))
        let csv = try f.csv(book)
        let version = try #require(book.timeline.active.first)
        let inputs = try #require(book.factors(for: f.bucket, version: version.id))
        for i in 0..<3 {
            let page = try f.page(book)
            var draft = PayCalendarDraft(zone: "UTC", source: page.window.calendar, credit: .end)
            switch i {
            case 0: draft.payments[0].dayOffset = "5"
            case 1:
                draft.payments[0].label = "Changed"
                draft.payments.append(PayDueDraft(.init(id: UUID(), label: "Other",
                    date: .month(of: .last, offset: 1, day: 2), reminder: nil)))
            default: draft.payments = []
            }
            try book.append(page.calendarEvent(draft.calendar(), credit: .end, recorded: f.now))
            let read = try f.page(book)
            #expect(read.window.calendar?.id == f.calendar.id && read.window.bucket == f.bucket)
            #expect(read.window.due?.count == draft.payments.count)
            if i == 0 { #expect(read.window.due?.first?.due == f.bucket.first.adding(days: 5)) }
            #expect(book.factors(for: f.bucket, version: version.id)?.id == inputs.id)
            #expect(book.factors(for: f.bucket, version: version.id)?.value == inputs.value)
            #expect(try f.csv(book) == csv)
            let euro = try f.page(book, request: PayRequest(currency: "EUR"))
            #expect(euro.window.bucket == second && book.buckets.count == 2)
            #expect(try euro.projection().actual.settlement.paid.amount == amount)
        }
        #expect(try PayBook(profile: f.profile.id, replay: book.history) == book)
    }

    @Test func boundariesCreditAndZoneStillCreateDistinctPeriodDefinitions() throws {
        let f = try PayScheduleFixture()
        let page = try f.page(f.book)
        for change in 0..<3 {
            var book = f.book
            var draft = PayCalendarDraft(zone: "UTC", source: f.calendar, credit: .end)
            switch change {
            case 0: draft.startDay = 2
            case 1: draft.credit = .beginning
            default: draft.zone = "Europe/Moscow"
            }
            draft.payments[0].time = WallTime(hour: 9)
            let value = try draft.calendar()
            let event = try page.calendarEvent(value, credit: #require(draft.credit), recorded: f.now)
            try book.append(event)
            #expect(event.id == value.id && value.id != f.calendar.id)
            #expect(book.calendars == [f.calendar, value])
            #expect(try f.page(book).window.bucket?.id != f.bucket.id)
            let previous = try f.page(book, request: .init(calendar: f.calendar.id))
            #expect(previous.window.bucket == f.bucket)
            #expect(try previous.projection().actual.settlement.balance?.amount.decimal == 370)
        }
    }

    @Test func legacyCalendarWithMatchingTermsStaysSeparateAndDoesNotBecomeCurrentOnEdit() throws {
        let f = try PayScheduleFixture()
        var book = f.book
        let copy = try PayPeriodCalendar(id: UUID(), zone: f.calendar.zone,
                                         scheme: f.calendar.scheme, payments: f.calendar.payments)
        try book.append(.init(id: copy.id, profile: f.profile.id, recorded: f.now, entry: .calendar(copy, credit: .end)))
        let old = PayRequest(calendar: f.calendar.id, day: f.bucket.first)
        try book.append(f.edit(f.page(book, request: old)))
        let loaded = try PayBook(profile: f.profile.id, replay: book.history)
        #expect(loaded.calendars.count == 2 && loaded.calendars.last == copy)
        #expect(try f.page(loaded).window.calendar == copy)
        let page = try f.page(loaded, request: old)
        #expect(page.window.bucket == f.bucket && page.window.calendar?.payments.first?.reminder == WallTime(hour: 9))
        #expect(try page.projection().actual.settlement.paid.amount.decimal == 350)
    }

    @Test func staleOrForgedCalendarEditsNeverChangeAnExistingBucket() throws {
        let f = try PayScheduleFixture()
        let page = try f.page(f.book)
        let noChange = PayCalendarDraft(zone: "UTC", source: f.calendar, credit: .end)
        #expect(throws: PayBook.Issue.invalidInputs) {
            try page.calendarEvent(noChange.calendar(), credit: .end, recorded: f.now)
        }
        let event = try f.edit(page)
        var book = f.book
        let invalid = try [
            PayPeriodCalendar(id: f.calendar.id, zone: "UTC", scheme: .monthly(startDay: 2), payments: []),
            PayPeriodCalendar(id: f.calendar.id, zone: "Europe/Moscow", scheme: f.calendar.scheme, payments: []),
            f.calendar
        ]
        for calendar in invalid {
            let attempted = PayEvent(id: UUID(), profile: f.profile.id, recorded: f.now,
                                     entry: .calendar(calendar, credit: .end))
            #expect(throws: PayBook.Issue.invalidInputs) { try book.append(attempted) }
            #expect(book == f.book)
        }
        guard case .calendar(let value, _) = event.entry else { Issue.record("Expected calendar"); return }
        let wrong = PayEvent(id: UUID(), profile: f.profile.id, recorded: f.now, entry: .calendar(value, credit: .beginning))
        #expect(throws: PayBook.Issue.invalidInputs) { try book.append(wrong) }
        let foreign = PayEvent(id: UUID(), profile: UUID(), recorded: f.now, entry: event.entry)
        #expect(throws: PayBook.Issue.wrongProfile) { try book.append(foreign) }
        #expect(throws: PayBook.Issue.unknownPeriod) {
            try PayBook(profile: f.profile.id, replay: [event])
        }
        #expect(book == f.book)
        try book.append(event)
        let reused = PayEvent(id: event.id, profile: f.profile.id, recorded: f.now,
                              entry: .calendar(f.calendar, credit: .end))
        #expect(throws: PayBook.Issue.duplicate) { try book.append(reused) }
    }
}
