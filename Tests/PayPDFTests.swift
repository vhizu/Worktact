import Foundation
import PDFKit
import Testing
@testable import Worktact

struct PayPDFTests {
    @Test @MainActor func archiveAndUnavailableForecastHaveAccurateLegendsAndWideAmounts() throws {
        let paid = try PayReceiptTotal(stored: "1002999999999999999876.17283963")
        let archived = try SplitPeriodFixture.report(month: 11, archived: true, legacyReceipts: true)
        let conflict = try SplitPeriodFixture.report(month: 11, conflict: true)
        let regular = try SplitPeriodFixture.report(month: 11)
        let legend = String(localized: "Итоговый прогноз уже включает факт. План приведён для справки и не складывается с фактом.")
        let history = String(localized: "Для архивного профиля прогноз не рассчитывается.")
        let unknown = String(localized: "Прогноз недоступен")
        for statement in [archived, conflict, regular] {
            let data = try PayPDF.render(statement)
            let pdf = try #require(PDFDocument(data: data))
            let text = try #require(pdf.string)
            let joined = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            #expect(joined.contains(legend) == (statement.forecast == .calculated))
            #expect(joined.contains(history) == (statement.forecast == .archived))
            #expect(joined.contains(unknown) == (statement.forecast == .unavailable))
            if statement.forecast == .archived {
                var balance = Decimal(1) - paid.decimal
                let digits = NSDecimalString(&balance, Locale.current)
                #expect(text.contains(digits))
                #expect(!text.contains(String(localized: "Итоговый прогноз")))
                let matches = pdf.findString(digits, withOptions: [])
                #expect(matches.count == 1)
                let hit = try #require(matches.first)
                let page = try #require(hit.pages.first)
                let bounds = hit.bounds(for: page)
                #expect(!bounds.isEmpty && page.bounds(for: .mediaBox).contains(bounds))
                #expect(bounds.width > 186)
            }
        }
    }

    @Test @MainActor func splitMonthPrintsTheRealOffsetChangesForEachComponent() throws {
        for month in [10, 11] {
            let report = try SplitPeriodFixture.report(month: month)
            let data = try PayPDF.render(report)
            let pdf = try #require(PDFDocument(data: data))
            let text = try #require(pdf.string)
            let fields = text.split(whereSeparator: { $0.isWhitespace })
            // The interior boundary is printed in the header, every rate
            // component and the actual shift fragment touching the rollback.
            // Neither the first nor last instant of the whole period is 23:01.
            let rates = report.rows.filter { $0.kind == .base }.count
            #expect(rates > 0)
            #expect(fields.filter { $0 == "23:01:00.000" }.count == 2 + rates)
            #expect(text.contains("-02:30"))
            #expect(text.contains("-03:30"))
            #expect(text.contains("Rate"))
        }
    }

    @Test @MainActor func revisedScheduleMatchesVisibleEarningsAndReceiptInPDF() async throws {
        let source = try PayScheduleFixture()
        var ledger = source.book
        try ledger.append(source.edit(source.page(ledger)))
        let page = try source.page(ledger)
        let screen = try await PayScreen.prepare(page)
        let totals = try #require(screen.value?.actual.settlement)
        #expect(totals.gross?.amount.decimal == 720 && totals.paid.amount.decimal == 350)
        #expect(totals.balance?.amount.decimal == 370)
        let report = try page.report()
        let data = try PayPDF.render(report)
        let pdf = try #require(PDFDocument(data: data))
        let rendered = try #require(pdf.string)
        let numbers = rendered.split(whereSeparator: { !$0.isNumber }).map(String.init)
        for value in ["720", "350", "370", "20"] {
            #expect(numbers.contains(value))
        }
        for label in ["Synthetic", "RUB", "Bonus", "Receipt", "02:00:00.000",
                      String(localized: "Факт"), String(localized: "Итоговый прогноз")] {
            #expect(rendered.contains(label))
        }
        #expect(!rendered.contains(source.profile.id.uuidString))
        #expect(!rendered.contains(source.bucket.id.uuidString))
        #expect(!rendered.contains(source.calendar.id.uuidString))
        for index in 0..<pdf.pageCount {
            let sheet = try #require(pdf.page(at: index))
            let box = sheet.bounds(for: .mediaBox)
            #expect(box.width == 595 && box.height == 842)
            for offset in 0..<sheet.numberOfCharacters {
                let bounds = sheet.characterBounds(at: offset)
                if !bounds.isEmpty && !box.contains(bounds) {
                    Issue.record("PDF contains text outside the media box")
                    break
                }
            }
        }
    }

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
