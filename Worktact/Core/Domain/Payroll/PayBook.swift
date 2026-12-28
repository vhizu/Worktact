import Foundation

enum PayCredit: String, Sendable, Equatable, Codable {
    case beginning, end
}

/// A period reference belongs to one profile, one set of pay period boundaries
/// and credit terms, and one currency. Its payment schedule can be revised.
struct PayBucket: Identifiable, Equatable, Sendable, Codable {
    let id: UUID
    let calendar: UUID
    let first: LocalDay
    let currency: PayCurrency

    func resolve(in calendar: PayPeriodCalendar) throws -> PayPeriodCalendar.Period {
        guard self.calendar == calendar.id,
              let result = try calendar.period(including: first), result.first == first else {
            throw PayBook.Issue.unknownPeriod
        }
        return result
    }
}

struct PayEvent: Identifiable, Equatable, Sendable, Codable {
    struct Receipt: Equatable, Sendable, Codable {
        let payment: PaySettlement.Payment
        let received: Date
        let purpose: String
        let destinations: [PayBucket]
    }

    enum Entry: Equatable, Sendable, Codable {
        case change(PayTimeline.Change)
        /// Matching event and calendar IDs establish a new period definition.
        /// A distinct event ID revises only the named calendar's payment schedule.
        case calendar(PayPeriodCalendar, credit: PayCredit)
        case receipt(Receipt)
        case adjustment(PaySettlement.Adjustment, date: Date, destination: PayBucket)
        case factors(PayInputs, destination: PayBucket, replacing: UUID?)
    }

    let id: UUID
    let profile: UUID
    let recorded: Date
    let entry: Entry
}

/// Replay the profile's append-only decisions. Derived indexes are never
/// decoded independently of their source. New calendars retain older periods.
struct PayBook: Sendable, Equatable {
    enum Issue: Error, Equatable {
        case duplicate, stale, invalidTime, wrongProfile, unknownPeriod, invalidReceipt
        case invalidAdjustment, invalidInputs, unknownVersion, wrongCurrency
    }

    struct Window: Hashable, Sendable {
        let calendar: UUID
        let first: LocalDay
        let currency: String
    }

    struct EntryKey: Hashable, Sendable {
        let period: UUID
        let version: UUID
    }

    let profile: UUID
    private(set) var timeline: PayTimeline
    private(set) var calendars: [PayPeriodCalendar] = []
    private(set) var credits: [UUID: PayCredit] = [:]
    private(set) var history: [PayEvent] = []
    private(set) var buckets: [UUID: PayBucket] = [:]
    private(set) var receipts: [PayEvent.Receipt] = []
    private(set) var adjustments: [PaySettlement.Adjustment] = []
    private var calendarIndex: [UUID: Int] = [:]
    private var windows: [Window: UUID] = [:]
    private var indices: [UUID: Int] = [:]
    private(set) var inputs: [EntryKey: UUID] = [:]
    private struct UnitLink: Equatable, Sendable {
        let bucket: PayBucket
        let units: Set<UUID>
    }
    private var outsideUnits = [EntryKey: UnitLink]()
    private var previousInput: PayEvent?
    private var assignedUnits: [UUID: EntryKey] = [:]
    private var reserved = Set<UUID>()
    private(set) var unmatched = [String: PayReceiptTotal]()
    private var paid = [UUID: PayReceiptTotal]()

    /// A statement replays only decisions that apply to its civil window,
    /// plus the configuration timeline. Its tail still covers the profile.
    struct Tail: Sendable, Equatable {
        let count: Int
        let id: UUID
        let recorded: Date
    }
    private(set) var tail: Tail?
    private(set) var omitted = [String: PayReceiptTotal]()
    private(set) var knownCurrencies = Set<String>()
    var decisionCount: Int { tail?.count ?? history.count }
    var latest: UUID? { tail?.id ?? history.last?.id }
    var lastDate: Date? { tail?.recorded ?? history.last?.recorded }

    func sameSource(as other: Self) -> Bool {
        guard tail != nil && other.tail != nil else { return self == other }
        return profile == other.profile && tail == other.tail && timeline == other.timeline &&
            calendars == other.calendars && credits == other.credits &&
            unmatched == other.unmatched && knownCurrencies == other.knownCurrencies
    }

    mutating func scope(to tail: Tail, totals: [String: PayReceiptTotal], codes: Set<String>) throws {
        guard self.tail == nil, tail.count >= history.count, history.last.map({ $0.recorded <= tail.recorded }) ?? true,
              Set(unmatched.keys).isSubset(of: totals.keys) else { throw Issue.stale }
        var outside = [String: PayReceiptTotal]()
        for (code, amount) in totals {
            let rest = try amount.subtracting(unmatched[code] ?? .zero)
            guard rest.decimal >= 0 else { throw Issue.stale }
            outside[code] = rest
        }
        omitted = outside
        unmatched = totals
        knownCurrencies = codes
        self.tail = tail
    }

