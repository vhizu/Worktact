import SwiftUI

struct ShiftDetails: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @State private var actions = ShiftActions()
    @State private var current: ActualShift
    @State private var draft: ShiftDraft?
    @State private var refreshing = false
    @State private var reloadFailed = false
    private let policy: TrackingPolicy

    init(shift: ActualShift, policy: TrackingPolicy) {
        _current = State(initialValue: shift)
        self.policy = policy
    }

    private var shift: ActualShift {
        if let live = session.tracking?.shifts.first(where: { $0.id == current.id }),
           live.profile == current.profile, live.revision >= current.revision {
            return live
        }
        return current
    }

    private var profile: WorkProfile? {
        session.state.profiles.first { $0.id == shift.profile }
    }

    private var editable: Bool {
        profile?.archived == false && policy.profile == shift.profile && !reloadFailed && !refreshing
    }

    @ViewBuilder private var summary: some View {
        Section {
            if let profile {
                let title = session.shiftTitle(profile: profile.id, shift: shift.id) ?? profile.name
                MonoRow(title: Text(verbatim: title), symbol: profile.icon.rawValue,
                        detail: Text(verbatim: shift.zone))
            }
            Text(shift.source.shiftCaption).font(Mono.detail)
            if shift.change == .adjustedEnd || shift.change == .adjustedStart || shift.change == .correction {
                Text("Время скорректировано вручную").font(Mono.detail)
            }
            if let plan = shift.planned {
                MonoRow(title: Text(verbatim: plan.title), symbol: "calendar",
                        detail: Text(verbatim: region.interval(plan.span, zone: shift.zone)))
            }
            switch shift.phase {
            case let .working(start, deadline):
                ShiftLine("Фактическое начало", Text(verbatim: region.stamp(start, zone: shift.zone, exact: true)))
                if let deadline {
                    ShiftLine("Ожидаемое окончание", Text(verbatim: region.stamp(deadline, zone: shift.zone, exact: true)))
                } else {
                    Text("Окончание не задано").foregroundStyle(Mono.muted)
                }
                MonoTicker(start: .now) { date in
                    totals(shift, at: date)
                }
            case .finished(let span):
                ShiftLine("Фактическое время", Text(verbatim: region.interval(span, zone: shift.zone, exact: true, fractions: true)))
                totals(shift, at: .now)
                Text("Длительность смены и перерывов показана в полных секундах. Для расчётов сохранено точное время.")
                    .font(.footnote).foregroundStyle(.secondary)
            case .skipped:
                Label("Пропущено", systemImage: "minus.circle")
            }
            if profile?.archived == true {
                MonoNotice(.info, "Восстановите профиль из архива для редактирования.")
            }
            if reloadFailed {
                MonoWarning("Изменения сохранены. Закройте и снова откройте смену для обновления.")
            }
        }
    }

    @ViewBuilder private func totals(_ entry: ActualShift, at now: Date) -> some View {
        if let meter = try? ShiftMeter(entry, now: now) {
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                ShiftLine("Длительность", Text(verbatim: ShiftDisplay.duration(meter.elapsed)))
                ShiftLine("Учтённые перерывы", Text(verbatim: ShiftDisplay.duration(meter.rest.allSeconds)))
                if let work = meter.displayedWorkSeconds {
                    ShiftLine("Чистое время работы", Text(verbatim: ShiftDisplay.duration(work)))
                } else {
                    MonoWarning("Уточните окончание перерыва для расчёта рабочих часов.")
                }
                if let remaining = meter.rest.remainingSeconds {
                    ShiftLine(remaining < 0 ? "Превышение лимита" : "Остаток отдыха",
                              Text(verbatim: ShiftDisplay.duration(abs(remaining), countdown: remaining > 0)))
                } else {
                    Text("Без общего лимита").font(Mono.detail)
                }
            }
        } else {
            MonoWarning("Проверьте системное время и обновите данные.")
        }
    }

    @ViewBuilder private var changes: some View {
        if editable && shift.phase != .skipped {
            Section {
                switch shift.phase {
                case .working(_, let deadline):
                    Button("Завершить смену", role: .destructive) {
                        actions.finish(shift, policy: policy, in: session, region: region) { reload(at: shift.phase.start) }
                    }.accessibilityIdentifier("shift.finish")
                    Button(deadline == nil ? LocalizedStringKey("Задать окончание") : LocalizedStringKey("Продлить или изменить окончание")) {
                        draft = ShiftDraft(.deadline, policy: policy, source: shift)
                    }.accessibilityIdentifier("shift.extend")
                    Button("Указать фактическое окончание") {
                        draft = ShiftDraft(.finish, policy: policy, source: shift)
                    }.accessibilityIdentifier("shift.endAt")
                    Button("Изменить начало") {
                        draft = ShiftDraft(.adjustStart, policy: policy, source: shift)
                    }.accessibilityIdentifier("shift.startAt")
                case .finished:
                    Button("Исправить время") {
                        draft = ShiftDraft(.correct, policy: policy, source: shift)
                    }.accessibilityIdentifier("shift.correct")
                case .skipped: EmptyView()
                }
                if let plan = shift.planned, shift.rest.sessions.isEmpty {
                    Button("Отметить пропуск", role: .destructive) {
                        let context = region.interval(plan.span, zone: shift.zone)
                        actions.request(.edit(ShiftTarget(shift), .skip), policy: policy, in: session,
                                        prompt: .skip, context: context) { dismiss() }
                    }.accessibilityIdentifier("shift.skip")
                }
            } header: { Text("Управление сменой") }
        }
    }

    @ViewBuilder private func rest(_ item: BreakSession) -> some View {
        let kind = shift.rest.policy.kinds.first { $0.id == item.kindID }
        let title = kind.map { Text(verbatim: $0.name) } ?? Text("Перерыв")
        Section {
            if let kind {
                ShiftLine("Оплата", kind.paid ? Text("Оплачиваемый") : Text("Неоплачиваемый"))
                if kind.countsTowardLimit { Text("Входит в общий лимит").font(Mono.detail) }
            }
            ShiftLine("Начало", Text(verbatim: region.stamp(item.start, zone: shift.zone, exact: true, fractions: true)))
            if let end = item.end {
                ShiftLine("Окончание", Text(verbatim: region.stamp(end, zone: shift.zone, exact: true, fractions: true)))
                ShiftLine("Длительность", Text(verbatim: ShiftDisplay.duration(end.timeIntervalSince(item.start))))
            } else if case .working = shift.phase {
                Text("Перерыв идёт")
                if editable {
                    Button("Закончить перерыв") {
                        actions.request(.edit(ShiftTarget(shift), .finishBreak(item.id)), policy: policy, in: session) {
                            reload(at: shift.phase.start)
                        }
                    }.accessibilityIdentifier("shift.break.end")
                }
            } else {
                MonoWarning("Перерыв не был завершён. Укажите фактическое окончание.")
            }
            if editable {
                Button(item.end == nil ? LocalizedStringKey("Указать окончание перерыва") : LocalizedStringKey("Изменить перерыв")) {
                    draft = ShiftDraft(.rest(item), policy: policy, source: shift)
                }.accessibilityIdentifier("shift.break.edit")
                Button("Удалить перерыв", role: .destructive) {
                    let context = [kind?.name, region.stamp(item.start, zone: shift.zone, exact: true)]
                        .compactMap { $0 }.joined(separator: "\n")
                    actions.request(.edit(ShiftTarget(shift), .deleteBreak(item.id)), policy: policy, in: session,
                                    prompt: .deleteRest, context: context) { reload(at: shift.phase.start) }
                }.accessibilityIdentifier("shift.break.delete")
            }
        } header: { title }
    }

    var body: some View {
        NavigationStack {
            List {
                summary
                changes
                if shift.phase != .skipped {
                    Section {
                        if shift.rest.sessions.isEmpty {
                            Text("Перерывов пока нет").foregroundStyle(Mono.muted)
                        }
                        if editable && !shift.rest.policy.kinds.isEmpty {
                            Button("Добавить перерыв") {
                                draft = ShiftDraft(.rest(nil), policy: policy, source: shift)
                            }.accessibilityIdentifier("shift.break.add")
                        }
                    } header: { Text("Перерывы") }
                    ForEach(shift.rest.sessions.reversed()) { item in rest(item) }
                }
            }
            .navigationTitle("Смена")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) { dismiss() } label: {
                        Label("Закрыть", systemImage: "xmark").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityIdentifier("shift.close")
                }
            }
            .sheet(item: $draft) { value in
                ShiftDraftSheet(value) { saved in
                    reload(at: saved.mode == .correct || saved.mode == .adjustStart ? saved.start : shift.phase.start)
                }
            }
        }
        .interactiveDismissDisabled(actions.saving)
        .modifier(ShiftFeedback(actions: actions))
    }

    /// A historical shift is not necessarily in the dashboard snapshot.
    /// Read a narrow page at the new start and keep its persisted revision.
    private func reload(at instant: Date?) {
        guard let instant, let range = WorkInterval(start: instant, end: instant.addingTimeInterval(1)) else {
            reloadFailed = true
            return
        }
        refreshing = true
        let id = current.id
        let profileID = current.profile
        Task { @MainActor in
            defer { refreshing = false }
            do {
                let page = try await session.tracker.page(for: [profileID], range: range)
                guard let item = page.shifts.first(where: { $0.id == id }) else { throw TrackingIssue.unknownTarget }
                current = item
            } catch {
                reloadFailed = true
            }
        }
    }
}
