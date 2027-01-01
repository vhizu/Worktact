import Foundation

struct PayRequest: Equatable, Sendable {
    var calendar: UUID?
    var day: LocalDay?
    var currency: String?
    /// Fix the instant used by every period of one correction preview.
    var valuation: Date?
    /// Fetch destination IDs for posting or future-impact review only.
    enum Inventory: Equatable, Sendable { case adjacent, destinations, future }
    var inventory: Inventory = .adjacent
}

/// A report is deliverable once, for the exact read that started it.
/// Reopening even the same profile and period creates a new read ID.
struct PayExportPreparation: Sendable {
    enum Format: Equatable, Sendable { case csv, pdf }

    struct Request: Equatable, Sendable {
        let id = UUID()
        let readID: UUID
        let format: Format
    }

    private(set) var pending: Request?

    mutating func start(_ format: Format, page: PayPage) {
        pending = Request(readID: page.readID, format: format)
    }

    mutating func cancel() { pending = nil }

    /// A late completion must never clear a newer request.
    mutating func finish(_ request: Request, currentRead: UUID?) -> Bool {
        guard pending == request else { return false }
        pending = nil
        return currentRead == request.readID
    }
}

/// Resolve the period before fetching work. Nothing in this selection creates
/// a period in the ledger. A successful posting is what binds a bucket ID.
struct PayWindow: Sendable {
    let calendar: PayPeriodCalendar?
    let period: PayPeriodCalendar.Period?
    let currencies: [String]
    let currency: PayCurrency?
    let bucket: PayBucket?
    let earlier: LocalDay?
    let later: LocalDay?
    let choices: [PayBucket]
    let due: [PayDueRule.Occurrence]?

    func isCurrent(at instant: Date) -> Bool {
        period?.coverage.contains(instant) == true
    }

    init(profile: WorkProfile, book: PayBook, request: PayRequest, now: Date) throws {
        guard profile.id == book.profile else { throw PayBook.Issue.wrongProfile }
        let preferred = book.timeline.active.last { $0.effective <= now }?.rules.currency.code
            ?? book.timeline.active.first?.rules.currency.code ?? profile.currency
        var codes = Set(book.timeline.active.map { $0.rules.currency.code })
        codes.formUnion(book.knownCurrencies)
        for bucket in book.buckets.values { codes.insert(bucket.currency.code) }
        for item in book.receipts { codes.insert(item.payment.amount.currency.code) }
        if let currency = profile.currency { codes.insert(currency) }
        currencies = codes.sorted()
        let selected = request.currency ?? preferred ?? codes.sorted().first
        if let selected, !codes.contains(selected) { throw PayBook.Issue.wrongCurrency }
        let money = try selected.map(PayCurrency.init)
        currency = money
        let selectedCalendar: PayPeriodCalendar?
        if let key = request.calendar {
            guard let value = book.calendars.first(where: { $0.id == key }) else { throw PayBook.Issue.unknownPeriod }
            selectedCalendar = value
        } else {
            selectedCalendar = book.calendars.last
        }
        calendar = selectedCalendar
        guard let calendar = selectedCalendar else {
            period = nil
            bucket = nil
            earlier = nil
            later = nil
            due = nil
            choices = []
            return
        }
        func find(_ day: LocalDay) throws -> PayPeriodCalendar.Period? {
            try calendar.period(including: day)
        }
        let resolved: PayPeriodCalendar.Period?
        if case let .custom(first, _) = calendar.scheme {
            resolved = try find(first)
        } else if let day = request.day {
            resolved = try find(day)
        } else {
            resolved = try calendar.period(containing: now)
        }
        guard let selectedPeriod = resolved else { throw PayBook.Issue.unknownPeriod }
        period = selectedPeriod
        // A reminder can fall in a clock gap. Keep the statement accessible
        // and have the UI show a specific warning instead of hiding the gap.
        due = try? calendar.dueDates(for: selectedPeriod)
        func neighbour(_ day: LocalDay, _ direction: Int) -> PayPeriodCalendar.Period? {
            guard let adjacent = day.adding(days: direction) else { return nil }
            do { return try find(adjacent) }
            catch WorkCalendar.ResolutionError.nonexistentDay {
                guard let other = adjacent.adding(days: direction) else { return nil }
                return try? find(other)
            } catch { return nil }
        }
        let previous = neighbour(selectedPeriod.first, -1)
        let next = neighbour(selectedPeriod.last, 1)
        earlier = previous?.first
        later = next?.first
        guard let money else {
            bucket = nil
            choices = []
            return
        }
        func reference(_ period: PayPeriodCalendar.Period) -> PayBucket {
            book.registered(period, currency: money) ??
                PayBucket(id: UUID(), calendar: period.calendar, first: period.first, currency: money)
        }
        let current = reference(selectedPeriod)
        bucket = current
        var all = [current] + [previous, next].compactMap { $0.map(reference) }
        let seen = Set(all.map(\.id))
        all += book.buckets.values.filter {
            $0.calendar == calendar.id && $0.currency == money && !seen.contains($0.id)
        }.sorted { $0.first > $1.first }
        choices = all
    }

