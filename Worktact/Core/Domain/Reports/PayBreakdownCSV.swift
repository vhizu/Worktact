import Foundation

/// Long format with a distinct total row. A missing component is flagged
/// and never exported as a known zero. One invocation covers one rule slice.
struct PayBreakdownCSV {
    enum Kind: String, Sendable { case actual, remainingForecast, combinedForecast }
    enum Problem: Error { case mismatchedCalculation, invalidRange }
    private let rows: CSVRows

    init() throws {
        rows = try CSVRows(columns: [
            "profile_id", "period_id", "version_id", "start_utc", "end_exclusive_utc", "zone",
            "kind", "currency", "row", "component_id", "label", "factor", "value", "target",
            "unit", "amount", "gross", "deducted", "net", "status"
        ])
    }

    var header: Data { rows.header }

    /// Use the applied snapshot rather than recalculating history for export.
    func write(profile: UUID, period: UUID, slice: PayTimeline.Slice, kind: Kind, estimate: PayEstimate,
               append: (Data) throws -> Void) throws {
        typealias Field = CSVRows.Field
        guard let version = slice.version, version.effective <= slice.interval.start else { throw Problem.invalidRange }
        let rules = version.rules
        let ids = rules.bases.map(\.id) + rules.additions.map(\.id) + rules.deductions.map(\.id)
        let groups = Array(repeating: PayLine.Group.base, count: rules.bases.count) +
            Array(repeating: PayLine.Group.addition, count: rules.additions.count) +
            Array(repeating: PayLine.Group.deduction, count: rules.deductions.count)
        guard ids == estimate.lines.map(\.id), groups == estimate.lines.map(\.group),
              ids.count == Set(ids).count, ids.count == version.labels.count else { throw Problem.mismatchedCalculation }
        var names: [UUID: String] = [:]
        for label in version.labels {
            guard label.text.hasPayLabel, names.updateValue(label.text, forKey: label.component) == nil
            else { throw Problem.mismatchedCalculation }
        }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let common: [Field] = [
            .text(profile.uuidString), .text(period.uuidString), .text(version.id.uuidString),
            .text(slice.interval.start.formatted(style)), .text(slice.interval.end.formatted(style)),
            .text(version.zone), .text(kind.rawValue), .text(rules.currency.code)
        ]
        func amount(_ money: PayMoney?) throws -> Field {
            guard let money else { return .empty }
            guard money.currency == rules.currency else { throw Problem.mismatchedCalculation }
            return .number(money.amount)
        }
        func factors(_ factor: PayFactor, unitID: UUID) throws -> [Field] {
            switch factor {
            case .milliseconds(let n): return [.text("duration"), .integer(n), .empty, .text("ms")]
            case .units(let n): return [.text("units"), .integer(Int64(n)), .empty, .text("count")]
            case .fullPeriod: return [.text("period"), .integer(1), .empty, .text("period")]
            case .proportion(let share):
                return [.text("share"), .number(share.earned), .number(share.target), .text("ratio")]
            case .quantity(let n):
                guard let row = rules.bases.first(where: { $0.id == unitID }),
                      case .piece(_, let unit) = row.formula else { throw Problem.mismatchedCalculation }
                return [.text("quantity"), .number(n), .empty, .text(unit)]
            case .subtotal(let value):
                return try [.text("subtotal"), amount(value), .empty, .text(rules.currency.code)]
            }
        }
        var lines: [Data] = []
        var base: PayNumber? = .zero
        var gross: PayNumber? = .zero
        var deductions: PayNumber? = .zero
        for line in estimate.lines {
            try Task.checkCancellation()
            guard let label = names[line.id] else { throw Problem.mismatchedCalculation }
            let group: String = switch line.group {
            case .base: "base"
            case .addition: "addition"
            case .deduction: "deduction"
            }
            var fields = common + [.text(group), .text(line.id.uuidString), .text(label)]
            let value: PayNumber?
            switch line.result {
            case let .calculated(money, using: factor):
                fields += try factors(factor, unitID: line.id)
                fields += [try amount(money), .empty, .empty, .empty, .text("known")]
                value = money.amount
            case .incomplete:
                fields += Array(repeating: Field.empty, count: 8) + [.text("incomplete")]
                value = nil
            }
            switch line.group {
            case .base:
                base = try value.flatMap { try base?.adding($0) }
                gross = base
            case .addition: gross = try value.flatMap { try gross?.adding($0) }
            case .deduction: deductions = try value.flatMap { try deductions?.adding($0) }
            }
            lines.append(try rows.record(fields))
        }
        let net = try deductions.flatMap { try gross?.subtracting($0) }
        guard estimate.base?.amount == base, estimate.gross?.amount == gross,
              estimate.deducted?.amount == deductions, estimate.net?.amount == net else {
            throw Problem.mismatchedCalculation
        }
        _ = try amount(estimate.base)
        var total = common + [Field.text("total")] + Array(repeating: Field.empty, count: 7)
        total += [try amount(estimate.gross), try amount(estimate.deducted), try amount(estimate.net),
                  .text(net == nil ? "incomplete" : "known")]
        lines.append(try rows.record(total))
        for data in lines { try append(data) }
    }
}
