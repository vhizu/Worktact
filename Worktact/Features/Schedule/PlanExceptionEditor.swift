import SwiftUI

struct PlanExceptionEditor: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    private enum Action: Hashable { case extra, replace, absence, reset }
    private enum Leave: CaseIterable, Hashable {
        case vacation, sick, timeOff, missed, custom
        var name: String {
            switch self {
            case .vacation: String(localized: "Отпуск")
            case .sick: String(localized: "Больничный")
            case .timeOff: String(localized: "Отгул")
            case .missed: String(localized: "Отсутствие")
            case .custom: String(localized: "Другая причина")
            }
        }
    }

    let policy: TrackingPolicy
    let original: PlannedPeriod?
    let previous: PlanChange?
    private let key: OccurrenceKey
    @State private var action: Action
    @State private var name: String
    @State private var note = ""
    @State private var start: Date
    @State private var end: Date
    @State private var leave = Leave.vacation
    @State private var color: UInt32
    @State private var confirmed = false
    @State private var overlap = false
    @State private var accepted = false

    init(policy: TrackingPolicy, day: Date, original: PlannedPeriod? = nil, previous: PlanChange? = nil) {
        self.policy = policy
        self.original = original
        self.previous = previous
        let key = original?.id ?? previous?.id ?? OccurrenceKey(profile: policy.profile, origin: .extra(UUID()))
        self.key = key
        let initial: Action
        if case .extra = key.origin { initial = .extra }
        else { initial = original == nil ? .reset : .replace }
        _action = State(initialValue: initial)
        _name = State(initialValue: original?.title ?? "")
        _start = State(initialValue: original?.span.start ?? day)
        _end = State(initialValue: original?.span.end ?? day.addingTimeInterval(3600))
        _color = State(initialValue: original?.colorRGB ?? 0x4D739F)
        _note = State(initialValue: previous?.reason ?? "")
    }

    private var extra: Bool { if case .extra = key.origin { true } else { false } }
    private var range: WorkInterval? { WorkInterval(start: start, end: end) }
    private var operation: TrackingOperation? {
        let clean = note.trimmingCharacters(in: .whitespacesAndNewlines)
        switch action {
        case .reset: return previous != nil ? .clear(key) : nil
        case .absence:
            let reason = leave == .custom ? clean : leave.name
            guard !reason.isEmpty else { return nil }
            return .exception(PlanChange(id: key, reason: reason, operation: .absence))
        case .extra, .replace:
            let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let range, !title.isEmpty else { return nil }
            let update: PlanChange.Operation = extra ? .extra(title,color,range) : .replace(title,color,range)
            let fallback = extra ? String(localized: "Дополнительная смена") : String(localized: "Замена")
            return .exception(PlanChange(id: key, reason: clean.isEmpty ? fallback : clean, operation: update))
        }
    }

    var body: some View {
        MonoEditorSheet("Разовое изменение", hasChanges: true,
                        isValid: operation != nil && confirmed && (!overlap || accepted), save: save) {
            Section {
                if let profile = session.state.profiles.first(where: { $0.id == policy.profile }) {
                    Label(profileLabels[profile.id] ?? profile.name, systemImage: profile.icon.rawValue)
                }
                Text(verbatim: policy.zone)
                if let original {
                    Text(verbatim: region.interval(original.span, zone: original.zone))
                }
                Picker("Действие", selection: $action) {
                    if extra { Text("Дополнительная смена").tag(Action.extra) }
                    else {
                        if original != nil { Text("Замена").tag(Action.replace) }
                        Text("Отсутствие").tag(Action.absence)
                    }
                    if previous != nil {
                        if extra { Text("Удалить дополнительную смену").tag(Action.reset) }
                        else { Text("Вернуть правило").tag(Action.reset) }
                    }
                }.pickerStyle(.inline)
            }
            if action == .replace || action == .extra {
                Section {
                    MonoField("Название", text: $name)
                    DatePicker("Начало", selection: $start)
                    DatePicker("Окончание", selection: $end)
                    if let range { MonoValueLine("Длительность", value: workDuration(range.seconds)) }
                    else { MonoWarning("Проверьте время") }
                    Picker("Цвет", selection: $color) {
                        ForEach(palette, id: \.self) { rgb in
                            Label {
                                Text(verbatim: String(format: "#%06X", rgb))
                            } icon: {
                                Image(systemName: "circle.fill").foregroundStyle(calendarTint(rgb))
                            }.tag(rgb)
                        }
                    }
                    MonoField("Причина", text: $note)
                }
            } else if action == .absence {
                Section {
                    Picker("Причина", selection: $leave) {
                        ForEach(Leave.allCases, id: \.self) { option in Text(verbatim: option.name).tag(option) }
                    }
                    if leave == .custom { MonoField("Другая причина", text: $note) }
                }
            }
            Section {
                Text("Меняется только выбранный план. Уже учтённые смены и перерывы сохранятся.")
                if overlap {
                    MonoWarning("Есть пересечение с другой сменой. Проверьте границы и подтвердите пересечение.")
                    Toggle("Сохранить с пересечением", isOn: $accepted)
                }
                Toggle("Подтвердить изменение", isOn: $confirmed)
            }
        }
        .tint(session.state.preferences.accent.switchTint)
        .environment(\.timeZone, TimeZone(identifier: policy.zone) ?? .gmt)
        .onChange(of: action) { _, _ in reset() }
        .onChange(of: range) { _, _ in reset() }
        .onChange(of: leave) { _, _ in reset() }
    }

    private var palette: [UInt32] {
        var result: [UInt32] = [0x4D739F,0x147D64,0x995120,0x5F47AC,0x323232]
        if !result.contains(color) { result.append(color) }
        return result
    }

    private func reset() {
        accepted = false
        overlap = false
        confirmed = false
    }

    private func save() async -> LocalizedStringKey? {
        guard let operation, confirmed else { return "Проверьте время" }
        do {
            try await session.submit(operation, policy: policy, acceptingConflicts: accepted)
            return nil
        } catch TrackingIssue.conflict {
            overlap = true
            return "Есть пересечение с другой сменой. Проверьте границы и подтвердите пересечение."
        } catch { return trackingMessage(error) }
    }
}

func calendarTint(_ value: UInt32) -> Color {
    Color(red: Double(value >> 16) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255)
}
