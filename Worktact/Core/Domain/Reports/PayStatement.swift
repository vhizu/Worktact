import Foundation

/// All rows are derived from a single profile, currency and valuation time.
struct PayStatement: Sendable {
    enum Stage: String, Sendable { case plan, actual, remainingForecast, combinedForecast }
    enum Kind: String, Sendable {
        case shift, paidBreak, unpaidBreak, unratedShift
        case base, addition, deduction
        case gross, deductions, net, paid, balance, receipt
        case increaseGross, increaseDeduction, refundDeduction, reduceGross
        case unavailableForecast, uncoveredTime, paidTime, unknownArchiveStart
    }
    /// A civil period or a rule version can own disconnected UTC intervals.
    /// One row carries the full coverage so its amount is counted only once.
    enum Timing: Equatable, Sendable {
        case instant(Date)
        case interval(WorkInterval)
        case coverage([WorkInterval])

        var spans: [WorkInterval] {
            switch self {
            case .instant: []
            case .interval(let value): [value]
            case .coverage(let values): values
            }
        }

        var start: Date? {
            if case .instant(let date) = self { return date }
            return spans.count == 1 ? spans.first?.start : nil
        }

        var end: Date? { spans.count == 1 ? spans.first?.end : nil }

        func fragments() throws -> CSVRows.Field {
            guard spans.count > 1 else { return .empty }
            let values = try spans.map {
                try CSVRows.timestamp($0.start) + "/" + CSVRows.timestamp($0.end)
            }
            return .text(values.joined(separator: "|"))
        }
    }

    struct Row: Sendable {
        let stage: Stage
        let kind: Kind
        let timing: Timing
        var start: Date? { timing.start }
        var end: Date? { timing.end }
        var label: String = ""
        var version: UUID?
        var reference: UUID?
        var value: PayNumber?
        var target: PayNumber?
        var unit: String = ""
        var amount: PayNumber?
        var incomplete: Bool = false
        var customUnit: Bool = false
    }

    let profile: UUID
    let name: String
    let zone: String
    let currency: PayCurrency
    let asOf: Date
    let period: PayPeriodCalendar.Period
    enum Forecast: Equatable, Sendable { case archived, unavailable, calculated }
    let forecast: Forecast
    let rows: [Row]
    let bucket: PayBucket

