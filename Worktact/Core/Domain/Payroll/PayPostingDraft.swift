import Foundation

/// Confirmation shows the entire decimal value and the work clock even if
/// the phone uses a different calendar or time zone.
enum PayEntryDisplay {
    static func amount(_ money: PayMoney, locale: Locale) -> String {
        let amount = money.amount.decimal.formatted(.number.locale(locale).precision(.fractionLength(0...8)))
        return amount + " " + money.currency.code
    }

    static func day(_ day: LocalDay, locale: Locale) throws -> String {
        let stamp = try WorkCalendar(timeZone: .gmt).dayInterval(on: day).start
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                     calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
        return stamp.formatted(style)
    }

    static func instant(_ date: Date, zone: TimeZone, locale: Locale) -> String {
        let style = Date.FormatStyle(date: .abbreviated, time: .standard, locale: locale,
                                     calendar: Calendar(identifier: .gregorian), timeZone: zone)
        return date.formatted(style.timeZone(.iso8601(.short)))
    }
}

/// The caller supplies periods from a single profile and currency.
struct PayPeriodOption: Identifiable, Equatable, Sendable {
    let id: UUID
    let title: String
}

struct PayPostingScope: Equatable, Sendable {
    let profileName: String
    let zone: String
    let currency: PayCurrency
    let periods: [PayPeriodOption]

    var validOptions: Bool {
        Set(periods.map(\.id)).count == periods.count &&
        periods.allSatisfy { $0.title.hasPayLabel } &&
        Set(periods.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines) }).count == periods.count
    }
}

enum PayPostingIssue: Error, Equatable, Sendable {
    case zone, periods, amount, date, time, fold, future, purpose, reason
    case allocation, duplicatedPeriod, overallocated, direction, target, invalidMode
}

/// A receipt is an actual instant. Ask which occurrence the person meant
/// rather than silently choosing during a repeated local hour.
struct PayPostingTime: Equatable, Sendable {
    enum Occurrence: String, Sendable { case earlier, later }
    var day: LocalDay? { didSet { if day != oldValue { occurrence = nil } } }
    var time: WallTime? { didSet { if time != oldValue { occurrence = nil } } }
    var occurrence: Occurrence?

    static func clock(_ zone: String) throws -> WorkCalendar {
        guard TimeZone.supportsWorkIdentifier(zone), let tz = TimeZone(identifier: zone) else {
            throw PayPostingIssue.zone
        }
        return WorkCalendar(timeZone: tz)
    }

    func choices(in zone: String) throws -> WorkCalendar.ResolvedTime {
        let clock = try Self.clock(zone)
        guard let day else { throw PayPostingIssue.date }
        guard let time else { throw PayPostingIssue.time }
        return try clock.resolve(time, on: day)
    }

    func instant(in zone: String, now: Date) throws -> Date {
        let choices = try choices(in: zone)
        var instant = choices.date
        if let second = choices.secondOccurrence {
            guard let occurrence else { throw PayPostingIssue.fold }
            if occurrence == .later { instant = second }
        }
        guard now.timeIntervalSinceReferenceDate.isFinite, instant <= now else { throw PayPostingIssue.future }
        return instant
    }
}

struct PayPostingDraft: Equatable, Sendable {
    enum Mode: Sendable { case receipt, adjustment }
    struct Allocation: Identifiable, Equatable, Sendable {
        let id = UUID()
        var period: UUID?
        var amount = ""
    }
    enum Review: Equatable, Sendable {
        case receipt(PaySettlement.Payment, received: Date, purpose: String, unallocated: PayNumber)
        case adjustment(PaySettlement.Adjustment, recorded: Date)
    }

    /// A failed asynchronous write can be retried with exactly the same identity.
    let id = UUID()
    let mode: Mode
    var when = PayPostingTime()
    var amount = ""
    var note = ""
    var allocations: [Allocation] = []
    var direction: PaySettlement.Adjustment.Direction?
    var target: UUID?

    static func positive(_ text: String) throws -> PayNumber {
        guard let value = try? PayComponentDraft.number(text), value.decimal > 0 else {
            throw PayPostingIssue.amount
        }
        return value
    }

    /// Only this validated model can be confirmed and submitted.
    func review(in scope: PayPostingScope, now: Date) throws -> Review {
        guard scope.validOptions else { throw PayPostingIssue.periods }
        let instant = try when.instant(in: scope.zone, now: now)
        let money = try PayMoney(amount: Self.positive(amount), currency: scope.currency)
        let available = Set(scope.periods.map(\.id))
        switch mode {
        case .receipt:
            guard direction == nil, target == nil else { throw PayPostingIssue.invalidMode }
            guard note.hasPayReason else { throw PayPostingIssue.purpose }
            var assigned = [UUID: PayNumber]()
            for row in allocations {
                guard let period = row.period, available.contains(period),
                      let part = try? Self.positive(row.amount) else { throw PayPostingIssue.allocation }
                guard assigned[period] == nil else { throw PayPostingIssue.duplicatedPeriod }
                assigned[period] = part
            }
            let payment = PaySettlement.Payment(id: id, amount: money, allocations: assigned)
            do {
                let rest = try payment.unallocated()
                return .receipt(payment, received: instant, purpose: note, unallocated: rest)
            } catch PaySettlement.Failure.allocationExceeded {
                throw PayPostingIssue.overallocated
            }
        case .adjustment:
            guard allocations.isEmpty else { throw PayPostingIssue.invalidMode }
            guard let target, available.contains(target) else { throw PayPostingIssue.target }
            guard let direction else { throw PayPostingIssue.direction }
            guard note.hasPayReason else { throw PayPostingIssue.reason }
            let adjustment = PaySettlement.Adjustment(id: id, period: target, amount: money,
                                                      direction: direction, reason: note)
            return .adjustment(adjustment, recorded: instant)
        }
    }
}
