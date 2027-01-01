import SwiftUI

struct MonthGrid: View {
    let slice: CalendarSlice
    @Binding var date: Date
    @State private var daysVisible = false
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var systemCalendar
    @Environment(Session.self) private var session
    private var calendar: Calendar {
        var value = Calendar(identifier: .gregorian)
        value.locale = locale
        value.firstWeekday = session.state.preferences.displayCalendar(systemCalendar).firstWeekday
        value.timeZone = TimeZone(identifier: slice.zone) ?? .gmt
        return value
    }

    private var selected: LocalDay? {
        WorkCalendar(timeZone: calendar.timeZone).localDay(containing: date)
    }

    var body: some View {
        Group {
            if size.isAccessibilitySize {
                dayPicker
            } else {
                ViewThatFits(in: .horizontal) {
                    month
                    dayPicker
                }
            }
        }
        .environment(\.timeZone, calendar.timeZone)
        .environment(\.calendar, calendar)
    }

    private var dayPicker: some View {
        VStack(spacing: Mono.Space.small) {
            DatePicker("Выбранная дата", selection: $date, displayedComponents: [.date])
            Button {
                daysVisible.toggle()
            } label: {
                HStack {
                    Text("Месяц по дням").multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: daysVisible ? "chevron.up" : "chevron.down")
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            .accessibilityValue(daysVisible ? Text("Развёрнуто") : Text("Свёрнуто"))
            .accessibilityIdentifier("calendar.days")
            if daysVisible {
                ForEach(slice.days) { day in
                    Divider()
                    dateRow(day)
                }
            }
        }
    }

    private var month: some View {
        let order = CalendarSlice.weekdayOrder(firstWeekday: calendar.firstWeekday)
        let first = order.firstIndex(of: (slice.days.first?.id.isoWeekday ?? 1) % 7) ?? 0
        return VStack(spacing: Mono.Space.small) {
            Grid(horizontalSpacing: 0, verticalSpacing: 3) {
                GridRow {
                    ForEach(order, id: \.self) { n in
                        Text(verbatim: calendar.veryShortStandaloneWeekdaySymbols[n])
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(minWidth: 44, maxWidth: .infinity)
                            .accessibilityHidden(true)
                    }
                }
                ForEach(0..<((first + slice.days.count + 6) / 7), id: \.self) { week in
                    GridRow {
                        ForEach(0..<7, id: \.self) { column in
                            let index = week * 7 + column - first
                            if slice.days.indices.contains(index) {
                                cell(slice.days[index])
                            } else {
                                Color.clear.frame(width: 44, height: 44)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
            Text("В — выходной, тире — нет плана, круг — изменение. Цветная метка — тип или число смен, точка — факт, треугольник — пересечение.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(idealWidth: 308)
        }.frame(minWidth: 308)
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
                daysVisible = false
            } label: {
                VStack(alignment: .leading) {
                    HStack(alignment: .firstTextBaseline) {
                        RegionalDateText(bounds.start, format: .dateTime.weekday(.wide).day().month(.wide),
                                         weekday: true).bold()
                        if day.id == selected {
                            Image(systemName: "checkmark.circle.fill").accessibilityHidden(true)
                        }
                    }
                    if day.periods.isEmpty { Text(verbatim: status(day)) }
                    ForEach(day.periods) { row in Text(verbatim: row.title) }
                    if !slice.facts(on: day).isEmpty { Text("Есть факт") }
                    if slice.hasConflict(on: day) { MonoWarning("Пересечение") }
                }.multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("calendar.day.\(day.id.day)")
                .accessibilityAddTraits(day.id == selected ? .isSelected : [])
        } else {
            MonoValueLine("Дата пропущена в этом часовом поясе", value: String(day.id.day))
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
                             description: Text(verbatim: readout.joined(separator: ", ")),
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