    init(book: PayBook, bucket: PayBucket, name: String, source: PayWorkSource,
         labels: [PayWorkSource.Origin: String], asOf: Date) throws {
        let value = try PayProjection(book: book, bucket: bucket, source: source, asOf: asOf,
                                      reportingNegativeBasis: true)
        guard let calendar = book.calendars.first(where: { $0.id == bucket.calendar }) else {
            throw PayBook.Issue.unknownPeriod
        }
        self.bucket = bucket
        self.name = name
        profile = book.profile
        zone = calendar.zone
        currency = bucket.currency
        self.asOf = asOf
        period = value.period
        let scope = Timing.coverage(value.period.coverage.spans)
        var result = [Row]()
        func summary(_ stage: Stage, _ kind: Kind, _ amount: PayMoney?) {
            result.append(Row(stage: stage, kind: kind, timing: scope,
                              amount: amount?.amount, incomplete: amount == nil))
        }
        func totals(_ stage: Stage, _ input: PayProjection.Totals) throws {
            let settlement = input.settlement
            summary(stage, .gross, settlement.gross)
            summary(stage, .deductions, settlement.deductions)
            summary(stage, .net, settlement.net)
            if stage == .actual { summary(stage, .paid, settlement.paid) }
            summary(stage, .balance, settlement.balance)
            result.append(try Row(stage: stage, kind: .paidTime, timing: scope,
                                  value: PayNumber(String(input.milliseconds)), unit: "ms",
                                  incomplete: !input.uncovered.spans.isEmpty))
            for span in input.uncovered.spans {
                result.append(Row(stage: stage, kind: .uncoveredTime, timing: .interval(span), incomplete: true))
            }
        }
        try totals(.actual, value.actual)
        if value.archiveHistoryIncomplete {
            result.append(Row(stage: .actual, kind: .unknownArchiveStart, timing: scope, incomplete: true))
        }
        if let combined = value.combined {
            forecast = .calculated
            summary(.remainingForecast, .gross, value.remainingGross)
            try totals(.combinedForecast, combined)
        } else if source.historyOnly {
            forecast = .archived
        } else {
            forecast = .unavailable
            result.append(Row(stage: .combinedForecast, kind: .unavailableForecast, timing: scope, incomplete: true))
        }
        for event in book.history {
            try Task.checkCancellation()
            switch event.entry {
            case .receipt(let receipt):
                if let amount = receipt.payment.allocations[bucket.id] {
                    result.append(Row(stage: .actual, kind: .receipt, timing: .instant(receipt.received),
                                      label: receipt.purpose, reference: event.id, amount: amount))
                }
            case let .adjustment(delta, date, destination) where destination.id == bucket.id:
                let kind: Kind = switch delta.direction {
                case .increaseGross: .increaseGross
                case .increaseDeduction: .increaseDeduction
                case .reduceGross: .reduceGross
                case .refundDeduction: .refundDeduction
                }
                result.append(Row(stage: .actual, kind: kind, timing: .instant(date),
                                  label: delta.reason, reference: event.id, amount: delta.amount.amount))
            default: continue
            }
        }
        try Self.details(value.actual, stage: .actual, append: { result.append($0) })
        if let combined = value.combined {
            try Self.details(combined, stage: .combinedForecast, append: { result.append($0) })
        }

        // The schedule is a reference, not a second set of earnings. Only
        // reconciled remaining time contributes to the combined projection.
        var times = [(Date, Row)]()
        func interval(_ span: WorkInterval, _ kind: Kind, _ stage: Stage, _ origin: PayWorkSource.Origin,
                      _ version: UUID?, _ paid: IntervalSet) throws {
            var ticks: Int64 = 0
            for item in paid.clipped(to: span).spans {
                ticks += try PayClock.instant(item.end) - PayClock.instant(item.start)
            }
            let identity: UUID?
            if case let .fact(id) = origin { identity = id } else { identity = nil }
            times.append((span.start, try Row(stage: stage, kind: kind, timing: .interval(span),
                                 label: labels[origin] ?? "", version: version, reference: identity,
                                 value: PayNumber(String(ticks)), unit: "ms",
                                 incomplete: version == nil || (stage == .remainingForecast && value.forecastIssue != nil))))
        }
        func collect(_ origin: PayWorkSource.Origin, _ work: PayClock.Work, _ stage: Stage) throws {
            let scope = value.period.coverage.clipped(to: work.interval)
            guard !scope.spans.isEmpty else { return }
            let paid = try PayClock.paidTime([work])
            for fragment in scope.spans {
                for slice in book.timeline.slices(in: fragment) {
                    if let version = slice.version, version.rules.currency != bucket.currency { continue }
                    let id = slice.version?.id
                    try interval(slice.interval, id == nil ? .unratedShift : .shift, stage, origin, id, paid)
                    for pause in work.breaks {
                        if let part = pause.interval.intersection(slice.interval) {
                            try interval(part, pause.paid ? .paidBreak : .unpaidBreak, stage, origin, id, IntervalSet([part]))
                        }
                    }
                }
            }
        }
        for plan in source.plans {
            for part in plan.intervals {
                let end = source.historyOnly ? min(part.end, asOf) : part.end
                guard let span = WorkInterval(start: part.start, end: end) else { continue }
                try collect(.plan(plan.link), PayClock.Work(interval: span, breaks: []), .plan)
            }
        }
        _ = try source.work(at: asOf) { origin, work, future in
            try collect(origin, work, future ? .remainingForecast : .actual)
        }
        result += times.sorted { $0.0 < $1.0 }.map(\.1)
        rows = result
    }

