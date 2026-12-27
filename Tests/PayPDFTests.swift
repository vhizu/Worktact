import Foundation
import PDFKit
import Testing
@testable import Worktact

struct PayPDFTests {
    @Test @MainActor func multipageStatementKeepsTheLastLineAndRepeatedClockOffsets() throws {
        let profile = UUID()
        let first = LocalDay(year: 2024, month: 11, day: 3)!
        let calendar = try PayPeriodCalendar(id: UUID(), zone: "America/New_York",
                                             scheme: .custom(first: first, last: first), payments: [])
        let currency = try PayCurrency("USD")
        let key = PayBucket(id: UUID(), calendar: calendar.id, first: first, currency: currency)
        let range = try key.resolve(in: calendar).range
        var book = PayBook(profile: profile)
        try book.append(.init(id: calendar.id, profile: profile, recorded: range.start, entry: .calendar(calendar, credit: .end)))
        let value = try PayNumber("4321.87654321")
        let payment = PaySettlement.Payment(id: UUID(), amount: PayMoney(amount: value, currency: currency),
                                            allocations: [key.id: value])
        let note = String(repeating: "Отметка · Receipt\n", count: 600) + "LASTLINE"
        let receipt = PayEvent.Receipt(payment: payment, received: range.start, purpose: note, destinations: [key])
        try book.append(.init(id: payment.id, profile: profile, recorded: range.end, entry: .receipt(receipt)))
        let shift = try #require(WorkInterval(start: range.start.addingTimeInterval(5400),
                                              end: range.start.addingTimeInterval(9000)))
        let source = PayWorkSource(profile: profile, plans: [.init(link: "A", interval: shift)], facts: [])
        let report = try PayStatement(book: book, bucket: key, name: "Synthetic", source: source,
                                      labels: [.plan("A"): "PLANEND"], asOf: range.end)
        let data = try PayPDF.render(report)
        let pdf = try #require(PDFDocument(data: data))
        #expect(pdf.pageCount >= 2)
        let rendered = try #require(pdf.string)
        #expect(rendered.contains("LASTLINE") && rendered.contains("PLANEND"))
        #expect(rendered.contains("87654321"))
        #expect(rendered.contains("-04:00") && rendered.contains("-05:00"))
        for index in 0..<pdf.pageCount {
            let page = try #require(pdf.page(at: index)?.string)
            #expect(page.contains("Worktact") && page.contains("USD"))
        }
    }
}
