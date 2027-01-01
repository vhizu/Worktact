import SwiftUI

/// Match the month grid and let full day names wrap at large text sizes.
struct WeekStartSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var system

    private var preferences: Preferences { session.state.preferences }

    var body: some View {
        let effective = preferences.displayCalendar(system)
        let days = WeekStart.choices(in: effective)
        List {
            Section {
                choice(nil, title: Text("Как в iOS"), id: "system")
                ForEach(WeekStart.choices(in: system), id: \.self) { day in
                    choice(day, title: Text(verbatim: day.name(in: locale)), id: String(day.rawValue))
                }
            } header: {
                Text("Начало недели")
            } footer: {
                Text("Меняется только порядок дней в календаре Worktact. Расписание смен и расчётные периоды сохранятся.")
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section("Порядок дней в календаре") {
                Text(verbatim: days.map { $0.name(in: locale) }.joined(separator: " · "))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("calendar.week.preview")
            }
        }
        .navigationTitle("Первый день недели")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice(_ day: WeekStart?, title: Text, id: String) -> some View {
        let selected = preferences.weekStart == day
        return Button {
            if !selected { session.configure { $0.weekStart = day } }
        } label: {
            HStack {
                title.foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Mono.Space.small)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("calendar.week." + id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