    private static func details(_ input: PayProjection.Totals, stage: Stage, append: (Row) -> Void) throws {
        for component in input.components {
            let version = component.version
            guard !component.coverage.spans.isEmpty else {
                throw PayBook.Issue.unknownVersion
            }
            let names = Dictionary(uniqueKeysWithValues: version.labels.map { ($0.component, $0.text) })
            let rules = version.rules
            var units = [UUID: String]()
            var custom = Set<UUID>()
            func measure(_ key: PayMeasure) -> String {
                switch key {
                case .plannedMilliseconds: "planned_ms"
                case .actualMilliseconds: "actual_ms"
                case .plannedUnits: "planned_units"
                case .actualUnits: "actual_units"
                case .custom(let name): name
                }
            }
            func use(_ basis: PayFixedBasis, _ id: UUID) {
                switch basis {
                case .period(.full): units[id] = "period"
                case .period(.proportion(let key)):
                    if case .custom = key { custom.insert(id) }
                    units[id] = measure(key)
                case .perUnit(let unit):
                    custom.insert(id)
                    units[id] = unit
                }
            }
            for item in rules.bases {
                switch item.formula {
                case .fixed(_, let basis): use(basis, item.id)
                case .salary(_, let basis): use(.period(basis), item.id)
                case .piece(_, let unit):
                    custom.insert(item.id)
                    units[item.id] = unit
                case .hourly: units[item.id] = "ms"
                }
            }
            for item in rules.additions {
                switch item.formula {
                case .fixed(_, let basis): use(basis, item.id)
                case .premium: units[item.id] = "ms"
                case .percent: units[item.id] = rules.currency.code
                }
            }
            for item in rules.deductions {
                switch item.formula {
                case .fixed(_, let basis): use(basis, item.id)
                case .percent: units[item.id] = rules.currency.code
                }
            }
            for line in component.estimate.lines {
                try Task.checkCancellation()
                let kind: Kind = switch line.group {
                case .base: .base
                case .addition: .addition
                case .deduction: .deduction
                }
                guard let title = names[line.id], let unit = units[line.id] else { throw PayBook.Issue.invalidInputs }
                var item = Row(stage: stage, kind: kind, timing: .coverage(component.coverage.spans),
                               label: title,
                               version: version.id, reference: line.id, unit: unit, customUnit: custom.contains(line.id))
                switch line.result {
                case .incomplete: item.incomplete = true
                case let .calculated(money, using: factor):
                    item.amount = money.amount
                    switch factor {
                    case .milliseconds(let ticks): item.value = try PayNumber(String(ticks))
                    case .units(let count): item.value = try PayNumber(String(count))
                    case .quantity(let count): item.value = count
                    case .proportion(let share): item.value = share.earned; item.target = share.target
                    case .fullPeriod: item.value = try PayNumber("1")
                    case .outsideCredit: item.value = .zero
                    case .subtotal(let money): item.value = money.amount
                    }
                }
                append(item)
            }
        }
    }

    func csv(append: (Data) throws -> Void) throws {
        typealias Field = CSVRows.Field
        let encoder = try CSVRows(columns: [
            "profile_id", "profile", "calendar_id", "period_id", "period_start_utc", "period_end_exclusive_utc",
            "as_of_utc", "zone", "currency", "stage", "kind", "start_utc", "end_exclusive_utc",
            "label", "version_id", "reference_id", "value", "target", "unit", "unit_kind",
            "period_fragments_utc", "row_fragments_utc", "amount", "status"
        ])
        let scope = Timing.coverage(period.coverage.spans)
        let fragments = try scope.fragments()
        func timestamp(_ date: Date?) throws -> Field {
            try date.map { .text(try CSVRows.timestamp($0)) } ?? .empty
        }
        let common: [Field] = try [
            .text(profile.uuidString), .text(name), .text(bucket.calendar.uuidString), .text(bucket.id.uuidString),
            timestamp(scope.start), timestamp(scope.end),
            .text(CSVRows.timestamp(asOf)), .text(zone), .text(currency.code)
        ]
        try append(encoder.header)
        for row in rows {
            try Task.checkCancellation()
            var fields = common
            fields.append(.text(row.stage.rawValue))
            fields.append(.text(row.kind.rawValue))
            fields.append(try timestamp(row.start))
            fields.append(try timestamp(row.end))
            fields.append(.text(row.label))
            fields.append(row.version.map { .text($0.uuidString) } ?? .empty)
            fields.append(row.reference.map { .text($0.uuidString) } ?? .empty)
            fields.append(row.value.map(Field.number) ?? .empty)
            fields.append(row.target.map(Field.number) ?? .empty)
            fields.append(.text(row.unit))
            fields.append(row.unit.isEmpty ? .empty : .text(row.customUnit ? "custom" : "standard"))
            fields.append(fragments)
            fields.append(try row.timing.fragments())
            fields.append(row.amount.map(Field.number) ?? .empty)
            fields.append(.text(row.incomplete ? "incomplete" : "known"))
            try append(encoder.record(fields))
        }
    }
}
