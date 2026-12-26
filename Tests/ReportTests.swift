import Foundation
import Testing
@testable import Worktact

struct ReportTests {
    private let profile = UUID()
    private let date = Date(timeIntervalSince1970: 0)

    @Test func typedFormExportSeparatesVersionsAndGuardsUntrustedText() throws {
        let field = FormField(label: "Value", kind: .number(.init(precision: 2, signed: true, unit: "m")))
        let text = FormField(label: "Note", kind: .paragraph)
        let draft = FormDraft(title: "=X", fields: [field, text])
        var template = try FormTemplate(profileID: profile, schema: draft)
        let before = template.current
        let value = try FormNumber("+0,10")
        let old = try template.makeEntry([.init(fieldID: field.id, value: .number(value)),
                                          .init(fieldID: text.id, value: .text("=1+1"))], basedOn: before.id)
        var next = draft
        next.fields[0].label = "Renamed"
        next.fields.removeLast()
        try template.publish(next, basedOn: before.id)
        let revised = try template.makeEntry([], basedOn: template.current.id)
        let csv = try FormCSV(versions: [before, template.current], locale: Locale(identifier: "ru_RU"))
        let header = String(decoding: csv.header, as: UTF8.self)
        #expect(header.contains("\"'=X v1 · Value (m)"))
        #expect(header.contains("\"'=X v2 · Renamed (m)"))
        let first = String(decoding: try csv.record(old, recorded: date), as: UTF8.self)
        #expect(first.contains("1970-01-01T00:00:00.000Z"))
        #expect(first.hasSuffix("\"'+0,10\",\"'=1+1\",\r\n"))
        let later = String(decoding: try csv.record(revised, recorded: date), as: UTF8.self)
        #expect(later.contains(revised.id.uuidString) && later.hasSuffix(",,,\r\n"))
        let only = try FormCSV(versions: [template.current], locale: Locale(identifier: "en_US"))
        #expect(throws: FormProblem.conflictingVersion) { try only.record(old, recorded: date) }
    }

    private func version() throws -> PayTimeline.Version {
        let currency = try PayCurrency("USD")
        let rate = try PayMoney(amount: PayNumber("5.25"), currency: currency)
        let base = UUID(), other = UUID()
        let rules = try PayRules(currency: currency, rounding: PayRounding(scale: 2, mode: .nearestEven),
                                 overlap: .stack, bases: [.init(id: base, formula: .piece(rate, unit: "box"))],
                                 additions: [], deductions: [.init(id: other, formula: .percent(PayNumber("10"), of: .base))])
        return .init(id: UUID(), effective: date, rules: rules, zone: "UTC", night: nil, specialDays: [],
                     labels: [.init(component: base, text: "＝1+1"), .init(component: other, text: "Test")])
    }

    @Test func monetaryRowsMarkForecastSeparatelyAndDoNotDuplicateTotals() throws {
        let csv = try PayBreakdownCSV()
        let rule = try version()
        let span = try #require(WorkInterval(start: date, end: date.addingTimeInterval(3600)))
        let slice = PayTimeline.Slice(interval: span, version: rule)
        let period = UUID()
        let calc = try PayCalculator(rule.rules)
        for kind in [PayBreakdownCSV.Kind.actual, .remainingForecast, .combinedForecast] {
            for known in [true, false] {
                let facts = try PayFacts(quantities: known ? ["box": PayNumber("4")] : [:])
                let result = try calc.calculate(facts)
                var lines: [String] = []
                try csv.write(profile: profile, period: period, slice: slice, kind: kind, estimate: result) {
                    lines.append(String(decoding: $0, as: UTF8.self))
                }
                #expect(lines.count == 3)
                #expect(lines.allSatisfy { $0.contains(kind.rawValue) && $0.contains("USD") })
                #expect(lines.first?.contains("\"'＝1+1\"") == true)
                let total = try #require(lines.last)
                #expect(total.contains("\"total\""))
                if known {
                    #expect(lines[0].contains("\"quantity\",4,,\"box\",21,,,,\"known\""))
                    #expect(total.hasSuffix(",21,2.1,18.9,\"known\"\r\n"))
                } else {
                    #expect(lines.allSatisfy { $0.hasSuffix(",\"incomplete\"\r\n") })
                }
            }
        }
    }

    @Test func rejectAnInconsistentHistoricalTotalBeforeWritingAnyLines() throws {
        let csv = try PayBreakdownCSV()
        let rule = try version()
        let range = try #require(WorkInterval(start: date, end: date.addingTimeInterval(1)))
        let result = try PayCalculator(rule.rules).calculate(PayFacts(quantities: ["box": PayNumber("4")]))
        let inconsistent = PayEstimate(lines: result.lines, base: result.base, gross: result.gross,
                                       deducted: result.deducted, net: result.gross)
        var wrote = false
        #expect(throws: PayBreakdownCSV.Problem.mismatchedCalculation) {
            try csv.write(profile: profile, period: UUID(), slice: .init(interval: range, version: rule),
                          kind: .actual, estimate: inconsistent) { _ in wrote = true }
        }
        #expect(!wrote)
    }
}
