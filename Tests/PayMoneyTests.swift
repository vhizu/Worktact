import Foundation
import Testing
@testable import Worktact

@Suite struct PayMoneyTests {
    @Test func canonicalStringRoundTrip() throws {
        let money = try PayMoney(amount: PayNumber("-999999999999999999.12345678"), currency: PayCurrency("KWD"))
        let data = try JSONEncoder().encode(money)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: String])
        #expect(object == ["amount": "-999999999999999999.12345678", "currency": "KWD"])
        #expect(try JSONDecoder().decode(PayMoney.self, from: data) == money)
        let normalized = try JSONEncoder().encode(PayNumber("12.34000"))
        #expect(String(decoding: normalized, as: UTF8.self) == #""12.34""#)
    }

    @Test func malformedTextIsRejected() throws {
        for text in [
            "", " ", "-0.", "01", "+2", ".5", "--1", " 1", "1\n", "1,1", "123abc", "1.2.3", "1e2",
            "NaN", "Infinity", "３", "−1", "0.123456789", "1000000000000000000"
        ] {
            #expect(throws: PayError.invalidNumber) { try PayNumber(text) }
            let data = try JSONEncoder().encode(text)
            #expect(throws: PayError.invalidNumber) { try JSONDecoder().decode(PayNumber.self, from: data) }
        }
    }

    @Test func decodedMoneyIsValidated() throws {
        let data = Data(#"{"amount":1.23,"currency":"RUB"}"#.utf8)
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(PayMoney.self, from: data) }
        for code in ["usd", "RU", " R U ", "USD1", "USД", "123", ""] {
            let data = try JSONEncoder().encode(["amount": "42", "currency": code])
            #expect(throws: PayError.invalidCurrency) { try JSONDecoder().decode(PayMoney.self, from: data) }
        }
    }

    @Test func roundedOnceFromAnExactRatio() throws {
        let even = try PayRounding(scale: 2, mode: .nearestEven)
        let away = try PayRounding(scale: 2, mode: .nearestAway)
        let lower = try PayRounding(scale: 2, mode: .down)
        let upper = try PayRounding(scale: 2, mode: .up)
        #expect(try even.line(PayNumber("1.005")) == PayNumber("1"))
        #expect(try even.line(PayNumber("1.015")) == PayNumber("1.02"))
        #expect(try away.line(PayNumber("1.005")) == PayNumber("1.01"))
        #expect(try even.line(PayNumber("1"), over: 6) == PayNumber("0.17"))
        #expect(try lower.line(PayNumber("1"), over: 6) == PayNumber("0.16"))
        #expect(try upper.line(PayNumber("1"), over: 3) == PayNumber("0.34"))
        #expect(try upper.line(PayNumber("1"), over: 4) == PayNumber("0.25"))
        #expect(try upper.line(PayNumber("0.00000001"), over: 3_600_000) == PayNumber("0.01"))
        let integer = try PayRounding(scale: 0, mode: .nearestEven)
        let target = try PayNumber("999999999999999999")
        #expect(try integer.line(PayNumber("499999999999999999"), over: target.decimal) == .zero)
        #expect(try integer.line(PayNumber("500000000000000000"), over: target.decimal) == PayNumber("1"))
    }

    @Test func boundsAreChecked() throws {
        for scale in [-1, 9, .max] {
            #expect(throws: PayError.invalidScale) { try PayRounding(scale: scale, mode: .down) }
        }
        let exact = try PayRounding(scale: 8, mode: .nearestEven)
        let max = try PayNumber("999999999999999999.99999999")
        #expect(try exact.line(max) == max)
        #expect(throws: PayError.precisionLimit) { try max.adding(PayNumber("0.00000001")) }
        #expect(throws: PayError.precisionLimit) { try exact.line(max, times: max.decimal) }
        #expect(throws: PayError.precisionLimit) { try exact.line(max, times: 2) }
        #expect(throws: PayError.precisionLimit) { try PayRounding(scale: 0, mode: .up).line(max) }
        #expect(throws: PayError.invalidNumber) { try exact.line(max, over: 0) }
        #expect(throws: PayError.invalidNumber) { try exact.line(max, times: .nan) }
    }
}
