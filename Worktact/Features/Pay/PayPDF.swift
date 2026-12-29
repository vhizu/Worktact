import Foundation
import CoreFoundation
import CoreGraphics
import CoreText

/// The caller runs this synchronous export on a background executor. Each
/// invocation owns its PDF context and fonts. No view, file or printer is used.
enum PayPDF {
    enum Problem: Error { case invalidDate, invalidZone, layout, output }

    nonisolated static func render(_ report: PayStatement) throws -> Data {
        try Task.checkCancellation()
        guard TimeZone.supportsWorkIdentifier(report.zone), let zone = TimeZone(identifier: report.zone)
        else { throw Problem.invalidZone }
        let buffer = NSMutableData()
        var box = CGRect(x: 0, y: 0, width: 595, height: 842)
        guard let sink = CGDataConsumer(data: buffer as CFMutableData),
              let context = CGContext(consumer: sink, mediaBox: &box, nil) else { throw Problem.output }
        let printer = PayPrintLayout(context: context, box: box, clock: WorkCalendar(timeZone: zone))
        try printer.printReport(report)
        try Task.checkCancellation()
        guard buffer.length > 0 else { throw Problem.output }
        return buffer as Data
    }
}

private enum PayPrintSection: Equatable {
    case summary, events, components, attendance

    init(_ kind: PayStatement.Kind) {
        switch kind {
        case .gross, .deductions, .net, .paid, .balance, .paidTime, .unavailableForecast, .uncoveredTime, .unknownArchiveStart:
            self = .summary
        case .receipt, .increaseGross, .reduceGross, .increaseDeduction, .refundDeduction:
            self = .events
        case .base, .addition, .deduction:
            self = .components
        case .shift, .unratedShift, .paidBreak, .unpaidBreak:
            self = .attendance
        }
    }

    var title: String {
        switch self {
        case .summary: String(localized: "Итоги за период")
        case .events: String(localized: "Выплаты и корректировки")
        case .components: String(localized: "Расчёт по компонентам")
        case .attendance: String(localized: "Табель")
        }
    }
}

private enum PayPrintText {
    static func stage(_ phase: PayStatement.Stage) -> String {
        switch phase {
        case .plan: String(localized: "Справочный план")
        case .actual: String(localized: "Факт")
        case .remainingForecast: String(localized: "Прогноз оставшейся работы")
        case .combinedForecast: String(localized: "Итоговый прогноз")
        }
    }

    static func kind(_ row: PayStatement.Row) -> String {
        switch row.kind {
        case .shift: String(localized: "Смена")
        case .paidBreak: String(localized: "Оплачиваемый перерыв")
        case .unpaidBreak: String(localized: "Неоплачиваемый перерыв")
        case .unratedShift: String(localized: "Смена без применимой ставки")
        case .base: String(localized: "Базовое начисление")
        case .addition: String(localized: "Доплата")
        case .deduction: String(localized: "Удержание")
        case .gross: String(localized: "Начислено до удержаний")
        case .deductions: String(localized: "Удержания")
        case .net: String(localized: "После удержаний")
        case .paid: String(localized: "Выплачено")
        case .balance:
            if let amount = row.amount, amount.decimal < 0 {
                String(localized: "Остаток к выплате (переплата)")
            } else {
                String(localized: "Остаток к выплате")
            }
        case .receipt: String(localized: "Выплата, зачтённая за период")
        case .increaseGross: String(localized: "Увеличение начисления")
        case .reduceGross: String(localized: "Уменьшение начисления")
        case .increaseDeduction: String(localized: "Увеличение удержания")
        case .refundDeduction: String(localized: "Возврат удержания")
        case .unknownArchiveStart: String(localized: "Дата архивирования неизвестна")
        case .unavailableForecast: String(localized: "Прогноз недоступен")
        case .uncoveredTime: String(localized: "Время без правил оплаты")
        case .paidTime: String(localized: "Оплачиваемое время в выбранной валюте")
        }
    }

    static func unit(_ code: String) -> String {
        switch code {
        case "ms": String(localized: "мс")
        case "period": String(localized: "период")
        case "planned_ms": String(localized: "плановое время, мс")
        case "actual_ms": String(localized: "фактическое время, мс")
        case "planned_units": String(localized: "плановые единицы")
        case "actual_units": String(localized: "фактические единицы")
        default: code
        }
    }

    static func decimal(_ value: PayNumber) -> String {
        var amount = value.decimal
        return NSDecimalString(&amount, Locale.current)
    }

