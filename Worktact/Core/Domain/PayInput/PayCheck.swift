import Foundation

/// Inputs are keyed by the same unit or measure as the calculator. Shared units are entered once.
enum PayCheckField: Hashable, Sendable {
    case units(String), quantity(String), share(PayMeasure), eligibility(PayMark)

    var isHours: Bool {
        self == .share(.actualMilliseconds) || self == .share(.plannedMilliseconds)
    }

    static func fields(_ rules: PayRules) -> [Self] {
        var result: [Self] = []
        func append(_ field: Self) {
            if !result.contains(field) { result.append(field) }
        }
        func fixed(_ basis: PayFixedBasis) {
            switch basis {
            case .perUnit(let code): append(.units(code))
            case .period(.proportion(let measure)): append(.share(measure))
            case .period(.full): break
            }
        }
        for item in rules.bases {
            switch item.formula {
            case .hourly: break
            case .fixed(_, let basis): fixed(basis)
            case .salary(_, let basis): fixed(.period(basis))
            case .piece(_, let code): append(.quantity(code))
            }
        }
        for item in rules.additions {
            switch item.formula {
            case .percent: break
            case .fixed(_, let basis): fixed(basis)
            case .premium(let marks, _):
                if marks.contains(.overtime) { append(.eligibility(.overtime)) }
                let codes: [String] = marks.compactMap {
                    if case .custom(let code) = $0 { return code }
                    return nil
                }
                for code in codes.sorted() { append(.eligibility(.custom(code))) }
            }
        }
        for item in rules.deductions {
            if case .fixed(_, let basis) = item.formula { fixed(basis) }
        }
        return result
    }
}

/// Shared inputs stay beside the proposed version. A field used only by
/// the old rules belongs inside the optional comparison.
struct PayCheckInputs {
    let current: [PayCheckField]
    let comparison: [PayCheckField]

    init(proposed: PayRules, original: PayRules?) {
        let fields = PayCheckField.fields(proposed)
        current = fields
        comparison = original.map { PayCheckField.fields($0).filter { !fields.contains($0) } } ?? []
    }
}

struct PayCheckWindow: Equatable, Sendable {
    var start: Date
    var end: Date
    var interval: WorkInterval? { WorkInterval(start: start, end: end) }
}

struct PayCheckBreak: Identifiable, Equatable, Sendable {
    let id = UUID()
    var window: PayCheckWindow
    var paid: Bool?
}

struct PayCheckValue: Equatable, Sendable {
    enum Extent: Hashable, Sendable { case excluded, entire, part }

    var first = ""
    var second = ""
    var extent: Extent?
    var window: PayCheckWindow

    private func portion(_ text: String, hours: Bool) throws -> PayNumber {
        let number = try PayComponentDraft.number(text)
        guard hours else { return number }
        let milliseconds = number.decimal * 3_600_000
        guard milliseconds == 0 || milliseconds.exponent >= 0,
              let result = try? PayNumber(milliseconds.description) else { throw PayDraftIssue.share }
        return result
    }

    func apply(_ key: PayCheckField, to facts: inout PayFacts, work: WorkInterval,
               eligibility: inout [PayMark: IntervalSet]) throws {
        switch key {
        case .units(let name):
            guard !first.isEmpty else { return }
            guard first.utf8.allSatisfy({ (48...57).contains($0) }), let count = Int(first),
                  (0...10_000).contains(count) else { throw PayDraftIssue.count }
            facts.units[name] = (0..<count).map { _ in UUID() }
        case .quantity(let name):
            if !first.isEmpty { facts.quantities[name] = try PayComponentDraft.number(first) }
        case .share(let measure):
            let earned = first.isEmpty ? nil : try portion(first, hours: key.isHours)
            let target = second.isEmpty ? nil : try portion(second, hours: key.isHours)
            if let target, target.decimal == 0 { throw PayDraftIssue.share }
            if let earned, let target {
                guard earned.decimal <= target.decimal else { throw PayDraftIssue.share }
                facts.shares[measure] = PayShare(earned: earned, target: target)
            }
        case .eligibility(let mark):
            switch extent {
            case .excluded: eligibility[mark] = IntervalSet([])
            case .entire: eligibility[mark] = IntervalSet([work])
            case .part:
                guard let span = window.interval, span.intersection(work) == span else {
                    throw PayDraftIssue.eligibility
                }
                eligibility[mark] = IntervalSet([span])
            // Only PayClock knows whether any paid segment needs this mark.
            case nil: break
            }
        }
    }
}

