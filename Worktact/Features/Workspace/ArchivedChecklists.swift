import SwiftUI

struct ArchivedChecklists: View {
    private enum Grouping: Hashable { case runs, templates, reminders }
    let model: WorkspaceModel
    @State private var selection = Grouping.runs

    var body: some View {
        Section {
            Picker("Показать", selection: $selection) {
                Text("Выполнения").tag(Grouping.runs)
                Text("Шаблоны чек-листов").tag(Grouping.templates)
                Text("Напоминания").tag(Grouping.reminders)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("workspace.archive.checklist.group")
        }
        switch selection {
        case .runs:
            Section("Выполнения") {
                if model.snapshot.runs.isEmpty {
                    Text("Нет выполнений в выбранной группе.").foregroundStyle(Mono.muted)
                }
                ArchivedRows(rows: model.snapshot.runs) { run in
                    Button {
                        model.open(.run(run, creating: false))
                    } label: {
                        VStack(alignment: .leading, spacing: Mono.Space.tight) {
                            Text(verbatim: run.version.schema.title).font(Mono.action)
                            Text(run.created, format: .dateTime.day().month().year().hour().minute().second())
                                .font(Mono.detail).foregroundStyle(Mono.muted)
                            ArchivedProgress(run: run)
                        }
                        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("workspace.archive.run")
                }
            }
        case .templates:
            Section("Шаблоны чек-листов") {
                if model.snapshot.checklists.isEmpty { Text("Шаблонов нет").foregroundStyle(Mono.muted) }
                ArchivedRows(rows: model.snapshot.checklists) { template in
                    Button {
                        model.open(.checklist(template))
                    } label: {
                        ArchivedTemplateLabel(title: template.current.schema.title,
                                              version: template.current.sequence, archived: template.archived)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("workspace.archive.checklist")
                }
            }
        case .reminders:
            Section("Напоминания") {
                if model.snapshot.reminders.isEmpty { Text("Напоминаний пока нет.").foregroundStyle(Mono.muted) }
                ArchivedRows(rows: model.snapshot.reminders) { rule in
                    ArchivedReminder(rule: rule, snapshot: model.snapshot)
                }
            }
        }
    }
}

private struct ArchivedProgress: View {
    let run: ChecklistRun

    var body: some View {
        ProgressView(value: Double(run.progress.done), total: Double(run.progress.total)) {
            if run.completed { Text("Завершено") } else { Text("Не завершено") }
        } currentValueLabel: {
            Text(verbatim: "\(run.progress.done) / \(run.progress.total)").monospacedDigit()
        }
        .font(Mono.detail)
    }
}

struct ArchivedRun: View {
    let run: ChecklistRun
    let snapshot: WorkspaceSnapshot

    var body: some View {
        List {
            Section {
                Text(verbatim: run.version.schema.title).font(Mono.action)
                LabeledContent("Версия") { Text(run.version.sequence, format: .number) }
                source
                LabeledContent("Создано") { ArchivedInstant(date: run.created, zone: snapshot.zone.identifier) }
                LabeledContent("Изменено") { ArchivedInstant(date: run.modified, zone: snapshot.zone.identifier) }
                NavigationLink {
                    List { ArchivedChecklistContent(version: run.version) }
                        .navigationTitle("Исходный шаблон")
                } label: {
                    Label("Исходный шаблон", systemImage: "checklist")
                }
                ArchivedProgress(run: run)
            }
            Section("Пункты") {
                ForEach(run.version.schema.items) { item in
                    ArchivedChecklistItem(item: item, checked: run.checked.contains(item.id))
                }
            }
        }
        .navigationTitle("Выполнение чек-листа")
    }

    @ViewBuilder private var source: some View {
        switch run.source {
        case .manual:
            Text("Запущен вручную")
        case .shift(let id), .prompted(let id):
            if case .prompted = run.source { Text("Запущен по напоминанию") }
            else { Text("В начале смены") }
            LabeledContent("Смена") {
                if let shift = snapshot.shifts.first(where: { $0.id == id }) { Text(verbatim: shift.title) }
                else { Text("Исходная смена") }
            }
        case .scheduled(let slot, let day):
            LabeledContent("По расписанию") { ArchivedDay(day: day) }
            if let schedule = run.version.schema.schedule,
               let event = schedule.slots.first(where: { $0.id == slot }) {
                LabeledContent("Время выполнения") { ArchivedWallTime(time: event.time) }
                Text(verbatim: schedule.zone).font(Mono.detail).foregroundStyle(Mono.muted)
            }
        }
    }
}

struct ArchivedChecklistTemplate: View {
    let template: ChecklistTemplate
    let snapshot: WorkspaceSnapshot

    var body: some View {
        List {
            if template.current.sequence > 1 {
                Section {
                    NavigationLink {
                        ArchivedVersions(load: {
                            try await ArchivedWorkspaceHistory.checklists(for: template, in: snapshot)
                        }, title: { $0.schema.title }, number: { $0.sequence }) { version in
                            List { ArchivedChecklistContent(version: version) }
                                .navigationTitle("Чек-лист")
                        }
                    } label: {
                        Label("Предыдущие версии", systemImage: "clock.arrow.circlepath")
                    }
                    .accessibilityIdentifier("workspace.archive.checklist.history")
                }
            }
            ArchivedChecklistContent(version: template.current)
        }
        .navigationTitle("Чек-лист")
    }
}

private struct ArchivedChecklistContent: View {
    let version: ChecklistVersion

    var body: some View {
        Section {
            Text(verbatim: version.schema.title).font(Mono.action)
            LabeledContent("Версия") { Text(version.sequence, format: .number) }
            if version.schema.atShiftStart { Label("В начале смены", systemImage: "clock") }
            if !version.schema.atShiftStart && version.schema.schedule == nil { Text("Вручную") }
        }
        if let schedule = version.schema.schedule { ArchivedSchedule(schedule: schedule) }
        Section("Пункты") {
            ForEach(version.schema.items) { item in
                ArchivedChecklistItem(item: item, checked: nil)
            }
        }
    }
}

private struct ArchivedChecklistItem: View {
    let item: ChecklistDraft.Item
    let checked: Bool?

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(verbatim: item.title)
            if item.required { Text("Обязательный пункт").font(Mono.detail) }
            if let checked {
                if checked { Label("Отмечено", systemImage: "checkmark.circle.fill").font(Mono.detail) }
                else { Label("Не отмечено", systemImage: "circle").font(Mono.detail) }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ArchivedDay: View {
    let day: LocalDay

    var body: some View {
        Text(verbatim: String(format: "%04d-%02d-%02d", day.year, day.month, day.day)).monospacedDigit()
    }
}

private struct ArchivedWallTime: View {
    let time: WallTime

    var body: some View {
        Text(verbatim: String(format: "%02d:%02d:%02d", time.hour, time.minute, time.second)).monospacedDigit()
    }
}

private struct ArchivedSchedule: View {
    @Environment(\.locale) private var locale
    let schedule: ChecklistSchedule

    var body: some View {
        Section("По расписанию") {
            Text(verbatim: schedule.zone)
            LabeledContent("Первый день по расписанию") { ArchivedDay(day: schedule.first) }
            switch schedule.rhythm {
            case .every(let days):
                LabeledContent("Интервал в днях") { Text(days, format: .number) }
            case .weekdays(let days):
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Text("По дням недели").font(Mono.detail).foregroundStyle(Mono.muted)
                    Text(verbatim: weekdayNames(days))
                }
            }
        }
        Section("Время выполнения") {
            ForEach(schedule.slots) { slot in ArchivedWallTime(time: slot.time) }
        }
    }

    private func weekdayNames(_ days: [Int]) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let names = calendar.standaloneWeekdaySymbols
        return days.sorted().map { names[$0 % 7] }.joined(separator: ", ")
    }
}

private struct ArchivedReminder: View {
    let rule: WorkspaceReminder.Rule
    let snapshot: WorkspaceSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            if let title {
                Text(verbatim: title).font(Mono.action)
            } else {
                MonoWarning("Цель напоминания недоступна.")
            }
            switch rule.timing {
            case .afterStart(let seconds): offset("После начала", seconds)
            case .beforeEnd(let seconds): offset("Перед окончанием смены", seconds)
            case .every(let seconds): offset("Интервал", seconds)
            case .daily(let time):
                LabeledContent("В заданное время") { ArchivedWallTime(time: time) }
                Text(verbatim: snapshot.zone.identifier).font(Mono.detail).foregroundStyle(Mono.muted)
            }
            if rule.enabled {
                Label("Приостановлено на время архивации", systemImage: "bell.slash").font(Mono.detail)
            } else {
                Label("Отключено", systemImage: "bell.slash").font(Mono.detail)
            }
        }
    }

    private var title: String? {
        switch rule.destination {
        case .form(let id): snapshot.forms.first { $0.id == id }?.current.schema.title
        case .checklist(let id): snapshot.checklists.first { $0.id == id }?.current.schema.title
        }
    }

    private func offset(_ key: LocalizedStringKey, _ seconds: Int) -> some View {
        LabeledContent(key) { Text(Duration.seconds(seconds), format: .time(pattern: .hourMinuteSecond)) }
    }
}
