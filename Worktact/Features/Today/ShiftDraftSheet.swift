import SwiftUI

private extension ShiftDraftMode {
    var title: LocalizedStringKey {
        switch self {
        case .add: "Добавить смену"
        case .start: "Начать с указанного времени"
        case .finish: "Указать окончание"
        case .adjustStart: "Изменить начало"
        case .deadline: "Окончание смены"
        case .correct: "Исправить время"
        case .rest(nil): "Добавить перерыв"
        case .rest(.some): "Изменить перерыв"
        }
    }
}

private struct ShiftDateField: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.timeZone) private var zone
    let title: LocalizedStringKey
    @Binding var date: Date

    private var second: Int { WorkCalendar(timeZone: zone).wallTime(at: date)?.second ?? 0 }

    private var repeated: WorkCalendar.ResolvedTime? {
        let calendar = WorkCalendar(timeZone: zone)
        guard let day = calendar.localDay(containing: date),
              let time = calendar.wallTime(at: date),
              let resolved = try? calendar.resolve(time, on: day), resolved.secondOccurrence != nil
        else { return nil }
        return resolved
    }

    private var seconds: Binding<Int> {
        Binding(get: { second }, set: { newValue in
            let base = floor(date.timeIntervalSinceReferenceDate)
            date = Date(timeIntervalSinceReferenceDate: base + Double(newValue - second))
        })
    }

    var body: some View {
        Section {
            DatePicker(title, selection: $date, displayedComponents: .date)
                .labelsHidden()
                .accessibilityLabel(Text(title))
                .frame(minHeight: Mono.minimumTarget)
            DatePicker(title, selection: $date, displayedComponents: .hourAndMinute)
                .labelsHidden()
                .accessibilityLabel(Text(title))
                .frame(minHeight: Mono.minimumTarget)
            DisclosureGroup("Секунды") {
                Stepper(value: seconds, in: 0...59) {
                    Text(verbatim: String(format: "%02d", second)).monospacedDigit()
                }
            }
            if let repeated, let later = repeated.secondOccurrence {
                MonoWarning("Это время встречается дважды. Выберите смещение часового пояса.")
                Button { date = repeated.date } label: {
                    Text(verbatim: region.stamp(repeated.date, zone: zone.identifier, exact: true))
                }
                Button { date = later } label: {
                    Text(verbatim: region.stamp(later, zone: zone.identifier, exact: true))
                }
            }
        } header: {
            Text(title)
        }
    }
}

