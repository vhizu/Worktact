import SwiftUI
import UIKit

struct RestSettingsLink: View {
    let policy: TrackingPolicy
    @State private var draft: TrackingPolicy?
    var body: some View {
        Button("Перерывы и уведомления", systemImage: "cup.and.saucer") { draft = policy }
            .frame(minHeight: 44)
            .accessibilityIdentifier("settings.rest")
            .sheet(isPresented: Binding(get: { draft != nil }, set: { if !$0 { draft = nil } })) {
                if let draft { RestSettings(policy: draft) }
            }
    }
}

private struct DurationField: View {
    let label: LocalizedStringKey
    @Binding var seconds: Int?
    @State private var entry: String

    init(_ label: LocalizedStringKey, _ value: Binding<Int?>) {
        self.label = label
        _seconds = value
        _entry = State(initialValue: DurationInput.render(value.wrappedValue))
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(label).font(.subheadline)
            TextField("Не задано", text: $entry)
                .keyboardType(.numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(Text(label))
                .frame(minHeight: 44)
                .onChange(of: entry) { _, next in
                    do { seconds = try DurationInput.parse(next) }
                    catch { seconds = -1 }
                }
            if seconds == -1 { MonoWarning("Введите минуты или часы, минуты и секунды через двоеточие.") }
        }
    }
}

