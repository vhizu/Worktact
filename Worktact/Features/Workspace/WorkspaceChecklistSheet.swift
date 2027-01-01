import SwiftUI

struct WorkspaceChecklistSheet: View {
    @Environment(\.profileLabels) private var profileLabels
    private enum Removal { case item(UUID), slot(UUID) }

    let snapshot: WorkspaceSnapshot
    let now: Date
    let save: WorkspaceSave
    private let initial: WorkspaceChecklistDraft
    @State private var draft: WorkspaceChecklistDraft
    @State private var ordering: EditMode = .inactive
    @State private var removal: Removal?

    init(snapshot: WorkspaceSnapshot, previous: ChecklistTemplate?, now: Date, save: @escaping WorkspaceSave) {
        self.snapshot = snapshot
        self.now = now
        self.save = save
        initial = WorkspaceChecklistDraft(previous: previous, zone: snapshot.zone, now: now)
        _draft = State(initialValue: initial)
    }

    var body: some View {
        let proposal = try? draft.proposal()
        let version = draft.original?.current.sequence ?? 0
        let changed = draft != initial
        let valid = version < Int.max && proposal != nil && proposal != draft.original?.current.schema
        MonoEditorSheet("Шаблон чек-листа", hasChanges: changed, isValid: valid,
                        ordering: $ordering, keyboardDone: { workspaceDismissKeyboard() }) {
            do { return await save(try draft.change(in: snapshot)) }
            catch { return WorkspaceProblem.explain(error).message }
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName).foregroundStyle(Mono.muted) }
                MonoField("Название чек-листа", text: $draft.schema.title,
                          issue: !changed || draft.schema.title.isFormLabel ? nil : FormInputIssue.title.message,
                          inputID: "workspace.checklist.title")
                if version == Int.max { MonoWarning("Невозможно создать следующую версию.") }
                if version > 0, valid {
                    LabeledContent("Версия после сохранения") { Text(version + 1, format: .number).foregroundStyle(Mono.muted) }
                    MonoNotice(.info, "Прежние выполнения сохранят свои пункты и отметки.")
                }
            }
            items
            repetition
            if draft.scheduled { schedule }
            if changed, let proposal, proposal == draft.original?.current.schema {
                Text("Итоговые данные совпадают с сохранёнными.").font(Mono.detail)
            }
        }
        .confirmationDialog(removalTitle, isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { target in
            Button("Убрать", role: .destructive) {
                switch target {
                case .item(let id): draft.schema.items.removeAll { $0.id == id }
                case .slot(let id): draft.slots.removeAll { $0.id == id }
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Прежние выполнения сохранят свои пункты и отметки.")
        }
    }

    private var removalTitle: LocalizedStringKey {
        guard case .item(let id) = removal,
              let index = draft.schema.items.firstIndex(where: { $0.id == id }) else {
            return "Убрать из черновика?"
        }
        return "Убрать пункт \(index + 1) — \(draft.schema.items[index].title)?"
    }

    private var items: some View {
        Section("Пункты") {
            Button("Добавить пункт", systemImage: "plus") {
                ordering = .inactive
                draft.schema.items.append(.init(id: UUID(), title: "", required: false))
            }
            .accessibilityIdentifier("workspace.checklist.add")
            if draft.schema.items.isEmpty {
                Text("Добавьте хотя бы один пункт.").font(Mono.detail).foregroundStyle(Mono.muted)
            } else if draft.schema.items.count > 1 {
                FormReorderButton(mode: $ordering)
            }
            ForEach($draft.schema.items) { $item in
                let position = (draft.schema.items.firstIndex { $0.id == item.id } ?? 0) + 1
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    HStack {
                        MonoField("Название пункта", text: $item.title,
                                  issue: item.title.isFormLabel ? nil : FormInputIssue.title.message,
                                  inputID: "workspace.checklist.item")
                        if draft.schema.items.count > 1 && !ordering.isEditing {
                            FormMoveMenu(id: item.id, title: item.title, items: $draft.schema.items)
                        }
                    }
                    MonoSwitchRow(
                        title: Text("Обязательный пункт"),
                        spokenTitle: Text("Обязательный пункт \(position) — \(item.title)"),
                        id: "workspace.checklist.required", isOn: $item.required
                    )
                    Button("Удалить пункт", role: .destructive) { removal = .item(item.id) }
                        .accessibilityLabel(Text("Удалить пункт \(position) — \(item.title)"))
                        .buttonStyle(.borderless)
                        .frame(minHeight: Mono.minimumTarget)
                }
            }
            .onMove { from, to in draft.schema.items.move(fromOffsets: from, toOffset: to) }
        }
    }

    private var repetition: some View {
        Section("Повторение") {
            Toggle("В начале смены", isOn: $draft.schema.atShiftStart)
            Toggle("По расписанию", isOn: $draft.scheduled)
            if draft.schema.atShiftStart && draft.scheduled {
                MonoNotice(.info, "Для начала смены и времени по расписанию создаются отдельные выполнения.")
            }
            Text("Чек-лист можно запустить вручную в любое время.")
                .font(Mono.detail).foregroundStyle(Mono.muted)
        }
    }

    @ViewBuilder private var schedule: some View {
        Section("Расписание") {
            Text(verbatim: draft.zone).font(Mono.detail).foregroundStyle(Mono.muted)
            if let first = draft.first, let date = WorkspaceCivil.date(first) {
                DatePicker("Начиная с", selection: Binding(
                    get: { date }, set: { draft.first = WorkspaceCivil.clock.localDay(containing: $0) }
                ), displayedComponents: .date)
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.timeZone, .gmt)
            }
            Picker("Частота", selection: $draft.mode) {
                Text("Через заданное число дней").tag(WorkspaceChecklistDraft.Repeat.interval)
                Text("По дням недели").tag(WorkspaceChecklistDraft.Repeat.weekdays)
            }
            if draft.mode == .interval {
                MonoField("Интервал в днях", text: $draft.interval)
                    .keyboardType(.numberPad)
            } else {
                WorkspaceWeekdays(selected: $draft.weekdays)
            }
        }
        Section("Время выполнения") {
            Button("Добавить время", systemImage: "plus") {
                guard let zone = TimeZone(identifier: draft.zone),
                      let instant = WorkCalendar(timeZone: zone).wallTime(at: now),
                      let time = WallTime(hour: instant.hour, minute: instant.minute) else { return }
                draft.slots.append(.init(id: UUID(), time: time))
            }
            ForEach($draft.slots) { $slot in
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    WorkspaceTimeControl(time: $slot.time)
                    Button("Убрать время", role: .destructive) { removal = .slot(slot.id) }
                        .buttonStyle(.borderless)
                        .frame(minHeight: Mono.minimumTarget)
                }
            }
            if draft.slots.isEmpty {
                MonoWarning("Добавьте время выполнения.")
            } else if Set(draft.slots.map(\.time)).count != draft.slots.count {
                MonoWarning("Время выполнения повторяется.")
            } else if let due = try? draft.preview(), let zone = TimeZone(identifier: draft.zone) {
                WorkspaceScheduleSummary(due: due).environment(\.timeZone, zone)
            } else {
                MonoWarning("Проверьте дату начала, дни недели и интервал повторения.")
            }
        }
    }
}