    /// Resolve adjacent or explicitly requested destinations without
    /// replaying their postings. Only the write transaction can bind a new ID.
    mutating func reference(_ value: PayBucket) throws {
        if let existing = buckets[value.id] {
            guard existing == value else { throw Issue.stale }
            return
        }
        guard !reserved.contains(value.id), windows[key(value)] == nil,
              calendarIndex[value.calendar] != nil else { throw Issue.stale }
        register([value])
    }

    mutating func priorPayments(_ amount: PayNumber, for destination: PayBucket) throws {
        guard buckets[destination.id] == destination, amount.decimal >= 0, receipts.isEmpty else { throw Issue.stale }
        paid[destination.id] = try PayReceiptTotal.zero.adding(amount, historical: true)
    }

    init(profile: UUID) {
        self.profile = profile
        timeline = PayTimeline(profile: profile)
    }

    init(profile: UUID, replay events: [PayEvent]) throws {
        self.init(profile: profile)
        for event in events {
            try Task.checkCancellation()
            guard try append(event) else { throw Issue.duplicate }
        }
    }

    func registered(_ period: PayPeriodCalendar.Period, currency: PayCurrency) -> PayBucket? {
        let key = Window(calendar: period.calendar, first: period.first, currency: currency.code)
        return windows[key].flatMap { buckets[$0] }
    }

    func factors(for bucket: PayBucket, version: UUID) -> (id: UUID, value: PayInputs)? {
        let key = EntryKey(period: bucket.id, version: version)
        guard buckets[bucket.id] == bucket, let id = inputs[key],
              let event = indices[id].map({ history[$0] }) ?? previousInput, event.id == id,
              case let .factors(value, _, _) = event.entry else { return nil }
        return (id, value)
    }

    /// A single previous answer is sufficient to validate a replacement.
    /// Other periods contribute only the unit IDs needed to detect reuse.
    mutating func observeHead(_ event: PayEvent, editing: Bool = false, matching: Set<UUID>? = nil) throws {
        guard event.profile == profile, tail != nil,
              case let .factors(value, bucket, _) = event.entry else { throw Issue.stale }
        let key = EntryKey(period: bucket.id, version: value.version)
        if let current = inputs[key] {
            guard current == event.id else { throw Issue.stale }
            return
        }
        if editing {
            guard previousInput == nil, buckets[bucket.id] == bucket else { throw Issue.stale }
            previousInput = event
            inputs[key] = event.id
        } else {
            let all = value.units
            let units = matching.map { all.intersection($0) } ?? all
            if !units.isEmpty { outsideUnits[key] = UnitLink(bucket: bucket, units: units) }
        }
    }

    mutating func checkCurrentUnits() throws {
        assignedUnits = try assignments(using: timeline)
    }

    func period(for bucket: PayBucket) throws -> PayPeriodCalendar.Period {
        guard let index = calendarIndex[bucket.calendar] else { throw Issue.unknownPeriod }
        return try bucket.resolve(in: calendars[index])
    }

    private func key(_ bucket: PayBucket) -> Window {
        Window(calendar: bucket.calendar, first: bucket.first, currency: bucket.currency.code)
    }

    private func check(_ destinations: [PayBucket], currency: PayCurrency, eventID: UUID) throws {
        var keys = Set<Window>()
        var ids = Set<UUID>()
        for bucket in destinations {
            guard bucket.currency == currency else { throw Issue.wrongCurrency }
            let identity = key(bucket)
            guard keys.insert(identity).inserted, ids.insert(bucket.id).inserted,
                  bucket.id != eventID else { throw Issue.duplicate }
            if let known = buckets[bucket.id] {
                guard known == bucket else { throw Issue.duplicate }
            } else {
                guard !reserved.contains(bucket.id), windows[identity] == nil else { throw Issue.duplicate }
                _ = try period(for: bucket)
            }
        }
    }

    private mutating func register(_ destinations: [PayBucket]) {
        for bucket in destinations {
            windows[key(bucket)] = bucket.id
            buckets[bucket.id] = bucket
            reserved.insert(bucket.id)
        }
    }

    /// An old decision remains readable in history. Only live assignments
    /// reserve IDs. A cancellation may expose an older version again, so
    /// rebuild and check the new set before committing the timeline.
    private func assignments(using next: PayTimeline) throws -> [UUID: EntryKey] {
        var result = [UUID: EntryKey]()
        func include(_ key: EntryKey, bucket: PayBucket, units: Set<UUID>) throws {
            guard !units.isEmpty else { return }
            let period = try period(for: bucket)
            guard period.coverage.spans.contains(where: { span in
                next.slices(in: span).contains { $0.version?.id == key.version }
            }) else { return }
            for unit in units {
                guard result.updateValue(key, forKey: unit) == nil else { throw Issue.duplicate }
            }
        }
        for (key, id) in inputs {
            guard let event = indices[id].map({ history[$0] }) ?? previousInput, event.id == id,
                  case .factors(let input, let bucket, _) = event.entry else { throw Issue.stale }
            try include(key, bucket: bucket, units: input.units)
        }
        for (key, link) in outsideUnits {
            try include(key, bucket: link.bucket, units: link.units)
        }
        return result
    }

