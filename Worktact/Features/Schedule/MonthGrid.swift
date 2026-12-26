import SwiftUI

struct MonthGrid: View {
    let slice: CalendarSlice
    @Binding var date: Date
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.locale) private var locale
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = locale
        value.timeZone = TimeZone(identifier: slice.zone) ?? .gmt
        return value
    }

    private var selected: LocalDay? {
        WorkCalendar(timeZone: calendar.timeZone).localDay(containing: date)
    }

    var body: some View {
        let first = max(0, (slice.days.first?.id.isoWeekday ?? 1) - 1)
        VStack(spacing: Mono.Space.small) {
            if size.isAccessibilitySize {
                DatePicker("Выбранная дата", selection: $date, displayedComponents: [.date])
            } else {
                ViewThatFits(in: .horizontal) {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 0), count: 7), spacing: 3) {
                        ForEach(0..<7, id: \.self) { n in
                            Text(verbatim: calendar.veryShortStandaloneWeekdaySymbols[(n + 1) % 7])
                                .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                        }
                        ForEach(0..<first, id: \.self) { _ in Color.clear.frame(height: 44) }
                        ForEach(slice.days) { day in cell(day) }
                    }.frame(minWidth: 308)
                    DatePicker("Выбранная дата", selection: $date, displayedComponents: [.date])
                }
            }
            Text("Буква — тип смены, число — несколько смен, точка — факт, тире — нет плана. Треугольник отмечает пересечение.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.calendar, calendar)
    }

    @ViewBuilder private func cell(_ day: PlanDay) -> some View {
        if let span = day.bounds {
            let facts = slice.facts(on: day)
            let conflict = slice.hasConflict(on: day)
            let marks = day.periods
            let mark = marks.count > 1 ? String(marks.count) : marks.first.map { String($0.title.prefix(1)) } ?? "–"
            let label = mark + (facts.isEmpty ? "" : "•")
            let readout = day.periods.map(\.title) + (facts.isEmpty ? [] : [String(localized: "Есть факт")])
                + (conflict ? [String(localized: "Пересечение")] : [])
            MonoCalendarCell(date: span.start, mark: Text(verbatim: label),
                             description: readout.isEmpty ? Text("Нет плана") : Text(verbatim: readout.joined(separator: ", ")),
                             isSelected: selected == day.id, hasConflict: conflict,
                             shiftColor: marks.first.map { calendarTint($0.colorRGB) }) {
                date = span.start
            }
            .accessibilityIdentifier("calendar.day." + String(day.id.day))
        } else {
            Text(verbatim: "–").accessibilityLabel("Дата пропущена в этом часовом поясе")
        }
    }
}