    func postingOptions(book: PayBook, locale: Locale, formats: RegionalPreferences = .init()) throws -> [PayPeriodOption] {
        try choices.map { value in
            let period = try book.period(for: value)
            let start = try PayEntryDisplay.day(period.first, locale: locale, formats: formats)
            let end = try PayEntryDisplay.day(period.last, locale: locale, formats: formats)
            return PayPeriodOption(id: value.id, title: start + " – " + end)
        }
    }
}

/// A save is tied to the same owner and read generation as its preview.
struct PayRevision: Equatable, Sendable {
    let profile: UUID
    let profileRevision: Int
    let lastEvent: UUID?
    let workRevision: Int64
    var factorReview: PayFactorReview? = nil
}

struct PayPage: Sendable {
    let readID = UUID()
    let profile: WorkProfile
    let revision: PayRevision
    let book: PayBook
    let window: PayWindow
    let now: Date
    let work: PayWorkSource
    let labels: [PayWorkSource.Origin: String]
    var archiveHistoryIncomplete: Bool {
        window.period.map { work.availability.incomplete(in: $0.range) } ?? false
    }

    init(profile: WorkProfile, book: PayBook, workRevision: Int64, request: PayRequest, now: Date,
         archiveGaps: [ProfileArchiveGap] = [],
         read: (PayPeriodCalendar.Period) throws -> (PayWorkSource, [PayWorkSource.Origin: String])) throws {
        let window = try PayWindow(profile: profile, book: book, request: request, now: now)
        self.window = window
        self.profile = profile
        self.book = book
        self.now = now
        revision = PayRevision(profile: profile.id, profileRevision: profile.revision,
                               lastEvent: book.latest, workRevision: workRevision)
        if let period = window.period {
            let (input, names) = try read(period)
            var source = input
            try source.applyAvailability(archived: profile.archived, gaps: archiveGaps)
            work = source
            labels = names
            guard work.profile == profile.id else { throw PayBook.Issue.wrongProfile }
        } else {
            work = PayWorkSource(profile: profile.id, plans: [], facts: [])
            labels = [:]
        }
    }

    func projection(adding item: PayEvent? = nil, diagnoseOverlaps: Bool = false) throws -> PayProjection {
        guard let bucket = window.bucket else { throw PayBook.Issue.unknownPeriod }
        var sample = book
        if let item {
            guard !profile.archived else { throw PayBook.Issue.wrongProfile }
            try sample.append(item)
        }
        return try PayProjection(book: sample, bucket: bucket, source: work, asOf: now,
                                 diagnoseOverlaps: diagnoseOverlaps, reportingNegativeBasis: item == nil)
    }

    func report() throws -> PayStatement {
        guard let bucket = window.bucket else { throw PayBook.Issue.unknownPeriod }
        return try PayStatement(book: book, bucket: bucket, name: profile.name, source: work, labels: labels, asOf: now)
    }

    func factors(_ input: PayInputs) throws -> PayEvent {
        guard !profile.archived else { throw PayBook.Issue.wrongProfile }
        guard let bucket = window.bucket else { throw PayBook.Issue.unknownPeriod }
        let prior = book.factors(for: bucket, version: input.version)?.id
        return PayEvent(id: UUID(), profile: profile.id, recorded: now,
                        entry: .factors(input, destination: bucket, replacing: prior))
    }

    func receipt(_ payment: PaySettlement.Payment, received: Date, purpose: String, recorded: Date) throws -> PayEvent {
        guard !profile.archived else { throw PayBook.Issue.wrongProfile }
        let selected = window.choices.filter { payment.allocations.keys.contains($0.id) }
        guard payment.amount.currency == window.currency, selected.count == payment.allocations.count
        else { throw PayBook.Issue.invalidReceipt }
        let value = PayEvent.Receipt(payment: payment, received: received, purpose: purpose, destinations: selected)
        return PayEvent(id: payment.id, profile: profile.id, recorded: recorded, entry: .receipt(value))
    }

    func adjustment(_ delta: PaySettlement.Adjustment, date: Date, recorded: Date) throws -> PayEvent {
        guard !profile.archived else { throw PayBook.Issue.wrongProfile }
        guard delta.amount.currency == window.currency else { throw PayBook.Issue.wrongCurrency }
        guard let destination = window.choices.first(where: { $0.id == delta.period }) else {
            throw PayBook.Issue.invalidAdjustment
        }
        return PayEvent(id: delta.id, profile: profile.id, recorded: recorded,
                        entry: .adjustment(delta, date: date, destination: destination))
    }
}