struct PayCheckSample: Equatable, Sendable {
    var work: PayCheckWindow
    var customPeriod = false
    var period: PayCheckWindow
    var breaks: [PayCheckBreak] = []
    var values: [PayCheckField: PayCheckValue] = [:]

    init(start: Date) {
        work = PayCheckWindow(start: start, end: start.addingTimeInterval(12 * 3600))
        period = work
    }

    func evaluate(_ version: PayTimeline.Version) throws -> PayCheckResult {
        guard let span = work.interval, span.seconds <= 31 * 24 * 3600 else { throw PayDraftIssue.interval }
        guard let bounds = customPeriod ? period.interval : span,
              bounds.intersection(span) != nil else { throw PayDraftIssue.period }
        let rests = try breaks.map { row -> PayClock.Rest in
            guard let paid = row.paid, let interval = row.window.interval else { throw PayDraftIssue.rest }
            return .init(interval: interval, paid: paid)
        }
        var facts = PayFacts()
        var eligibility: [PayMark: IntervalSet] = [:]
        for key in PayCheckField.fields(version.rules) {
            try (values[key] ?? PayCheckValue(window: work)).apply(
                key, to: &facts, work: span, eligibility: &eligibility
            )
        }
        // Price the same example under each recipe, independent of the real effective date.
        let example = PayTimeline.Version(
            id: version.id, effective: bounds.start, rules: version.rules, zone: version.zone,
            night: version.night, specialDays: version.specialDays, labels: version.labels
        )
        let portions: [PayClock.Portion]
        do {
            portions = try PayClock.project(
                in: bounds, timeline: example.editorTimeline(),
                work: [.init(interval: span, breaks: rests)], eligibility: eligibility
            )
        } catch PayClock.Issue.missingEligibility {
            throw PayDraftIssue.eligibility
        }
        let segments = portions.flatMap(\.segments)
        facts.segments = segments
        let estimate = try PayCalculator(version.rules).calculate(facts)
        return PayCheckResult(estimate: estimate, paidMilliseconds: segments.reduce(0) { $0 + $1.milliseconds })
    }
}

struct PayCheckResult: Equatable, Sendable {
    let estimate: PayEstimate
    let paidMilliseconds: Int64
}

struct PayCheckRequest: Equatable, Sendable {
    let version: PayTimeline.Version
    let sample: PayCheckSample

    // The original is displayed for comparison only. Keep it distinct
    // even if the edited version still equals the original.
    let isOriginal: Bool

    init(version: PayTimeline.Version, sample: PayCheckSample, isOriginal: Bool = false) {
        self.version = version
        self.isOriginal = isOriginal
        var relevant = sample
        let fields = Set(PayCheckField.fields(version.rules))
        relevant.values = sample.values.filter { fields.contains($0.key) }
        self.sample = relevant
    }

    struct Failure {
        let components: [UUID]
        let blocksSave: Bool
    }

    func failure(_ error: any Error) -> Failure {
        let components: [UUID]
        switch error {
        case PayError.overlappingPremiums(let ids): components = ids
        case PayError.negativeBasis(let id): components = [id]
        case PayError.precisionLimit: components = []
        default: return Failure(components: [], blocksSave: false)
        }
        return Failure(components: components, blocksSave: !isOriginal)
    }

    @concurrent func result() async throws -> PayCheckResult {
        try Task.checkCancellation()
        return try sample.evaluate(version)
    }
}