    static func factor(_ row: PayStatement.Row) -> String? {
        guard row.value != nil || row.target != nil || !row.unit.isEmpty else { return nil }
        var text = row.value.map(decimal) ?? "—"
        if let target = row.target { text += " / " + decimal(target) }
        if !row.unit.isEmpty { text += " " + (row.customUnit ? row.unit : unit(row.unit)) }
        if !row.customUnit, row.unit == "ms", row.target == nil, let value = row.value, let duration = elapsed(value) {
            text = duration + "  (" + text + ")"
        }
        let title: String
        switch row.kind {
        case .shift, .unratedShift, .paidTime:
            title = String(localized: "Оплачиваемое время")
        case .paidBreak, .unpaidBreak, .uncoveredTime:
            title = String(localized: "Длительность")
        default:
            title = row.target == nil ? String(localized: "Значение")
                                     : String(localized: "Значение / цель")
        }
        return title + "   " + text
    }

    /// Hours need not fit into one day. The original quantity always follows.
    private static func elapsed(_ value: PayNumber) -> String? {
        var amount = value.decimal
        guard let ticks = Int64(NSDecimalString(&amount, Locale(identifier: "en_US_POSIX"))),
              ticks >= 0 else { return nil }
        return String(format: "%02lld:%02lld:%02lld.%03lld", ticks / 3_600_000,
                      (ticks / 60_000) % 60, (ticks / 1000) % 60, ticks % 1000)
    }

    static func day(_ value: LocalDay) -> String {
        String(format: "%04lld-%02lld-%02lld", Int64(value.year), Int64(value.month), Int64(value.day))
    }

    /// Use the same rounded millisecond boundary as the payroll ledger and
    /// CSV. Include the offset at each endpoint to disambiguate repeated times.
    static func stamp(_ instant: Date, in clock: WorkCalendar) throws -> String {
        let ticks = try PayClock.instant(instant)
        let seconds = ticks / 1000 - (ticks % 1000 < 0 ? 1 : 0)
        let ms = (ticks % 1000 + 1000) % 1000
        let whole = Date(timeIntervalSinceReferenceDate: TimeInterval(seconds))
        guard let local = clock.localDay(containing: whole), let time = clock.wallTime(at: whole)
        else { throw PayPDF.Problem.invalidDate }
        let offset = clock.timeZone.secondsFromGMT(for: whole)
        let total = Int64(abs(offset))
        let wall = String(format: " %02lld:%02lld:%02lld.%03lld", Int64(time.hour), Int64(time.minute),
                          Int64(time.second), ms)
        var zone = String(format: "%02lld:%02lld", total / 3600, (total / 60) % 60)
        if total % 60 != 0 { zone += String(format: ":%02lld", total % 60) }
        return day(local) + wall + (offset < 0 ? " -" : " +") + zone
    }
}

/// Coordinates below are distances from the upper left in PDF points.
/// Core Text draws upright in the underlying, unflipped Quartz context.
private final class PayPrintLayout {
    private struct Face {
        let attributes: [NSAttributedString.Key: Any]
        let step: CGFloat

