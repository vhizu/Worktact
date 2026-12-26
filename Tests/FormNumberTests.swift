import Foundation
import Testing
@testable import Worktact

struct FormNumberTests {
    @Test func exactTextSurvivesLocaleAndCoding() throws {
        let rule = FormNumberRule(precision: 2, signed: true)
        let ru = Locale(identifier: "ru_RU")
        let en = Locale(identifier: "en_US")
        for (input, value) in [
            (" 1,20 ", "1.20"), ("+0.10", "+0.10"), ("−.01", "-0.01"),
            ("-0,00", "-0.00"), (",5", "0.5"), ("0001", "0001")
        ] {
            let parsed = try #require(try rule.parse(input))
            #expect(parsed.display(in: en) == value)
            #expect(parsed.display(in: ru) == value.replacingOccurrences(of: ".", with: ","))
            let encoded = try JSONEncoder().encode(parsed)
            #expect(try JSONDecoder().decode(FormNumber.self, from: encoded) == parsed)
        }
        #expect(try rule.parse(" \n") == nil)
        #expect(try rule.parse("0") != nil)
        #expect(try rule.parse("+0") != rule.parse("-0"))
    }

    @Test func rejectMalformedAndOverpreciseInput() throws {
        let rule = FormNumberRule(precision: 3, signed: true)
        for input in [
            "+", "-", ".", ",", "--2", "2+", "2.0-", "++2", "+-2", "1,",
            "1.2.3", "1,2.3", "1 000", "1_000", "1\n2", "1\u{0}", "1e9", "0x8",
            "NaN", "Infinity", "=1", "９", "\u{200b}2", "2\u{0301}"
        ] {
            #expect(throws: FormNumber.Problem.syntax) { try rule.parse(input) }
        }
        #expect(throws: FormNumber.Problem.precision) { try rule.parse("1.0000") }
        let whole = FormNumberRule(precision: 0)
        #expect(throws: FormNumber.Problem.precision) { try whole.parse("1,0") }
        for input in ["-1", "+0", "-0"] {
            #expect(throws: FormNumber.Problem.sign) { try whole.parse(input) }
        }
        for input in ["1,20", " 2", "1.", "-.1", "x"] {
            let bytes = try JSONEncoder().encode(input)
            #expect(throws: FormNumber.Problem.syntax) {
                try JSONDecoder().decode(FormNumber.self, from: bytes)
            }
        }
    }

    @Test func inclusiveBoundsAllowAlternateSpellingsAndBothZeros() throws {
        let rule = try FormNumberRule(
            precision: 4, signed: true, minimum: FormNumber("-1.20"), maximum: FormNumber("0.3000")
        )
        for value in ["-01.2000", "-1.2", "-0", "+0.0000", ".300", "0.3", "+00.3"] {
            #expect(try rule.parse(value) != nil)
        }
        for value in ["-1.2001", "-002", "0.3001", "1", "10"] {
            #expect(throws: FormNumber.Problem.range) { try rule.parse(value) }
        }
        let zero = try FormNumberRule(precision: 2, signed: true, minimum: FormNumber("0"), maximum: FormNumber("-0"))
        #expect(try zero.parse("-0.00") != nil)
        #expect(throws: FormNumber.Problem.range) { try zero.parse("-0.01") }
        #expect(throws: FormNumber.Problem.range) { try zero.parse("+0.01") }
    }

    @Test func unlimitedSignificantDigitsComparedWithoutFloatingPoint() throws {
        let nines = String(repeating: "9", count: 128)
        let zeros = String(repeating: "0", count: 200)
        let upper = try FormNumber(nines + "." + zeros + "2")
        let lower = try FormNumber("-" + nines + "." + zeros + "1")
        let rule = FormNumberRule(precision: 201, signed: true, minimum: lower, maximum: upper)
        #expect(try rule.parse(upper.spelling) == upper)
        #expect(try rule.parse(lower.spelling) == lower)
        #expect(throws: FormNumber.Problem.range) { try rule.parse(nines + "." + zeros + "3") }
        #expect(throws: FormNumber.Problem.range) { try rule.parse("-" + upper.spelling) }
        #expect(throws: FormNumber.Problem.range) { try rule.parse("1" + nines) }
    }

    @Test func integerReferenceForSignedIntervals() throws {
        func hundredths(_ value: Int) -> String {
            let magnitude = abs(value)
            let sign = value < 0 ? "-" : "+"
            return sign + "00" + String(magnitude / 100) + "," + String(format: "%02d", magnitude % 100)
        }
        var checked = 0
        for start in stride(from: -400, through: 400, by: 40) {
            let rule = try FormNumberRule(
                precision: 3, signed: true,
                minimum: FormNumber(hundredths(start)), maximum: FormNumber(hundredths(start + 99))
            )
            for value in -500...500 {
                let actual = try? rule.parse(hundredths(value) + "0")
                guard (actual != nil) == (start...(start + 99)).contains(value) else {
                    Issue.record("Unexpected comparison result")
                    return
                }
                checked += 1
            }
        }
        #expect(checked == 21_021)
    }
}
