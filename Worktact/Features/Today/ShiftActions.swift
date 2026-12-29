import SwiftUI

enum ShiftPrompt {
    case save, finish, finishWithOpenRest, skip, deleteRest, conflict

    var title: LocalizedStringKey {
        switch self {
        case .save: "Применить изменения?"
        case .finish: "Завершить смену?"
        case .finishWithOpenRest: "Завершить смену с открытым перерывом?"
        case .skip: "Отметить смену пропущенной?"
        case .deleteRest: "Удалить перерыв?"
        case .conflict: "Время пересекается с другой сменой"
        }
    }

    var action: LocalizedStringKey {
        switch self {
        case .save: "Сохранить"
        case .finish, .finishWithOpenRest: "Завершить смену"
        case .skip: "Отметить пропуск"
        case .deleteRest: "Удалить перерыв"
        case .conflict: "Сохранить пересечение"
        }
    }

    var warning: String? {
        switch self {
        case .conflict: String(localized: "Обе записи останутся. Проверьте работу и время перед сохранением.")
        case .finishWithOpenRest: String(localized: "Время окончания перерыва нужно будет указать вручную. До этого итог рабочих часов не определён.")
        case .skip: String(localized: "Смена будет исключена из отработанного времени. План сохранится.")
        case .deleteRest: String(localized: "Итог времени будет пересчитан.")
        default: nil
        }
    }

    var destructive: Bool {
        switch self {
        case .deleteRest, .skip: true
        default: false
        }
    }
}

struct ShiftSubmission {
    let operation: TrackingOperation
    let policy: TrackingPolicy
    let revision: Int
    let owner: String?
    let context: String
    let onSuccess: @MainActor () -> Void
}

struct ShiftDecision {
    let prompt: ShiftPrompt
    let submission: ShiftSubmission

    var message: String {
        // Keep the target first. An open break changes how the total is
        // calculated, so explain the consequence before the long timestamps.
        let details: [String?] = prompt == .finishWithOpenRest
            ? [prompt.warning, submission.context] : [submission.context, prompt.warning]
        return ([submission.owner] + details).compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A dialog keeps the original profile, target and optimistic revisions, even
/// when a different shift becomes active between opening and confirmation.
@MainActor @Observable
final class ShiftActions {
    var decision: ShiftDecision?
    var failure: LocalizedStringKey?
    private(set) var saving = false

    func request(_ operation: TrackingOperation, policy: TrackingPolicy, in session: Session,
                 prompt: ShiftPrompt? = nil, context: String = "",
                 onSuccess: @escaping @MainActor () -> Void = {}) {
        guard !saving && decision == nil else { return }
        var name = session.state.profiles.first(where: { $0.id == policy.profile })?.name
        if case let .edit(target, _) = operation,
           let snapshot = session.tracking,
           let overview = try? snapshot.overview(profile: policy.profile, selectedID: target.id) {
            let names = Dictionary(uniqueKeysWithValues: session.state.active.map { ($0.id, $0.name) })
            name = overview.actionOwner(for: target.id, names: names) ?? name
        }
        let item = ShiftSubmission(operation: operation, policy: policy, revision: session.state.revision,
                                   owner: name, context: context, onSuccess: onSuccess)
        if let prompt {
            decision = ShiftDecision(prompt: prompt, submission: item)
        } else {
            submit(item, in: session, accepted: false)
        }
    }

    func confirm(_ value: ShiftDecision, in session: Session) {
        decision = nil
        submit(value.submission, in: session, accepted: value.prompt == .conflict)
    }

    private func submit(_ item: ShiftSubmission, in session: Session, accepted: Bool) {
        guard !saving else { return }
        guard item.revision == session.state.revision else {
            failure = trackingMessage(StoreFailure.stale)
            return
        }
        saving = true
        Task { @MainActor in
            defer { saving = false }
            do {
                try await session.submit(item.operation, policy: item.policy, acceptingConflicts: accepted)
                item.onSuccess()
            } catch TrackingIssue.conflict where !accepted {
                decision = ShiftDecision(prompt: .conflict, submission: item)
            } catch {
                failure = trackingMessage(error)
            }
        }
    }

    func finish(_ shift: ActualShift, policy: TrackingPolicy, in session: Session,
                onSuccess: @escaping @MainActor () -> Void = {}) {
        let end = Date.now
        guard let start = shift.phase.start, let span = WorkInterval(start: start, end: end) else {
            failure = trackingMessage(TrackingError.invalidWindow)
            return
        }
        let open = shift.rest.sessions.contains { $0.end == nil }
        request(.edit(ShiftTarget(shift), .endAt(end)), policy: policy, in: session,
                prompt: open ? .finishWithOpenRest : .finish,
                context: ShiftDisplay.interval(span, zone: shift.zone, exact: true, fractions: true) + "\n" + shift.zone
                    + "\n" + String(localized: "Время окончания зафиксировано при нажатии кнопки."),
                onSuccess: onSuccess)
    }
}

struct ShiftFeedback: ViewModifier {
    @Environment(Session.self) private var session
    @Bindable var actions: ShiftActions

    func body(content: Content) -> some View {
        content
            .disabled(actions.saving)
            // The compact popover may omit Cancel. Keep both choices in
            // the native alert, with the complete context in its message.
            .alert(actions.decision?.prompt.title ?? "Подтверждение",
                isPresented: Binding(get: { actions.decision != nil }, set: { if !$0 { actions.decision = nil } }),
                presenting: actions.decision) { value in
                    Button(value.prompt.action, role: value.prompt.destructive ? .destructive : nil) {
                        actions.confirm(value, in: session)
                    }.accessibilityIdentifier("shift.confirm")
                    Button("Отмена", role: .cancel) {}
                } message: { value in
                    Text(verbatim: value.message)
                }
            .alert("Ошибка", isPresented: Binding(
                get: { actions.failure != nil }, set: { if !$0 { actions.failure = nil } }
            ), presenting: actions.failure) { _ in
                Button("Закрыть", role: .cancel) {}
            } message: { issue in Text(issue) }
    }
}

extension ActualShift.Source {
    var shiftCaption: LocalizedStringKey {
        switch self {
        case .manual: "Внесено вручную"
        case .automatic: "Учтено автоматически по графику"
        case .confirmedHistory: "Подтверждено при заполнении истории"
        }
    }
}

struct ShiftLine: View {
    let title: LocalizedStringKey
    let value: Text

    init(_ title: LocalizedStringKey, _ value: Text) {
        self.title = title
        self.value = value
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: Mono.Space.row) {
                Text(title).foregroundStyle(Mono.muted).fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 0)
                value.fixedSize(horizontal: true, vertical: true)
            }
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text(title).foregroundStyle(Mono.muted)
                value.fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(Mono.detail)
        .accessibilityElement(children: .combine)
    }
}
