import Foundation

enum PayCalendarIssue: Error, Equatable, Sendable {
    case scheme, startDay, anchor, length, range, sample, credit
    case label, dueType, edge, dayOffset, monthOffset, dayInMonth, reminder
}

struct PayDueDraft: Identifiable, Equatable, Sendable {
    enum Kind: String, Sendable { case relative, month }

    let id: UUID
    var label = ""
    var kind: Kind?
    var edge: PayDueRule.Edge?
    var dayOffset = ""
    var monthOffset = ""
    var dayInMonth: Int?
    var wantsReminder = false
    var time: WallTime?

    init(_ source: PayDueRule? = nil) {
        id = source?.id ?? UUID()
        guard let source else { return }
        label = source.label
        switch source.date {
        case let .relative(base, days):
            kind = .relative
            edge = base
            dayOffset = String(days)
        case let .month(base, offset, day):
            kind = .month
            edge = base
            monthOffset = String(offset)
            dayInMonth = day
        }
        wantsReminder = source.reminder != nil
        time = source.reminder
    }

    func rule() throws -> PayDueRule {
        guard label.hasPayLabel else { throw PayCalendarIssue.label }
        guard let kind else { throw PayCalendarIssue.dueType }
        guard let edge else { throw PayCalendarIssue.edge }
        let due: PayDueRule.Due
        switch kind {
        case .relative:
            guard let days = Int(dayOffset), (-3_660_000...3_660_000).contains(days) else {
                throw PayCalendarIssue.dayOffset
            }
            due = .relative(to: edge, days: days)
        case .month:
            guard let months = Int(monthOffset), (-119_987...119_987).contains(months) else {
                throw PayCalendarIssue.monthOffset
            }
            guard let dayInMonth, (1...31).contains(dayInMonth) else { throw PayCalendarIssue.dayInMonth }
            due = .month(of: edge, offset: months, day: dayInMonth)
        }
        guard !wantsReminder || time != nil else { throw PayCalendarIssue.reminder }
        return PayDueRule(id: id, label: label, date: due, reminder: wantsReminder ? time : nil)
    }
}

struct PayCalendarDraft: Equatable, Sendable {
    enum Kind: String, Sendable { case monthly, repeatingDays, custom }

    /// This is the new decision ID. A schedule-only edit keeps the existing
    /// calendar ID when the page turns this preview into a ledger event.
    let id = UUID()
    var zone: String
    var credit: PayCredit?
    var kind: Kind?
    var startDay: Int?
    var anchor: LocalDay?
    var length = ""
    var first: LocalDay?
    var last: LocalDay?
    var payments: [PayDueDraft] = []

    init(zone: String, source: PayPeriodCalendar?, credit: PayCredit? = nil) {
        self.zone = zone
        self.credit = credit
        guard let source else { return }
        switch source.scheme {
        case .monthly(let day):
            kind = .monthly
            startDay = day
        case let .repeatingDays(day, count):
            kind = .repeatingDays
            anchor = day
            length = String(count)
        case let .custom(begin, end):
            kind = .custom
            first = begin
            last = end
        }
        payments = source.payments.map { PayDueDraft($0) }
    }

    func scheme() throws -> PayPeriodCalendar.Scheme {
        guard let kind else { throw PayCalendarIssue.scheme }
        switch kind {
        case .monthly:
            guard let startDay, (1...31).contains(startDay) else { throw PayCalendarIssue.startDay }
            return .monthly(startDay: startDay)
        case .repeatingDays:
            guard let anchor else { throw PayCalendarIssue.anchor }
            guard let length = Int(length), (1...3_660_000).contains(length),
                  anchor.adding(days: length - 1) != nil else { throw PayCalendarIssue.length }
            return .repeatingDays(anchor: anchor, length: length)
        case .custom:
            guard let first, let last, first <= last else { throw PayCalendarIssue.range }
            return .custom(first: first, last: last)
        }
    }

    func calendar() throws -> PayPeriodCalendar {
        try PayPeriodCalendar(id: id, zone: zone, scheme: scheme(), payments: payments.map { try $0.rule() })
    }
}

struct PayCalendarSample: Equatable, Sendable {
    let calendar: PayPeriodCalendar
    let day: LocalDay
    let credit: PayCredit

    func hasSameTerms(as source: PayPeriodCalendar?, credit original: PayCredit?) -> Bool {
        guard let source else { return false }
        return calendar.sharesPeriod(with: source, credit: credit, original: original)
            && calendar.payments == source.payments
    }

    struct Preview: Equatable, Sendable {
        let sample: PayCalendarSample
        let period: PayPeriodCalendar.Period
        let dates: [PayDueRule.Occurrence]
        var creditDate: Date {
            sample.credit == .beginning ? period.range.start : period.range.end
        }
    }

    /// The user may inspect any prospective period. A one-off range always
    /// previews itself, including when it lies entirely in the past.
    init(calendar: PayPeriodCalendar, day: LocalDay?, credit: PayCredit?) throws {
        self.calendar = calendar
        guard let credit else { throw PayCalendarIssue.credit }
        self.credit = credit
        if case .custom(let first, _) = calendar.scheme {
            self.day = first
        } else if let day {
            self.day = day
        } else {
            throw PayCalendarIssue.sample
        }
    }

    @concurrent func preview() async throws -> Preview {
        try Task.checkCancellation()
        let clock = try PayPostingTime.clock(calendar.zone)
        let start = try clock.dayInterval(on: day).start
        guard let period = try calendar.period(containing: start) else { throw PayCalendarIssue.sample }
        let dates = try calendar.dueDates(for: period)
        try Task.checkCancellation()
        return Preview(sample: self, period: period, dates: dates)
    }
}

extension PayPeriodCalendar {
    func sharesPeriod(with source: Self, credit: PayCredit, original: PayCredit?) -> Bool {
        zone == source.zone && scheme == source.scheme && credit == original
    }
}

extension PayPage {
    /// Use the selected version, never a search by dates. Two calendars can
    /// legitimately share boundaries but own different posted amounts.
    func calendarEvent(_ preview: PayPeriodCalendar, credit: PayCredit, recorded: Date) throws -> PayEvent {
        guard !profile.archived, profile.id == book.profile else { throw PayBook.Issue.wrongProfile }
        guard recorded >= now else { throw PayBook.Issue.invalidTime }
        let calendar: PayPeriodCalendar
        if let source = window.calendar,
           preview.sharesPeriod(with: source, credit: credit, original: book.credits[source.id]) {
            guard source.payments != preview.payments else { throw PayBook.Issue.invalidInputs }
            calendar = try PayPeriodCalendar(id: source.id, zone: source.zone, scheme: source.scheme,
                                             payments: preview.payments)
        } else {
            calendar = preview
        }
        let event = PayEvent(id: preview.id, profile: profile.id, recorded: recorded,
                             entry: .calendar(calendar, credit: credit))
        var checked = book
        guard try checked.append(event) else { throw PayBook.Issue.stale }
        return event
    }
}