        init(_ size: CGFloat, bold: Bool = false, gray: CGFloat = 0.09) {
            let name = bold ? "HelveticaNeue-Bold" : "HelveticaNeue"
            let font = CTFontCreateWithName(name as CFString, size, nil)
            attributes = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)
            ]
            step = ceil(size * 1.4)
        }

        func text(_ content: String) -> CFAttributedString {
            NSAttributedString(string: content, attributes: attributes) as CFAttributedString
        }
    }

    private struct Line {
        let value: CTLine
        let width: CGFloat
        let ascent: CGFloat
        let step: CGFloat

        init(_ line: CTLine, face: Face) {
            value = line
            var up: CGFloat = 0
            var down: CGFloat = 0
            var leading: CGFloat = 0
            let measured = CTLineGetTypographicBounds(line, &up, &down, &leading)
            width = CGFloat(max(0, measured - CTLineGetTrailingWhitespaceWidth(line)))
            ascent = ceil(up)
            step = max(face.step, ascent + ceil(down + max(0, leading)) + 1)
        }
    }

    private let context: CGContext
    private let box: CGRect
    private let clock: WorkCalendar
    private let margin: CGFloat = 36
    private var width: CGFloat { box.width - margin * 2 }
    private var bottom: CGFloat { box.height - 58 }
    private let title = Face(17, bold: true)
    private let heading = Face(12, bold: true)
    private let strong = Face(11, bold: true)
    private let normal = Face(11)
    private let detail = Face(10, gray: 0.26)
    private let fine = Face(9, gray: 0.28)
    private var currency = ""
    private var period = ""
    private var estimate = ""
    private var periodSpans = [WorkInterval]()
    private var page = 0
    private var cursor: CGFloat = 0
    private var section: PayPrintSection?
    private var activeRow: (number: Int, stage: String)?
    private var versions: [UUID: Int] = [:]
    private var references: [UUID: Int] = [:]

    init(context: CGContext, box: CGRect, clock: WorkCalendar) {
        self.context = context
        self.box = box
        self.clock = clock
    }

    func printReport(_ report: PayStatement) throws {
        defer {
            if page > 0 { context.endPDFPage() }
            context.closePDF()
        }
        currency = report.currency.code
        periodSpans = report.period.coverage.spans
        period = PayPrintText.day(report.period.first) + " — " + PayPrintText.day(report.period.last)
            + "    ·    " + report.zone + "    ·    " + currency
        estimate = try String(localized: "Оценка на") + " " + PayPrintText.stamp(report.asOf, in: clock)
        try startPage()
        try flow(report.name, face: title)
        cursor += 6
        for span in report.period.coverage.spans {
            try flow(range(start: span.start, end: span.end), face: detail)
        }
        cursor += 5
        switch report.forecast {
        case .archived:
            try flow(String(localized: "Для архивного профиля прогноз не рассчитывается."), face: normal)
        case .unavailable:
            try flow(String(localized: "Прогноз недоступен"), face: normal)
        case .calculated:
            try flow(String(localized: "Итоговый прогноз уже включает факт. План приведён для справки и не складывается с фактом."), face: normal)
        }
        try flow(String(localized: "Прочерк означает, что сумма неизвестна или не применяется. Неполные данные отмечены отдельно."), face: detail)
        cursor += 8
        if report.rows.isEmpty { try flow(String(localized: "За этот период нет данных."), face: normal) }
        for (index, row) in report.rows.enumerated() {
            try Task.checkCancellation()
            try autoreleasepool { try printRow(row, number: index + 1) }
        }
    }

    private func range(start: Date, end: Date?) throws -> String {
        let first = try PayPrintText.stamp(start, in: clock)
        guard let end else { return first }
        guard end >= start else { throw PayPDF.Problem.invalidDate }
        return try first + "  —  " + PayPrintText.stamp(end, in: clock)
    }

    private func printRow(_ row: PayStatement.Row, number: Int) throws {
        let group = PayPrintSection(row.kind)
        let showDates = group != .summary || row.timing.spans != periodSpans
        let factor = PayPrintText.factor(row)
        // Reserve the heading and one line per field before starting a row.
        // Very long descriptions continue under a repeated section heading.
        var minimum = 2 * strong.step + 12
        if showDates { minimum += detail.step }
        if row.incomplete { minimum += strong.step }
        if !row.label.isEmpty { minimum += normal.step }
        if factor != nil { minimum += normal.step }
        if row.version != nil || row.reference != nil { minimum += fine.step }
        if group != section {
            section = nil
            try makeRoom(minimum + 34)
            section = group
            try band(group)
        }
        try makeRoom(minimum)
        let stage = PayPrintText.stage(row.stage)
        activeRow = (number, stage)
        let inset: CGFloat = 6
        let heading = String(number) + "   " + stage + "  ·  " + PayPrintText.kind(row)
        let amount = row.amount.map(PayPrintText.decimal) ?? "—"
        let money = Line(CTLineCreateWithAttributedString(strong.text(amount)), face: strong)
        let column: CGFloat = 192 - inset
        if money.width <= column {
            draw(money, x: margin + width - inset - money.width, y: cursor)
            try flow(heading, face: strong, inset: inset, reserve: 198)
        } else {
            // A historical total can be wider than any individual payment.
            // Keep its sign and every digit on one right-aligned line.
            guard money.width <= width - 2 * inset else { throw PayPDF.Problem.layout }
            try flow(heading, face: strong, inset: inset)
            try makeRoom(money.step)
            draw(money, x: margin + width - inset - money.width, y: cursor)
            cursor += money.step
        }
        if showDates {
            if case .instant(let date) = row.timing {
                try flow(range(start: date, end: nil), face: detail, inset: inset)
            } else {
                for span in row.timing.spans {
                    try flow(range(start: span.start, end: span.end), face: detail, inset: inset)
                }
            }
        }
        if row.incomplete {
            try flow(String(localized: "Неполные данные"), face: strong, inset: inset)
        }
        if !row.label.isEmpty { try flow(row.label, face: normal, inset: inset + 8) }
        if let factor { try flow(factor, face: normal, inset: inset) }
        var links: [String] = []
        // Local ordinals connect repeated references without publishing storage IDs.
        if let id = row.version {
            let n = versions[id] ?? versions.count + 1
            versions[id] = n
            links.append(String(localized: "Версия правил") + " № " + String(n))
        }
        if let id = row.reference {
            let n = references[id] ?? references.count + 1
            references[id] = n
            links.append(String(localized: "Источник") + " № " + String(n))
        }
        if !links.isEmpty { try flow(links.joined(separator: "    ·    "), face: fine, inset: inset) }
        activeRow = nil
        cursor += 5
        rule(at: cursor)
        cursor += 7
    }

    private func startPage() throws {
        try Task.checkCancellation()
        if page > 0 { context.endPDFPage() }
        page += 1
        context.beginPDFPage(nil)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(box)
        try fixed("Worktact", face: title, x: margin, y: 28, available: 130)
        try fixed(String(localized: "Табель и заработок"), face: heading, x: margin + 130, y: 32,
                  available: width - 130, right: true)
        try fixed(period, face: strong, x: margin, y: 54, available: width)
        try fixed(estimate, face: detail, x: margin, y: 71, available: width)
        rule(at: 91)
        rule(at: bottom + 10)
        let note = String(localized: "Конец интервала не включён. Указано смещение от UTC.")
        try fixed(note, face: fine, x: margin, y: bottom + 18, available: width - 94)
        let number = String(localized: "Стр.") + " " + String(page)
        try fixed(number, face: fine, x: margin + width - 94, y: bottom + 18, available: 94, right: true)
        cursor = 102
        if let section { try band(section) }
        if let activeRow {
            let continued = String(localized: "Продолжение строки") + " " + String(activeRow.number)
                + "  ·  " + activeRow.stage
            try fixed(continued, face: strong, x: margin + 6, y: cursor, available: width - 12)
            cursor += 20
        }
    }

    private func band(_ group: PayPrintSection) throws {
        context.setFillColor(CGColor(gray: 0.91, alpha: 1))
        context.fill(CGRect(x: margin, y: box.height - cursor - 26, width: width, height: 26))
        try fixed(group.title, face: heading, x: margin + 6, y: cursor + 5, available: width - 148)
        let label = String(localized: "Сумма") + ", " + currency
        try fixed(label, face: strong, x: margin + width - 138, y: cursor + 6, available: 132, right: true)
        cursor += 34
    }

    private func rule(at y: CGFloat) {
        context.setFillColor(CGColor(gray: 0.72, alpha: 1))
        context.fill(CGRect(x: margin, y: box.height - y, width: width, height: 0.65))
    }

    private func makeRoom(_ height: CGFloat) throws {
        if cursor + height > bottom { try startPage() }
        guard cursor + height <= bottom else { throw PayPDF.Problem.layout }
    }

    private func draw(_ line: Line, x: CGFloat, y: CGFloat) {
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: box.height - y - line.ascent)
        CTLineDraw(line.value, context)
    }

    private func fixed(_ text: String, face: Face, x: CGFloat, y: CGFloat,
                       available: CGFloat, right: Bool = false) throws {
        let line = Line(CTLineCreateWithAttributedString(face.text(text)), face: face)
        guard line.width <= available else { throw PayPDF.Problem.layout }
        draw(line, x: right ? x + available - line.width : x, y: y)
    }

    /// Keep explicit line breaks. For an unbroken label, fall back to grapheme
    /// boundaries. Never advance by a guessed number of UTF-16 code units.
    private func flow(_ text: String, face: Face, inset: CGFloat = 0, reserve: CGFloat = 0) throws {
        let available = width - 2 * inset - reserve
        for fragment in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            try Task.checkCancellation()
            if fragment.isEmpty {
                try makeRoom(face.step)
                cursor += face.step
                continue
            }
            let content = String(fragment).replacingOccurrences(of: "\t", with: "    ")
            let setter = CTTypesetterCreateWithAttributedString(face.text(content))
            let length = content.utf16.count
            var position = 0
            while position < length {
                try Task.checkCancellation()
                func line(_ count: Int) throws -> Line {
                    guard count > 0, count <= length - position else { throw PayPDF.Problem.layout }
                    let range = CFRange(location: position, length: count)
                    return Line(CTTypesetterCreateLine(setter, range), face: face)
                }
                var count = CTTypesetterSuggestLineBreak(setter, position, Double(available))
                if count == 0 { count = CTTypesetterSuggestClusterBreak(setter, position, Double(available)) }
                var next = try line(count)
                if next.width > available {
                    count = CTTypesetterSuggestClusterBreak(setter, position, Double(available - 1))
                    next = try line(count)
                }
                guard next.width <= available else { throw PayPDF.Problem.layout }
                try makeRoom(next.step)
                draw(next, x: margin + inset, y: cursor)
                position += count
                cursor += next.step
            }
        }
    }
}