struct RestSettings: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    @Environment(\.openURL) private var openURL
    let policy: TrackingPolicy
    @State private var rules: BreakPolicy
    @State private var options: ReminderOptions
    @State private var removal: BreakKind?
    @State private var allowed = false
    @State private var denied = false

    init(policy: TrackingPolicy) {
        self.policy = policy
        _rules = State(initialValue: policy.breaks)
        _options = State(initialValue: policy.reminders)
    }

    private var valid: Bool {
        do {
            try rules.validate()
            try options.validate()
            return !rules.kinds.isEmpty
        } catch { return false }
    }

    var body: some View {
        MonoEditorSheet("Перерывы и уведомления", hasChanges: rules != policy.breaks || options != policy.reminders,
                        isValid: valid, save: save) {
            Section {
                if let profile = session.state.profiles.first(where: { $0.id == policy.profile }) {
                    Label(profileLabels[profile.id] ?? profile.name, systemImage: profile.icon.rawValue)
                }
                Text("Виды и лимиты действуют со следующей смены. Текущая смена и история сохраняют прежние правила.")
                Text("Введите минуты или ЧЧ:ММ:СС. Пустое поле означает отсутствие ограничения или сигнала.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("Общий отдых за смену") {
                DurationField("Лимит", $rules.limitSeconds)
                DurationField("Предупредить до лимита за", $rules.warningBeforeLimit)
                if let warning = rules.warningBeforeLimit, warning > (rules.limitSeconds ?? -1) {
                    MonoWarning("Для предупреждения укажите лимит не меньше времени предупреждения.")
                }
            }
            ForEach($rules.kinds) { $kind in
                Section {
                    MonoField("Название", text: $kind.name)
                    Toggle("Оплачиваемый", isOn: $kind.paid)
                    Toggle("Входит в общий лимит", isOn: $kind.countsTowardLimit)
                    Toggle("Быстрый старт", isOn: Binding(get: { rules.defaultKind == kind.id },
                                                        set: { rules.defaultKind = $0 ? kind.id : nil }))
                    DurationField("Целевая длительность", $kind.targetSeconds)
                    DurationField("Предупредить до цели за", $kind.warningBeforeTarget)
                    if let warning = kind.warningBeforeTarget, warning > (kind.targetSeconds ?? -1) {
                        MonoWarning("Укажите цель не меньше времени предупреждения.")
                    }
                    if rules.kinds.count > 1 {
                        Button("Удалить вид", role: .destructive) { removal = kind }
                    }
                } header: { Text("Вид перерыва") }
            }
            Button("Добавить вид перерыва", systemImage: "plus") {
                rules.kinds.append(BreakKind(id: UUID(), name: "", paid: false, countsTowardLimit: true))
            }
            notificationSettings
            if !valid { MonoWarning("Проверьте названия и длительности. Предупреждение не может быть больше цели или лимита.") }
        }
        .tint(session.state.preferences.accent.switchTint)
        .task { allowed = await LocalReminders.allowed() }
        .confirmationDialog("Удалить вид из будущих смен?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { kind in
            Button("Удалить", role: .destructive) {
                rules.kinds.removeAll { $0.id == kind.id }
                if rules.defaultKind == kind.id { rules.defaultKind = nil }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func option(_ key: WritableKeyPath<ModuleReminderOptions, Bool>) -> Binding<Bool> {
        Binding(get: { options.modules?[keyPath: key] ?? false }, set: { enabled in
            var next = options.modules ?? ModuleReminderOptions()
            next[keyPath: key] = enabled
            options.modules = next == ModuleReminderOptions() ? nil : next
        })
    }

    private enum TimingWarning { case missingEnd, gap, repeated }

    private var warnings: Set<TimingWarning> {
        Set(session.reminderWarnings.compactMap { warning in
            switch warning {
            case .work(let owner, _, _, let issue) where owner == policy.profile:
                switch issue {
                case .missingEnd: return .missingEnd
                case .gap: return .gap
                case .repeated: return .repeated
                }
            case .pay(let owner, _, let issue) where owner == policy.profile:
                switch issue {
                case .gap: return .gap
                case .repeated: return .repeated
                }
            default: return nil
            }
        })
    }

    @ViewBuilder private var notificationSettings: some View {
        Section {
            if session.state.preferences.modules.contains(.schedule) {
                DurationField("До начала смены за", $options.beforeStart)
            }
            DurationField("До конца смены за", $options.beforeEnd)
            Toggle("Цель перерыва", isOn: $options.breakTargets)
            Toggle("Общий лимит", isOn: $options.restLimit)
            Toggle("Звук", isOn: $options.sound)
            let modules = session.state.preferences.modules
            if modules.contains(.earnings) {
                Toggle("Даты выплат", isOn: option(\.payments))
                    .accessibilityIdentifier("reminders.payments")
            }
            if modules.contains(.workspace) {
                Toggle("Рабочие задачи", isOn: option(\.tasks))
                    .accessibilityIdentifier("reminders.tasks")
                Toggle("Незавершённые чек-листы", isOn: option(\.checklists))
                    .accessibilityIdentifier("reminders.lists")
            }
            if modules.contains(.earnings) || modules.contains(.workspace) {
                Toggle("Звук для задач и выплат", isOn: option(\.sound))
                if warnings.contains(.missingEnd) { MonoWarning("Укажите конец смены для напоминаний перед завершением.") }
                if warnings.contains(.gap) { MonoWarning("Часть напоминаний пропущена из-за перевода часов.") }
                if warnings.contains(.repeated) { MonoWarning("При повторе местного времени будет одно напоминание.") }
            }
            if !allowed {
                if denied {
                    Button("Открыть настройки iPhone") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                } else {
                    Button("Разрешить уведомления") {
                        Task {
                            allowed = (try? await LocalReminders.request()) == true
                            denied = !allowed
                            if allowed { await session.refreshWork() }
                        }
                    }
                }
                Text("Без разрешения уведомления не придут. Учёт смен продолжит работать.")
            } else if session.reminderIssue {
                MonoWarning("Не все напоминания удалось запланировать.")
                Button("Повторить") { Task { await session.refreshWork() } }
            }
        } header: { Text("Уведомления") } footer: {
            Text("Ноль означает сигнал в момент события. Изменения напоминаний действуют после сохранения. В уведомлении нет названия работы или суммы.")
        }
    }

    private func save() async -> LocalizedStringKey? {
        do {
            try await session.submit(.settings(rules, options), policy: policy)
            return nil
        } catch { return trackingMessage(error) }
    }
}
