import SwiftUI

struct BuilderPreview: View {
    let projection: BuilderProjection

    var body: some View {
        let summary = projection.summary
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            Text("Плановое время").font(Mono.detail).foregroundStyle(Mono.muted)
                .accessibilityIdentifier("builder.preview.heading")
            BuilderHours(seconds: summary.seconds).font(Mono.display)
                .accessibilityIdentifier("builder.preview.hours")
            MonoValueLine("Начало смен в периоде") { Text(summary.starts, format: .number) }
            if summary.starts < summary.count {
                MonoValueLine("Переходящие смены") { Text(summary.count - summary.starts, format: .number) }
            }
        }
        BuilderWarnings(projection: projection)
        ForEach(projection.days) { day in
            if day.isSkipped {
                BuilderDateLabel(day: day.id)
                MonoWarning("Этой даты нет в рабочем часовом поясе.")
            } else if day.periods.isEmpty {
                header(day)
            } else {
                DisclosureGroup {
                    ForEach(day.periods) { period in
                        BuilderPeriodDetail(period: period, day: day,
                                            conflict: projection.conflicts.contains(period.id))
                    }
                } label: {
                    header(day)
                }
                .accessibilityIdentifier("builder.preview.day.\(day.id.day)")
            }
        }
    }

    private func header(_ day: PlanDay) -> some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            BuilderDateLabel(day: day.id).font(Mono.action)
            if day.periods.isEmpty {
                Text("Нет плановых смен").font(Mono.detail).foregroundStyle(Mono.muted)
            } else {
                ForEach(day.periods) { period in
                    HStack(alignment: .firstTextBaseline) {
                        BuilderBar(rgb: period.colorRGB)
                        Text(verbatim: period.title)
                        if day.continuationIDs.contains(period.id) {
                            Image(systemName: "arrow.turn.down.right").accessibilityLabel("Продолжение смены")
                        }
                        if projection.conflicts.contains(period.id) {
                            Image(systemName: "exclamationmark.triangle").accessibilityLabel("Пересечение")
                        }
                    }
                }
                BuilderHours(seconds: day.summary.seconds).font(Mono.detail)
            }
        }
        .frame(minHeight: Mono.minimumTarget)
        .accessibilityElement(children: .combine)
    }
}

private struct BuilderPeriodDetail: View {
    let period: PlannedPeriod
    let day: PlanDay
    let conflict: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            Text(verbatim: period.title).font(Mono.action)
            if day.continuationIDs.contains(period.id) {
                Label("Продолжение смены", systemImage: "arrow.turn.down.right")
            }
            if period.source != .rule {
                Label("Разовое изменение", systemImage: "calendar.badge.plus")
            }
            MonoValueLine("Начало") {
                RegionalDateText(period.span.start, format: .dateTime.day().month(.abbreviated).hour().minute(),
                                 time: .shortened)
            }
            MonoValueLine("Окончание") {
                RegionalDateText(period.span.end, format: .dateTime.day().month(.abbreviated).hour().minute(),
                                 time: .shortened)
            }
            MonoValueLine("Вся смена") { BuilderHours(seconds: period.span.seconds) }
            let clip = day.coverage.clipped(to: period.span)
            if clip.spans != [period.span] {
                MonoValueLine("В этот день") { BuilderHours(seconds: clip.seconds) }
            }
            if conflict { MonoWarning("Есть пересечение с другой сменой.") }
            if period.repeatedStart != nil || period.repeatedEnd != nil {
                MonoWarning("При повторе часа используется первое вхождение.")
            }
        }
        .font(Mono.detail)
    }
}

struct BuilderWarnings: View {
    let projection: BuilderProjection

    var body: some View {
        if !projection.conflicts.isEmpty {
            MonoWarning("Есть пересечения с планом или фактом. Проверены и другие активные профили.")
                .accessibilityIdentifier("builder.conflict")
            MonoValueLine("Затронуто плановых интервалов") {
                Text(projection.conflicts.count, format: .number)
            }
        }
        if !projection.proposal.unresolved.isEmpty {
            MonoWarning("Некоторые разовые изменения потеряют связь с графиком. Они сохранятся для проверки.")
        }
        if !projection.skipped.isEmpty {
            MonoWarning("При переводе часов часть смен пропущена. Проверьте время начала и окончания.")
            ForEach(skippedDates, id: \.self) { day in
                BuilderDateLabel(day: day)
            }
        }
        if !projection.repeated.isEmpty {
            MonoWarning("При повторе часа используется первое вхождение.")
        }
    }

    private var skippedDates: [LocalDay] {
        Set(projection.skipped.compactMap { key -> LocalDay? in
            if case let .rule(_, day, _, _) = key.origin { return day }
            return nil
        }).sorted()
    }
}

struct BuilderReviewRequest: Identifiable {
    let id = UUID()
    let projection: BuilderProjection
    let types: [ShiftTypeSnapshot]
    let empty: Bool
    let otherModeChanged: Bool
}