    /// An identical command can be retried after a lost response. Conflicting
    /// IDs, stale edits, corrupt references and out-of-order time fail closed.
    @discardableResult
    mutating func append(_ event: PayEvent, historical: Bool = false) throws -> Bool {
        guard event.profile == profile else { throw Issue.wrongProfile }
        if let index = indices[event.id] {
            guard history[index] == event else { throw Issue.duplicate }
            return false
        }
        guard !reserved.contains(event.id) else { throw Issue.duplicate }
        let clock = WorkCalendar(timeZone: .gmt)
        func valid(_ time: Date) -> Bool {
            time.timeIntervalSinceReferenceDate.isFinite && time <= event.recorded &&
                clock.localDay(containing: time) != nil
        }
        guard valid(event.recorded), lastDate.map({ $0 <= event.recorded }) ?? true
        else { throw Issue.invalidTime }
        switch event.entry {
        case let .calendar(value, credit):
            if value.id == event.id {
                // Keep every original definition distinct, including legacy
                // calendars that happen to have identical boundaries.
                credits[value.id] = credit
                calendarIndex[value.id] = calendars.count
                calendars.append(value)
            } else {
                guard let index = calendarIndex[value.id] else { throw Issue.unknownPeriod }
                let source = calendars[index]
                guard value.sharesPeriod(with: source, credit: credit, original: credits[value.id]),
                      value.payments != source.payments else { throw Issue.invalidInputs }
                // Rebuild the latest schedule in place. The original event and
                // every revision remain in history. Never reorder calendars.
                calendars[index] = value
            }
        case .change(let change):
            guard change.id == event.id, change.recorded == event.recorded else { throw Issue.invalidInputs }
            if let id = change.replacement?.id, reserved.contains(id) { throw Issue.duplicate }
            var next = timeline
            guard try next.apply(change) else { throw Issue.duplicate }
            assignedUnits = try assignments(using: next)
            timeline = next
            if let id = change.replacement?.id { reserved.insert(id) }
        case .receipt(let receipt):
            let payment = receipt.payment
            guard valid(receipt.received), receipt.purpose.hasPayReason,
                  payment.id == event.id,
                  Set(receipt.destinations.map(\.id)) == Set(payment.allocations.keys)
            else { throw Issue.invalidReceipt }
            // Validate every aggregate before mutating the ledger. A payment
            // that fits alone can still overflow a period or the global pool.
            let code = payment.amount.currency.code
            let balance = try (unmatched[code] ?? .zero).adding(payment.unallocated(), historical: historical)
            let totals = try payment.allocations.map { id, amount in
                (id, try (paid[id] ?? .zero).adding(amount, historical: historical))
            }
            try check(receipt.destinations, currency: payment.amount.currency, eventID: event.id)
            unmatched[code] = balance
            for (id, total) in totals { paid[id] = total }
            register(receipt.destinations)
            receipts.append(receipt)
        case let .adjustment(value, date, destination):
            guard valid(date), value.id == event.id, value.period == destination.id,
                  value.reason.hasPayReason, value.amount.amount.decimal > 0
            else { throw Issue.invalidAdjustment }
            try check([destination], currency: value.amount.currency, eventID: event.id)
            register([destination])
            adjustments.append(value)
        case let .factors(value, destination, replacing):
            let entry = EntryKey(period: destination.id, version: value.version)
            guard inputs[entry] == replacing else { throw Issue.stale }
            guard let version = timeline.active.first(where: { $0.id == value.version })
            else { throw Issue.unknownVersion }
            try check([destination], currency: version.rules.currency, eventID: event.id)
            let period = try period(for: destination)
            let coverage = IntervalSet(period.coverage.spans.flatMap {
                timeline.slices(in: $0).filter { $0.version?.id == version.id }.map(\.interval)
            })
            let prior = factors(for: destination, version: version.id)?.value
            try value.validate(version: version, coverage: coverage, previous: prior)
            if let first = coverage.spans.first, first.start > event.recorded, value.containsEarnings {
                throw Issue.invalidTime
            }
            let units = value.units
            for unit in units {
                if let existing = assignedUnits[unit], existing != entry { throw Issue.duplicate }
            }
            if let previous = prior {
                for unit in previous.units { assignedUnits[unit] = nil }
            }
            for unit in units { assignedUnits[unit] = entry }
            register([destination])
            inputs[entry] = event.id
        }
        reserved.insert(event.id)
        indices[event.id] = history.count
        history.append(event)
        if let tail { self.tail = Tail(count: tail.count + 1, id: event.id, recorded: event.recorded) }
        return true
    }
}
