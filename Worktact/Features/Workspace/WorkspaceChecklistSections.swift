import SwiftUI

struct WorkspaceChecklistSections: View {
    enum Progress: Hashable { case all, active, completed }

    let model: WorkspaceModel
    @State private var archive = false
    @State private var progress = Progress.all

    private var runs: [ChecklistRun] {
        model.snapshot.runs.filter { run in
            switch progress {
            case .all: true
            case .active: !run.completed
            case .completed: run.completed
            }
        }
    }

    var body: some View {
        Section {
            Button("Создать чек-лист", systemImage: "plus") { model.open(.checklist(nil)) }
                .accessibilityIdentifier("workspace.checklist.create")
            Button("Добавить напоминание", systemImage: "bell.badge") { model.open(.reminder(nil)) }
        }
        Section("Выполнения") {
            Picker("Показать", selection: $progress) {
                Text("Все").tag(Progress.all)
                Text("Незавершённые").tag(Progress.active)
                Text("Завершённые").tag(Progress.completed)
            }
            if runs.isEmpty { Text("Нет выполнений в выбранной группе.").foregroundStyle(Mono.muted) }
            ForEach(runs) { run in
                Button { model.open(.run(run, creating: false)) } label: {
                    VStack(alignment: .leading, spacing: Mono.Space.tight) {
                        Label {
                            Text(verbatim: run.version.schema.title).font(Mono.action)
                        } icon: {
                            Image(systemName: run.completed ? "checkmark.circle.fill" : "circle")
                        }
                        WorkspaceRunCaption(snapshot: model.snapshot, run: run)
                        WorkspaceProgress(run: run)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("workspace.run.open")
            }
        }
        Section("Шаблоны чек-листов") {
            Toggle("Показать архив", isOn: $archive)
            ForEach(model.snapshot.checklists.filter { $0.archived == archive }) { template in
                DisclosureGroup {
                    LabeledContent("Количество пунктов") { Text(template.current.schema.items.count, format: .number) }
                    LabeledContent("Версия") { Text(template.current.sequence, format: .number) }
                    if template.current.schema.atShiftStart { Text("В начале смены") }
                    if template.current.schema.schedule != nil { Text("По расписанию") }
                    if !archive {
                        Button("Начать вручную", systemImage: "play") { model.begin(template) }
                            .accessibilityIdentifier("workspace.run.start")
                        Button("Изменить шаблон", systemImage: "pencil") { model.open(.checklist(template)) }
                    }
                    WorkspaceArchiveButton(archived: archive, change: archiveChange(template), model: model)
                } label: {
                    Label { Text(verbatim: template.current.schema.title) } icon: { Image(systemName: "checklist") }
                }
                    .accessibilityIdentifier("workspace.checklist.actions")
            }
        }
        Section("Напоминания") {
            if model.snapshot.reminders.isEmpty {
                Text("Напоминаний пока нет.").font(Mono.detail).foregroundStyle(Mono.muted)
            }
            ForEach(model.snapshot.reminders) { rule in
                Button { model.open(.reminder(rule)) } label: {
                    VStack(alignment: .leading, spacing: Mono.Space.tight) {
                        if let title = target(rule) {
                            Text(verbatim: title).font(Mono.action)
                        } else {
                            MonoWarning("Цель напоминания недоступна.")
                        }
                        reminderTiming(rule).font(Mono.detail)
                        if !rule.enabled || !model.snapshot.available(rule.destination) {
                            Label("Отключено", systemImage: "bell.slash").font(Mono.detail)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func archiveChange(_ template: ChecklistTemplate) -> WorkspaceChange {
        var next = template
        next.setArchived(!template.archived)
        return .checklist(previous: template, value: next)
    }

    private func target(_ rule: WorkspaceReminder.Rule) -> String? {
        switch rule.destination {
        case .form(let id):
            model.snapshot.forms.first { $0.id == id && !$0.archived }?.current.schema.title
        case .checklist(let id):
            model.snapshot.checklists.first { $0.id == id && !$0.archived }?.current.schema.title
        }
    }

    @ViewBuilder private func reminderTiming(_ rule: WorkspaceReminder.Rule) -> some View {
        switch rule.timing {
        case .afterStart(let seconds): offset("После начала", seconds)
        case .beforeEnd(let seconds): offset("Перед окончанием смены", seconds)
        case .every(let seconds): offset("Интервал", seconds)
        case .daily(let time):
            LabeledContent("В заданное время", value: String(format: "%02d:%02d:%02d", time.hour, time.minute, time.second))
        }
    }

    private func offset(_ label: LocalizedStringKey, _ seconds: Int) -> some View {
        LabeledContent(label) {
            Text(Duration.seconds(seconds), format: .time(pattern: .hourMinuteSecond))
        }
    }
}

private struct WorkspaceRunCaption: View {
    let snapshot: WorkspaceSnapshot
    let run: ChecklistRun

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            switch run.source {
            case .manual: Text("Запущен вручную")
            case .shift(let id), .prompted(let id):
                if let shift = snapshot.shifts.first(where: { $0.id == id }) {
                    Text(verbatim: shift.title)
                } else { Text("В начале смены") }
            case .scheduled(_, let day):
                if let date = WorkspaceCivil.date(day) {
                    LabeledContent("По расписанию") { Text(date, style: .date).environment(\.timeZone, .gmt) }
                }
            }
            Text(run.created, format: .dateTime.day().month(.abbreviated).year().hour().minute())
        }
        .font(Mono.detail)
        .foregroundStyle(Mono.muted)
    }
}

private struct WorkspaceProgress: View {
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

struct WorkspaceRunSheet: View {
    let snapshot: WorkspaceSnapshot
    let initial: ChecklistRun
    let creating: Bool
    let clock: any WorkClock
    let save: WorkspaceSave
    @State private var run: ChecklistRun
    @State private var problem: WorkspaceProblem?

    init(snapshot: WorkspaceSnapshot, run: ChecklistRun, creating: Bool, clock: any WorkClock,
         save: @escaping WorkspaceSave) {
        self.snapshot = snapshot
        initial = run
        self.creating = creating
        self.clock = clock
        self.save = save
        _run = State(initialValue: run)
    }

    var body: some View {
        MonoEditorSheet("Выполнение чек-листа", hasChanges: creating || run != initial, isValid: problem == nil) {
            return await save(.run(previous: creating ? nil : initial, value: run))
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: snapshot.profileName) }
                Text(verbatim: run.version.schema.title).font(Mono.heading)
                WorkspaceRunCaption(snapshot: snapshot, run: run)
                LabeledContent("Версия") { Text(run.version.sequence, format: .number) }
                WorkspaceProgress(run: run)
                if let problem { MonoNotice(.error, problem.message) }
            }
            Section {
                ForEach(run.version.schema.items) { item in
                    Toggle(isOn: Binding(
                        get: { run.checked.contains(item.id) },
                        set: { apply(.set(item.id, checked: $0)) }
                    )) {
                        VStack(alignment: .leading, spacing: Mono.Space.tight) {
                            Text(verbatim: item.title)
                            if item.required { Text("Обязательный пункт").font(Mono.detail.weight(.semibold)) }
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .disabled(run.completed)
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityIdentifier("workspace.run.item")
                }
            }
            Section {
                if run.completed {
                    Button("Открыть снова", systemImage: "arrow.uturn.backward") { apply(.reopen) }
                        .accessibilityIdentifier("workspace.run.reopen")
                } else {
                    if !run.remainingRequired.isEmpty { MonoWarning(WorkspaceProblem.required.message) }
                    Button("Завершить чек-лист") { apply(.complete) }
                        .buttonStyle(MonoPrimaryStyle())
                        .disabled(!run.remainingRequired.isEmpty)
                        .accessibilityIdentifier("workspace.run.complete")
                }
                Text("Изменения относятся только к этому выполнению. Сохраните их перед закрытием.")
                    .font(Mono.detail).foregroundStyle(Mono.muted)
            }
        }
        .environment(\.timeZone, snapshot.zone)
    }

    private func apply(_ action: ChecklistRun.Action) {
        do {
            try run.apply(action, to: initial.id, revision: run.revision, at: clock.now())
            problem = nil
        } catch { problem = WorkspaceProblem.explain(error) }
    }
}
