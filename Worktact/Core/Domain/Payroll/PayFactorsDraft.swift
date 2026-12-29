import Foundation

/// Transient values belong to a version of an input sheet, not the rules.
struct PayFactorsDraft: Equatable, Sendable {
    enum Eligibility: Hashable, Sendable { case none, entire, windows, after }

    struct Range: Identifiable, Equatable, Sendable {
        let id = UUID()
        var start: Date
        var end: Date
    }

    struct Row: Identifiable, Equatable, Sendable {
        let key: PayCheckField
        var id: PayCheckField { key }
        var actual = ""
        var future = ""
        var target = ""
        var mode: Eligibility?
        var periods: [Range] = []
        var originalUnits = [UUID]()

        /// A confirmation applies only to the same row and unchanged interval.
        mutating func removeWindow(_ selected: Range, at index: Int, for mark: PayMark) {
            guard key == .eligibility(mark), mode == .windows,
                  periods.indices.contains(index), periods[index] == selected else { return }
            periods.remove(at: index)
        }

        private func number(_ text: String) throws -> PayNumber {
            let x = try PayComponentDraft.number(text)
            guard key.isHours else { return x }
            let ms = x.decimal * 3_600_000
            guard ms == 0 || ms.exponent >= 0 else { throw PayDraftIssue.share }
            return try PayNumber(ms.description)
        }

        private func count(_ raw: String) throws -> Int {
            // Each assigned ID needs 39 bytes in the archive. Reject a single
            // impossible record before allocating an array from user input.
            guard raw.utf8.allSatisfy({ (48...57).contains($0) }), let value = Int(raw),
                  value >= 0, value <= 16 * 1024 * 1024 / 39 else { throw PayDraftIssue.count }
            return value
        }

        func input(in coverage: IntervalSet, original: Row? = nil, previous: PayInputs.Input? = nil) throws -> PayInputs.Input? {
            switch key {
            case .units(let title):
                if actual.isEmpty && future.isEmpty { return nil }
                let done = try count(actual)
                let more = future.isEmpty ? nil : try count(future)
                let size = done + (more ?? 0)
                guard size <= 16 * 1024 * 1024 / 39 else { throw PayDraftIssue.count }
                var units = Array(originalUnits.prefix(size))
                for _ in units.count..<size { units.append(UUID()) }
                return .units(title, earned: Array(units.prefix(done)), remaining: more.map { Array(units.suffix($0)) })
            case .quantity(let title):
                if actual.isEmpty && future.isEmpty { return nil }
                return try .quantity(title, earned: number(actual), remaining: future.isEmpty ? nil : number(future))
            case .share(let measure):
                if actual.isEmpty && target.isEmpty && future.isEmpty { return nil }
                if case let .share(_, done, projected, total) = previous, let original {
                    let completed = try original.actual == actual ? done : number(actual)
                    let expected = try original.future == future ? projected : (future.isEmpty ? nil : number(future))
                    let goal = try original.target == target ? total : number(target)
                    return .share(measure, earned: completed, projected: expected, target: goal)
                }
                return try .share(measure, earned: number(actual), projected: future.isEmpty ? nil : number(future),
                                  target: number(target))
            case .eligibility(let mark):
                guard let mode else { return nil }
                switch mode {
                case .none: return .eligible(mark, [])
                case .entire: return .eligible(mark, coverage.spans)
                case .after:
                    let hours = try PayComponentDraft.number(actual)
                    let value = hours.decimal * 3_600_000
                    guard mark == .overtime, let threshold = Int64(value.description) else {
                        throw PayDraftIssue.eligibility
                    }
                    return .afterPaidMilliseconds(threshold)
                case .windows:
                    guard !periods.isEmpty else { throw PayDraftIssue.eligibility }
                    return try .eligible(mark, periods.map {
                        guard let span = WorkInterval(start: $0.start, end: $0.end),
                              coverage.clipped(to: span).spans == [span] else { throw PayDraftIssue.eligibility }
                        return span
                    })
                }
            }
        }
    }

    let version: PayTimeline.Version
    let coverage: IntervalSet
    private let stored: PayInputs?
    private let initial: [Row]
    var rows: [Row]

    init(component: PayProjection.Component, stored: PayInputs?) {
        version = component.version
        coverage = component.coverage
        self.stored = stored
        let assembled = PayCheckField.fields(component.version.rules).map { key in
            var row = Row(key: key)
            guard let value = stored?.fields.first(where: { $0.key == key }) else { return row }
            switch value {
            case let .quantity(_, done, more):
                row.actual = done.decimal.description
                row.future = more?.decimal.description ?? ""
            case let .units(_, done, more):
                row.originalUnits = done + (more ?? [])
                row.actual = String(done.count)
                row.future = more.map { String($0.count) } ?? ""
            case let .share(_, done, projected, target):
                let divisor: Decimal = key.isHours ? 3_600_000 : 1
                row.actual = (done.decimal / divisor).description
                row.future = projected.map { ($0.decimal / divisor).description } ?? ""
                row.target = (target.decimal / divisor).description
            case .afterPaidMilliseconds(let threshold):
                row.mode = .after
                row.actual = (Decimal(threshold) / 3_600_000).description
            case .eligible(_, let spans):
                row.mode = spans.isEmpty ? Eligibility.none : (spans == component.coverage.spans ? .entire : .windows)
                row.periods = spans.map { Range(start: $0.start, end: $0.end) }
            }
            return row
        }
        rows = assembled
        initial = assembled
    }

    func validated() throws -> PayInputs {
        let input = try PayInputs(version: version.id, fields: rows.compactMap { row in
            let old = stored?.fields.first(where: { $0.key == row.key })
            let original = initial.first(where: { $0.key == row.key })
            if original == row, let old { return old }
            return try row.input(in: coverage, original: original, previous: old)
        })
        try input.validate(version: version, coverage: coverage, previous: stored)
        return input
    }
}
