import Foundation

/// One explicit input sheet per currency, period and rate version.
/// A missing forecast is distinct from a user entering no more production.
struct PayInputs: Codable, Sendable, Equatable {
    enum Input: Codable, Sendable, Equatable {
        case units(String, earned: [UUID], remaining: [UUID]?)
        case quantity(String, earned: PayNumber, remaining: PayNumber?)
        case share(PayMeasure, earned: PayNumber, projected: PayNumber?, target: PayNumber)
        case eligible(PayMark, [WorkInterval])
        /// Apply the premium only after this much paid time in this version
        /// of this period. A zero threshold explicitly covers all paid time.
        case afterPaidMilliseconds(Int64)

        var key: PayCheckField {
            switch self {
            case .units(let name, _, _): .units(name)
            case .quantity(let name, _, _): .quantity(name)
            case .share(let measure, _, _, _): .share(measure)
            case .eligible(let mark, _): .eligibility(mark)
            case .afterPaidMilliseconds: .eligibility(.overtime)
            }
        }
    }

    let version: UUID
    let fields: [Input]

    var containsEarnings: Bool {
        fields.contains { value in
            switch value {
            case .quantity(_, let earned, _), .share(_, let earned, _, _): earned.decimal > 0
            case .units(_, let earned, _): !earned.isEmpty
            case .eligible, .afterPaidMilliseconds: false
            }
        }
    }

    var units: Set<UUID> {
        var result = Set<UUID>()
        for case let .units(_, actual, remaining) in fields {
            result.formUnion(actual)
            result.formUnion(remaining ?? [])
        }
        return result
    }

    func validate(version: PayTimeline.Version, coverage: IntervalSet, previous: PayInputs? = nil) throws {
        guard self.version == version.id, !coverage.spans.isEmpty else { throw PayBook.Issue.unknownVersion }
        let required = Set(PayCheckField.fields(version.rules))
        var seen = Set<PayCheckField>()
        for field in fields {
            guard required.contains(field.key), seen.insert(field.key).inserted else { throw PayBook.Issue.invalidInputs }
            switch field {
            case let .units(_, actual, extra):
                let all = actual + (extra ?? [])
                guard all.count == Set(all).count else { throw PayBook.Issue.duplicate }
            case let .quantity(_, actual, extra):
                guard actual.decimal >= 0, extra.map({ $0.decimal >= 0 }) ?? true else { throw PayBook.Issue.invalidInputs }
            case let .share(_, actual, projected, _):
                guard projected.map({ $0.decimal >= actual.decimal }) ?? true else { throw PayBook.Issue.invalidInputs }
            case let .eligible(_, intervals):
                // An unchanged historical window may extend beyond a new
                // version boundary. It only contributes inside paid time.
                if previous?.version == self.version, previous?.fields.contains(field) == true { continue }
                guard intervals.allSatisfy({ coverage.clipped(to: $0).spans == [$0] }) else {
                    throw PayBook.Issue.invalidInputs
                }
            case let .afterPaidMilliseconds(milliseconds):
                guard milliseconds >= 0 else { throw PayBook.Issue.invalidInputs }
            }
        }
        for forecast in [false, true] {
            var facts = PayFacts()
            try apply(to: &facts, forecast: forecast)
            try facts.validate()
        }
    }

    func apply(to facts: inout PayFacts, forecast: Bool) throws {
        for field in fields {
            switch field {
            case let .units(code, actual, extra):
                facts.units[code] = forecast ? extra.map { actual + $0 } : actual
            case let .quantity(code, actual, extra):
                facts.quantities[code] = forecast ? try extra.map { try actual.adding($0) } : actual
            case let .share(measure, earned, projected, target):
                facts.shares[measure] = (forecast ? projected : earned).map { PayShare(earned: $0, target: target) }
            case .eligible, .afterPaidMilliseconds: break
            }
        }
    }

    func eligibility(paid: IntervalSet) throws -> [PayMark: IntervalSet] {
        var result = [PayMark: IntervalSet]()
        for field in fields {
            switch field {
            case let .eligible(mark, intervals):
                result[mark] = IntervalSet(intervals)
            case .afterPaidMilliseconds(var remaining):
                var spans = [WorkInterval]()
                for span in paid.spans {
                    let start = try PayClock.instant(span.start)
                    let duration = try PayClock.instant(span.end) - start
                    if duration <= remaining {
                        remaining -= duration
                    } else {
                        let boundary = Date(timeIntervalSinceReferenceDate: Double(start + remaining) / 1000)
                        if let tail = WorkInterval(start: max(span.start, boundary), end: span.end) { spans.append(tail) }
                        remaining = 0
                    }
                }
                result[.overtime] = IntervalSet(spans)
            case .units, .quantity, .share: break
            }
        }
        return result
    }
}
