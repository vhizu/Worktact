import Foundation
import Testing
@testable import Worktact

struct CSVRowsTests {
    @Test func specialCharactersRemainInQuotedCells() throws {
        let csv = try CSVRows(columns: ["Text", "Amount", "Count", "Note"])
        let data = try csv.record([.text("a,\"b\"\r\nc"), .number(PayNumber("-100.028")), .integer(-7), .empty])
        #expect(String(decoding: data, as: UTF8.self) == "\"a,\"\"b\"\"\r\nc\",-100.028,-7,\r\n")
        #expect(throws: CSVRows.Problem.wrongWidth) { try csv.record([.empty]) }
        #expect(throws: CSVRows.Problem.missingColumns) { try CSVRows(columns: []) }
        let accent = try csv.record([.text("x\"\u{301},Z"), .empty, .empty, .empty])
        #expect(String(decoding: accent, as: UTF8.self) == "\"x\"\"\u{301},Z\",,,\r\n")
    }

    @Test func leadingFormulaCharactersAreTextEvenAfterCompatibilityNormalization() throws {
        let csv = try CSVRows(columns: ["=A"])
        #expect(String(decoding: csv.header, as: UTF8.self) == "\"'=A\"\r\n")
        for text in ["=1+1", "-1", "+1", "@A", "  -9", "\tA", "\rA", "\nA", "\u{200B}＝A", "＋A", " \u{feff}＠A",
                     "=\u{338}1", "＝\u{338}1", "\r\nA", "\u{feff}\tA", "\0=A"] {
            let data = try csv.record([.text(text)])
            #expect(String(decoding: data, as: UTF8.self) == "\"'" + text.replacingOccurrences(of: "\0", with: "\u{fffd}") + "\"\r\n")
        }
    }
}