/// Each review sheet owns its acceptance. Dismissing it or changing the draft
/// cannot transfer that acceptance to another proposal.
struct BuilderReview: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    @Environment(Session.self) private var session
    let request: BuilderReviewRequest
    let source: EditorSource
    let profile: String
    let commit: @MainActor () async -> Void
    @Binding var saving: Bool
    @State private var conflictsAccepted = false
    @State private var unresolvedAccepted = false
    @State private var emptyAccepted = false
    @State private var otherAccepted = false
    @State private var skippedAccepted = false

    private var projection: BuilderProjection { request.projection }
    private var proposal: ScheduleProposal { projection.proposal }
    private var ready: Bool {
        (projection.conflicts.isEmpty || conflictsAccepted)
            && (proposal.unresolved.isEmpty || unresolvedAccepted)
            && (!request.empty || emptyAccepted)
            && (!request.otherModeChanged || otherAccepted)
            && (projection.skipped.isEmpty || skippedAccepted)
    }

    var body: some View {
        NavigationStack {
            Form {
                if size.isAccessibilitySize {
                    Text("Проверка графика").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                }
                Section {
                    Text(verbatim: profile).font(Mono.heading)
                    MonoValueLine("Часовой пояс", value: source.policy.zone)
                    MonoValueLine("Применить с") { BuilderDateLabel(day: projection.query.draft.effective) }
                    if let end = projection.untilExclusive {
                        MonoValueLine("До даты, не включая её") { BuilderDateLabel(day: end) }
                    } else {
                        Text("До следующего изменения графика")
                    }
                    if proposal.affectedSince != projection.query.draft.effective {
                        MonoValueLine("Планы изменятся с") { BuilderDateLabel(day: proposal.affectedSince) }
                    }
                    if let next = proposal.untilExclusive, next != projection.untilExclusive {
                        MonoValueLine("За пределами новой версии изменения возможны до") {
                            BuilderDateLabel(day: next)
                        }
                    }
                } footer: {
                    Text("Активная смена, история фактов и дополнительные смены сохранятся. Прошлые факты не создаются.")
                }
                Section {
                    span(proposal.previewRange)
                    if let additional = proposal.additionalRange { span(additional) }
                    MonoValueLine("Непрерывная проверка пересечений до",
                                   value: region.stamp(proposal.checkedUntil, zone: source.policy.zone))
                    MonoValueLine("Добавлено интервалов") { Text(proposal.added.count, format: .number) }
                    MonoValueLine("Заменено или убрано") { Text(proposal.replaced.count, format: .number) }
                    if proposal.interveningStartsAdded > 0 || proposal.interveningStartsRemoved > 0 {
                        MonoValueLine("Новых начал между периодами") {
                            Text(proposal.interveningStartsAdded, format: .number)
                        }
                        MonoValueLine("Убранных начал между периодами") {
                            Text(proposal.interveningStartsRemoved, format: .number)
                        }
                    }
                    if let conflict = proposal.firstInterveningConflict {
                        MonoWarning("Между периодами тоже есть пересечения.")
                        span(conflict)
                    }
                    if let conflict = proposal.outsideConflict {
                        MonoWarning("Пересечение за пределами предпросмотра")
                        Text(verbatim: region.interval(conflict, zone: source.policy.zone))
                    }
                    if !request.types.isEmpty {
                        DisclosureGroup("Новые и изменённые типы") {
                            ForEach(request.types, id: \.versionID) { type in
                                Text(verbatim: type.name)
                            }
                        }
                    }
                } header: {
                    Text("Изменения в проверенных периодах")
                } footer: {
                    Text("Считаются интервалы с учётом версии правила. У повторяющегося графика за пределами проверки могут быть другие пересечения.")
                }
                Section {
                    BuilderWarnings(projection: projection)
                    if !projection.conflicts.isEmpty {
                        Toggle("Сохранить с пересечениями", isOn: $conflictsAccepted)
                            .accessibilityIdentifier("builder.acceptConflicts")
                    }
                    if !proposal.unresolved.isEmpty {
                        ForEach(source.resolver.changes.filter { proposal.unresolved.contains($0.id) }) { change in
                            if case let .rule(_, day, _, _) = change.id.origin {
                                BuilderDateLabel(day: day)
                            }
                            Text(verbatim: change.reason)
                        }
                        Toggle("Сохранить без применения этих правок", isOn: $unresolvedAccepted)
                            .accessibilityIdentifier("builder.acceptUnresolved")
                    }
                    if !projection.skipped.isEmpty {
                        Toggle("Согласен с пропусками при переводе часов", isOn: $skippedAccepted)
                            .accessibilityIdentifier("builder.acceptSkipped")
                    }
                    if request.empty {
                        Toggle("Сохранить график без рабочих дней", isOn: $emptyAccepted)
                            .accessibilityIdentifier("builder.acceptEmpty")
                    }
                    if request.otherModeChanged {
                        Toggle("Отбросить дни из других режимов черновика", isOn: $otherAccepted)
                            .accessibilityIdentifier("builder.acceptOtherMode")
                    }
                }
                Section {
                    Button { Task { await commit() } } label: {
                        if saving { ProgressView() } else { Text("Применить график") }
                    }
                    .buttonStyle(MonoPrimaryStyle())
                    .disabled(!ready || saving || session.busy)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .accessibilityIdentifier("builder.confirm")
                }
            }
            .disabled(saving)
            .tint(session.state.preferences.accent.switchTint)
            .navigationTitle(size.isAccessibilitySize ? Text(verbatim: "") : Text("Проверка графика"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Назад") { dismiss() }.disabled(saving)
                        .accessibilityIdentifier("builder.review.back")
                }
            }
        }
        .interactiveDismissDisabled(saving)
    }

    private func span(_ range: WorkInterval) -> some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            RegionalDateText(range.start, format: .dateTime.day().month(.wide).year())
            MonoValueLine("До даты, не включая её") {
                RegionalDateText(range.end, format: .dateTime.day().month(.wide).year())
            }
        }
    }
}
