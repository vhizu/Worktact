import SwiftUI

struct WorkspaceReminderSheet: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let snapshot: WorkspaceSnapshot
    let save: WorkspaceSave
    @State private var initial: WorkspaceReminderDraft
    @State private var draft: WorkspaceReminderDraft
    @State private var askingDelete = false
    @State private var deleting = false
    @State private var deleteFailure: LocalizedStringKey?

    init(snapshot: WorkspaceSnapshot, previous: WorkspaceReminder.Rule?, now: Date, save: @escaping WorkspaceSave) {
        self.snapshot = snapshot
        self.save = save
        let draft = WorkspaceReminderDraft(previous: previous, zone: snapshot.zone, now: now)
        _draft = State(initialValue: draft)
        _initial = State(initialValue: draft)
    }

    private var changed: Bool { draft != initial }
    private var valid: Bool { (try? draft.change(in: snapshot)) != nil }

    var body: some View {
        MonoEditorSheet("Напоминание", hasChanges: changed, isValid: valid && !deleting,
                        keyboardDone: { workspaceDismissKeyboard() }) {
            do { return await save(try draft.change(in: snapshot)) }
            catch { return WorkspaceProblem.explain(error).message }
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName) }
                Toggle("Включено", isOn: $draft.enabled)
                Picker("Что открыть", selection: $draft.target) {
                    Text("Чек-лист").tag(WorkspaceReminderDraft.Target.checklist)
                    Text("Форма").tag(WorkspaceReminderDraft.Target.form)
                }
                target
                if draft.destination == nil {
                    MonoWarning("Выберите активный шаблон.")
                } else if let destination = draft.destination, !snapshot.available(destination) {
                    MonoWarning("Цель напоминания недоступна.")
                }
            }
            Section("Когда напомнить") {
                Picker("Условие", selection: $draft.mode) {
                    Text("После начала").tag(WorkspaceReminderDraft.Timing.after)
                    Text("Периодически").tag(WorkspaceReminderDraft.Timing.recurring)
                    Text("Перед окончанием смены").tag(WorkspaceReminderDraft.Timing.before)
                    Text("В заданное время").tag(WorkspaceReminderDraft.Timing.daily)
                }
                if draft.mode == .daily {
                    if let time = Binding<WallTime>($draft.time) { WorkspaceTimeControl(time: time) }
                    Text("Используется часовой пояс смены.").font(Mono.detail)
                } else {
                    MonoField("Минуты или ЧЧ:ММ:СС", text: $draft.duration)
                        .keyboardType(.numbersAndPunctuation)
                    if (try? draft.timing()) == nil {
                        if draft.mode == .recurring { MonoWarning("Укажите положительную длительность.") }
                        else { MonoWarning("Укажите время без отрицательного знака.") }
                    }
                }
                if draft.mode == .before {
                    MonoNotice(.info, "Для напоминания до окончания нужно указать конец смены.")
                }
                Text("Доставка во время смены зависит от настроек уведомлений и разрешения системы.")
                    .font(Mono.detail).foregroundStyle(Mono.muted)
                if changed, !valid, (try? draft.timing()) != nil,
                   let destination = draft.destination, snapshot.available(destination) {
                    Text("Итоговые данные совпадают с сохранёнными.").font(Mono.detail)
                }
            }
            if let original = draft.original {
                Section {
                    Button("Удалить напоминание", role: .destructive) { askingDelete = true }
                        .disabled(changed)
                    if let deleteFailure { MonoNotice(.error, deleteFailure) }
                }
                .confirmationDialog("Удалить напоминание?", isPresented: $askingDelete, titleVisibility: .visible) {
                    Button("Удалить напоминание", role: .destructive) { delete(original) }
                    Button("Отмена", role: .cancel) {}
                }
            }
        }
        .disabled(deleting)
        .interactiveDismissDisabled(changed || deleting)
    }

    @ViewBuilder private var target: some View {
        switch draft.target {
        case .checklist:
            Picker("Чек-лист", selection: $draft.checklist) {
                Text("Не указано").tag(nil as UUID?)
                if let id = draft.checklist, !snapshot.available(.checklist(id)) {
                    unavailable(.checklist(id)).tag(Optional(id))
                }
                ForEach(snapshot.checklists.filter { !$0.archived }) { template in
                    Text(verbatim: snapshot.templateTitles.title(template.current)).tag(Optional(template.id))
                }
            }
        case .form:
            Picker("Шаблон", selection: $draft.form) {
                Text("Не указано").tag(nil as UUID?)
                if let id = draft.form, !snapshot.available(.form(id)) {
                    unavailable(.form(id)).tag(Optional(id))
                }
                ForEach(snapshot.forms.filter { !$0.archived }) { template in
                    Text(verbatim: snapshot.templateTitles.title(template.current)).tag(Optional(template.id))
                }
            }
        }
    }

    private func unavailable(_ target: WorkspaceReminder.Destination) -> Text {
        if let name = snapshot.templateTitles.title(of: target) {
            return Text(verbatim: String(localized: "Недоступно", locale: locale) + " · " + name)
        }
        return Text("Недоступно")
    }

    private func delete(_ rule: WorkspaceReminder.Rule) {
        guard !changed, !deleting else { return }
        deleting = true
        Task { @MainActor in
            deleteFailure = await save(.reminder(previous: rule, value: nil))
            deleting = false
            if deleteFailure == nil { dismiss() }
        }
    }
}