struct ShiftDraftSheet: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var actions = ShiftActions()
    @State private var draft: ShiftDraft
    @State private var confirmingExit = false
    private let initial: ShiftDraft
    private let onSaved: @MainActor (ShiftDraft) -> Void

    init(_ draft: ShiftDraft, onSaved: @escaping @MainActor (ShiftDraft) -> Void = { _ in }) {
        initial = draft
        _draft = State(initialValue: draft)
        self.onSaved = onSaved
    }

    private var dirty: Bool { draft != initial }

    private var changed: Bool {
        switch draft.mode {
        case .adjustStart, .correct: dirty
        case .rest(let original): original?.end == nil || dirty
        case .deadline:
            if case .working(_, let deadline) = draft.source?.phase {
                deadline != draft.end
            } else { false }
        default: true
        }
    }

    private var issue: LocalizedStringKey? {
        let now = Date.now
        if draft.start > now { return "Начало не может быть в будущем." }
        if draft.includesEnd {
            if draft.end <= draft.start { return "Окончание должно быть позже начала. Проверьте дату." }
            if draft.mode == .deadline || draft.mode == .start {
                if draft.end <= now { return "Выберите будущее окончание или завершите смену." }
            } else if draft.end > now { return "Фактическое окончание не может быть в будущем." }
        }
        do {
            _ = try draft.operation(now: now)
            return nil
        } catch RestError.overlap {
            return "Время пересекается с другим перерывом. Проверьте границы обоих перерывов."
        } catch RestError.outsideShift {
            return "Перерывы должны оставаться внутри смены. Сначала исправьте их границы."
        } catch {
            return trackingMessage(error)
        }
    }

    private var description: String {
        let start = region.stamp(draft.start, zone: draft.zone, exact: true)
        if draft.includesEnd {
            return start + " – " + region.stamp(draft.end, zone: draft.zone, exact: true)
        }
        return start
    }

    private var kind: BreakKind? {
        draft.source?.rest.policy.kinds.first { $0.id == draft.kind }
    }

    @ViewBuilder private var preview: some View {
        Section {
            if let issue {
                MonoNotice(.error, issue)
            } else {
                Text(verbatim: description)
                    .fixedSize(horizontal: false, vertical: true)
                if draft.includesEnd {
                    ShiftLine("Длительность", Text(verbatim: ShiftDisplay.duration(draft.end.timeIntervalSince(draft.start))))
                }
                if let kind {
                    Text(kind.paid ? LocalizedStringKey("Оплачиваемый") : LocalizedStringKey("Неоплачиваемый"))
                    if kind.countsTowardLimit {
                        Text("Входит в общий лимит")
                    }
                }
                if draft.mode == .deadline || (draft.mode == .start && draft.hasEnd) {
                    MonoNotice(.info, "Смена завершится автоматически в указанное время.")
                } else if draft.mode == .start {
                    MonoNotice(.info, "Завершите смену вручную или задайте время окончания позже.")
                } else if draft.mode == .finish && draft.source?.rest.sessions.last?.end == nil &&
                            draft.source?.rest.sessions.isEmpty == false {
                    MonoWarning("Время окончания перерыва нужно будет указать вручную. До этого итог рабочих часов не определён.")
                } else if draft.mode == .correct || draft.mode == .adjustStart {
                    MonoNotice(.info, "Изменится фактическое время этой смены. План сохранится.")
                }
            }
        } header: {
            Text("Проверка")
        }
    }

    @ViewBuilder private var form: some View {
        Section {
            if typeSize.isAccessibilitySize {
                Text(draft.mode.title).font(Mono.heading).accessibilityAddTraits(.isHeader)
            }
            if let profile = session.state.profiles.first(where: { $0.id == draft.policy.profile }) {
                let title = session.shiftTitle(profile: profile.id, shift: draft.source?.id) ?? profile.name
                MonoRow(title: Text(verbatim: title), symbol: profile.icon.rawValue,
                        detail: Text(verbatim: draft.zone))
            }
            if case .rest = draft.mode, let source = draft.source {
                Picker("Вид перерыва", selection: $draft.kind) {
                    ForEach(source.rest.policy.kinds) { item in
                        Text(verbatim: item.name).tag(Optional(item.id))
                    }
                }
                if let bounds = try? source.bounds(at: .now) {
                    ShiftLine("Начало смены", Text(verbatim: region.stamp(bounds.start, zone: source.zone, exact: true)))
                    if let end = bounds.end {
                        ShiftLine("Окончание смены", Text(verbatim: region.stamp(end, zone: source.zone, exact: true)))
                    }
                }
            }
            if draft.mode == .start {
                Toggle("Задать окончание", isOn: $draft.hasEnd)
                    .tint(session.state.preferences.accent.switchTint)
            }
        }
        if draft.mode.showsStart {
            ShiftDateField(title: "Начало", date: $draft.start)
        }
        if draft.includesEnd {
            ShiftDateField(title: "Окончание", date: $draft.end)
        }
        preview
    }

    var body: some View {
        NavigationStack {
            Form { form }
                .environment(\.timeZone, TimeZone(identifier: draft.zone) ?? .gmt)
                .navigationTitle(typeSize.isAccessibilitySize ? Text(verbatim: "") : Text(draft.mode.title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(role: .cancel) {
                            if dirty { confirmingExit = true } else { dismiss() }
                        } label: {
                            Label("Отмена", systemImage: "xmark")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }.accessibilityIdentifier("shift.editor.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: review) {
                            Label("Сохранить", systemImage: "checkmark")
                                .labelStyle(.iconOnly)
                                .frame(minWidth: 44, minHeight: 44)
                        }
                        .accessibilityIdentifier("shift.editor.save")
                        .disabled(!changed || issue != nil)
                    }
                }
                .modifier(MonoExitReview(presented: $confirmingExit, title: "Несохранённые изменения",
                                         canSave: changed && issue == nil && !actions.saving,
                                         save: review, discard: { dismiss() }))
        }
        .interactiveDismissDisabled(dirty || actions.saving)
        .modifier(ShiftFeedback(actions: actions))
    }

    private func review() {
        guard changed, issue == nil else { return }
        do {
            let operation = try draft.operation(now: .now)
            let display = [kind?.name, description, draft.zone].compactMap { $0 }.joined(separator: "\n")
            let captured = draft
            let closedWithRest = draft.mode == .finish && draft.source?.rest.sessions.isEmpty == false &&
                draft.source?.rest.sessions.last?.end == nil
            actions.request(operation, policy: draft.policy, in: session,
                            prompt: closedWithRest ? .finishWithOpenRest : .save, context: display) {
                dismiss()
                onSaved(captured)
            }
        } catch { actions.failure = trackingMessage(error) }
    }
}