private struct WorkspaceWeekdays: View {
    @Environment(\.locale) private var locale
    @Binding var selected: [Int]

    var body: some View {
        let names = symbols
        ForEach(1...7, id: \.self) { day in
            Toggle(isOn: Binding(
                get: { selected.contains(day) },
                set: { on in
                    if on && !selected.contains(day) { selected.append(day) }
                    if !on { selected.removeAll { $0 == day } }
                }
            )) { Text(verbatim: names[day % 7]) }
        }
    }

    private var symbols: [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        return calendar.standaloneWeekdaySymbols
    }
}

private struct WorkspaceScheduleSummary: View {
    let due: [ChecklistSchedule.Due]

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            Text("Первый день по расписанию").font(Mono.action)
            ForEach(due, id: \.source) { slot in
                if let time = slot.resolution {
                    RegionalDateText(time.date, format: .dateTime.day().month().year().hour().minute(.twoDigits).second(.twoDigits),
                                     time: .standard)
                    if time.secondOccurrence != nil {
                        MonoWarning("При повторе часа используется первое вхождение.")
                    }
                } else {
                    MonoWarning("Местное время отсутствует. Выполнение не переносится автоматически.")
                }
            }
        }
    }
}

struct WorkspaceTimeControl: View {
    @Binding var time: WallTime

    var body: some View {
        DatePicker("Время", selection: Binding(
            get: { WorkspaceCivil.date(time) },
            set: { if let updated = WorkspaceCivil.time($0, keeping: time.second) { time = updated } }
        ), displayedComponents: .hourAndMinute)
        .environment(\.calendar, Calendar(identifier: .gregorian))
        .environment(\.timeZone, .gmt)
        Stepper(value: Binding(
            get: { time.second },
            set: { if let updated = WallTime(hour: time.hour, minute: time.minute, second: $0) { time = updated } }
        ), in: 0...59) {
            LabeledContent("Секунды") { Text(time.second, format: .number).foregroundStyle(Mono.muted) }
        }
    }
}
