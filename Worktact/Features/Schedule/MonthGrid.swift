import SwiftUI

struct MonthGrid: View {
    let slice: CalendarSlice
    @Binding var date: Date
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var systemCalendar
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = locale
        value.firstWeekday = systemCalendar.firstWeekday
        value.timeZone = TimeZone(identifier: slice.zone) ?? .gmt
        return value
    }

    private var selected: LocalDay? {
        WorkCalendar(timeZone: calendar.timeZone).localDay(containing: date)
    }

    var body: some View {
        let order = CalendarSlice.weekdayOrder(firstWeekday: calendar.firstWeekday)
        let first = order.firstIndex(of: (slice.days.first?.id.isoWeekday ?? 1) % 7) ?? 0
        VStack(spacing: Mono.Space.small) {
            if size.isAccessibilitySize {
                DatePicker("Выбранная дата", selection: $date, displayedComponents: [.date])
                DisclosureGroup("Месяц по дням") {
                    ForEach(slice.days) { day in dateRow(day) }
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    VStack(spacing: Mono.Space.small) {
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 44), spacing: 0), count: 7), spacing: 3) {
                            ForEach(order, id: \.self) { n in
                                Text(verbatim: calendar.veryShortStandaloneWeekdaySymbols[n])
                                    .font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                            }
                            ForEach(0..<first, id: \.self) { _ in Color.clear.frame(height: 44) }
                            ForEach(slice.days) { day in cell(day) }
                        }
                        Text("В — выходной, тире — нет плана. Цветная метка — тип или число смен, точка — факт, треугольник — пересечение.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }.frame(minWidth: 308)
                    VStack {
                        DatePicker("Выбранная дата", selection: $date, displayedComponents: [.date])
                        DisclosureGroup("Месяц по дням") {
                            ForEach(slice.days) { day in dateRow(day) }
                        }
                    }
                }
            }
        }
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.calendar, calendar)
    }

    private func status(_ day: PlanDay) -> String {
        if slice.isRestDay(day) { return String(localized: "Выходной") }
        if let edit = slice.changes(on: day).first { return edit.reason }
        return String(localized: "Нет плана")
    }

    @ViewBuilder private func dateRow(_ day: PlanDay) -> some View {
        if let bounds = day.bounds {
            Button {
                date = bounds.start
            } label: {
                VStack(alignment: .leading) {
                    Text(bounds.start, format: .dateTime.weekday(.wide).day().month(.wide)).bold()
                    if day.periods.isEmpty { Text(verbatim: status(day)) }
                    ForEach(day.periods) { row in Text(verbatim: row.title) }
                    if !slice.facts(on: day).isEmpty { Text("Есть факт") }
                    if slice.hasConflict(on: day) { MonoWarning("Пересечение") }
                }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityAddTraits(day.id == selected ? .isSelected : [])
        }
    }

    @ViewBuilder private func cell(_ day: PlanDay) -> some View {
        if let span = day.bounds {
            let facts = slice.facts(on: day)
            let conflict = slice.hasConflict(on: day)
            let marks = day.periods
            let empty = slice.isRestDay(day) ? String(localized: "В") : (slice.changes(on: day).isEmpty ? "–" : "○")
            let mark = marks.count > 1 ? String(marks.count) : marks.first.map { String($0.title.prefix(1)) } ?? empty
            let label = mark + (facts.isEmpty ? "" : "•")
            let titles = marks.isEmpty ? [status(day)] : day.periods.map(\.title)
            let readout = titles + (facts.isEmpty ? [] : [String(localized: "Есть факт")])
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
