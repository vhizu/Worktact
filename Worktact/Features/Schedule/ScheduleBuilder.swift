import SwiftUI

struct ScheduleBuilder: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var size
    let source: EditorSource
    let editing: PlanVersion?

    @State private var model: BuilderDraft
    @State private var prompt: BuilderPrompt?
    @State private var confirmingExit = false
    @State private var editor: BuilderTypeRequest?
    @State private var scope = BuilderQuery.Scope.fortnight
    @State private var focus: LocalDay?
    @State private var refresh = 0
    @State private var preview: BuilderProjection?
    @State private var previewFailure: LocalizedStringKey?
    @State private var review: BuilderReviewRequest?
    @State private var saving = false
    @State private var saved = false
    @State private var saveFailure: LocalizedStringKey?
    @State private var presentFailure = false

    init(source: EditorSource, editing: PlanVersion?) {
        self.source = source
        self.editing = editing
        _model = State(initialValue: BuilderDraft(source: source, editing: editing))
    }

    private var title: LocalizedStringKey { editing == nil ? "Новый график" : "Изменить график" }

    private var profile: String {
        profileLabels[source.policy.profile] ?? session.state.active.first { $0.id == source.policy.profile }?.name ?? ""
    }

    private var query: BuilderQuery {
        let selected = model.schedule.mode == .manual ? model.manualDay : nil
        return BuilderQuery(draft: model.schedule, futureID: editing?.id, scope: scope,
                            focus: scope == .fortnight ? nil : (focus ?? selected),
                            profiles: Set(session.state.active.map(\.id)), refresh: refresh)
    }

    private var issue: LocalizedStringKey? {
        if let latest = session.tracking?.policies[source.policy.profile],
           latest.revision != source.policy.revision || latest.zone != source.policy.zone {
            return "График или настройки работы изменились. Черновик остаётся на экране. Для сохранения откройте актуальную версию."
        }
        let effective = model.schedule.effective
        let others = source.resolver.versions.filter { $0.id != editing?.id }
        if let editing, editing.effective <= source.today { return "Изменять можно только будущую версию." }
        if let editing, !source.resolver.versions.contains(editing) {
            return "График или настройки работы изменились. Черновик остаётся на экране. Для сохранения откройте актуальную версию."
        }
        if !source.resolver.versions.isEmpty && effective <= source.today {
            return "Выберите будущую дату. Действующий график и история сохранятся."
        }
        if others.contains(where: { $0.effective == effective }) {
            return "На эту дату уже есть версия. Измените её или выберите другую дату."
        }
        guard let zone = TimeZone(identifier: source.policy.zone),
              (try? WorkCalendar(timeZone: zone).dayInterval(on: effective)) != nil
        else { return "Этой даты нет в рабочем часовом поясе." }
        if model.schedule.mode == .manual {
            let days = model.schedule.manual.keys
            if days.contains(where: { $0 < effective }) {
                return "В назначенных датах есть смены до начала графика. Уберите их или измените дату применения."
            }
            if let next = others.map(\.effective).filter({ $0 > effective }).min(),
               days.contains(where: { $0 >= next }) {
                return "Часть назначений попадёт в следующую версию. Проверьте назначенные даты."
            }
        }
        return nil
    }

    private var canReview: Bool {
        model.dirty && issue == nil && preview?.query == query && !saving && !saved && !session.busy
    }

    var body: some View {
        let requested = query
        NavigationStack {
            Form {
                context
                BuilderPattern(model: $model, editor: $editor, prompt: $prompt, source: source)
                previewSection
                Section {
                    Button("Проверить и сохранить", action: beginReview)
                        .buttonStyle(MonoPrimaryStyle())
                        .disabled(!canReview)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets())
                        .accessibilityIdentifier("builder.review")
                }
            }
            .disabled(saving || saved)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(size.isAccessibilitySize ? Text(verbatim: "") : Text(title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .cancel) {
                        if model.dirty { confirmingExit = true } else { dismiss() }
                    } label: {
                        Label("Отмена", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("builder.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: beginReview) {
                        Label("Проверить и сохранить", systemImage: "checkmark")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }
                    .disabled(!canReview)
                    .accessibilityIdentifier("builder.save")
                }
            }
        }
        .interactiveDismissDisabled(model.dirty || saving)
        .environment(\.timeZone, TimeZone(identifier: source.policy.zone) ?? .gmt)
        .task(id: requested) { await reload(requested) }
        .modifier(MonoExitReview(presented: $confirmingExit, title: "Несохранённые изменения",
                                 canSave: canReview, saveTitle: "Проверить и сохранить",
                                 save: beginReview, discard: { dismiss() }))
        .confirmationDialog(prompt?.title ?? "Подтвердить", isPresented: Binding(
            get: { prompt != nil }, set: { if !$0 { prompt = nil } }
        ), titleVisibility: .visible, presenting: prompt) { action in
            promptActions(action)
        }
        .sheet(item: $editor) { request in
            BuilderTypeEditor(request: request, sample: model.sampleDay, zone: source.policy.zone,
                              profile: profile) { snapshot in
                model.apply(snapshot, to: request.target)
            }
        }
        .sheet(item: $review, onDismiss: finishReview) { request in
            BuilderReview(request: request, source: source, profile: profile,
                          commit: { await submit(request) }, saving: $saving)
                .environment(\.timeZone, TimeZone(identifier: source.policy.zone) ?? .gmt)
        }
        .alert("График не сохранён", isPresented: $presentFailure, presenting: saveFailure) { _ in
            Button("Продолжить редактирование", role: .cancel) {}
        } message: { error in
            Text(error)
        }
    }

    @ViewBuilder private var context: some View {
        if size.isAccessibilitySize {
            Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
        }
        Section {
            MonoRow(title: Text(verbatim: profile), symbol: "briefcase",
                    detail: Text(verbatim: source.policy.zone))
            if size >= .xxLarge {
                modePicker.pickerStyle(.menu)
            } else {
                modePicker.pickerStyle(.segmented)
            }
            BuilderDateField(title: "Применить с", day: $model.schedule.effective)
                .accessibilityIdentifier("builder.effective")
                .onChange(of: model.schedule.effective) { previous, current in
                    if model.manualDay == previous && model.schedule.manual[previous] == nil {
                        model.manualDay = current
                    }
                }
            if model.schedule.mode == .cycle {
                BuilderDateField(title: "Первый день цикла", day: $model.schedule.anchor)
                    .accessibilityIdentifier("builder.anchor")
            }
            if let issue { MonoNotice(.error, issue) }
            if model.schedule.effective < source.today && source.resolver.versions.isEmpty {
                MonoNotice(.info, "Прошлые даты создают только план. Для учёта прошлых смен нужно отдельное подтверждение.")
            }
        } footer: {
            if model.schedule.mode == .cycle {
                Text("От первого дня отсчитывается цикл. График действует только с даты применения.")
            } else if model.schedule.mode == .week {
                Text("Выбранная неделя повторяется с даты применения.")
            }
        }
    }

    private var modePicker: some View {
        Picker("Режим графика", selection: $model.schedule.mode) {
            Text("Цикл").tag(ScheduleDraft.Mode.cycle)
            Text("Неделя").tag(ScheduleDraft.Mode.week)
            Text("Вручную").tag(ScheduleDraft.Mode.manual)
        }
        .frame(minHeight: Mono.minimumTarget)
        .accessibilityIdentifier("builder.mode")
    }

    private var previewSection: some View {
        Section {
            Picker("Период", selection: $scope) {
                Text("14 дней").tag(BuilderQuery.Scope.fortnight)
                Text("Месяц").tag(BuilderQuery.Scope.month)
                Text("День").tag(BuilderQuery.Scope.day)
            }
            .accessibilityIdentifier("builder.preview.scope")
            if scope != .fortnight {
                BuilderDateField(title: "Дата просмотра", day: Binding(
                    get: { query.focus ?? max(source.today, model.schedule.effective) }, set: { focus = $0 }
                ))
                .accessibilityIdentifier("builder.preview.date")
            }
            if let issue {
                MonoNotice(.error, issue)
            } else if let preview, preview.query == query {
                BuilderPreview(projection: preview)
            } else if let previewFailure {
                MonoNotice(.error, previewFailure)
                Button("Повторить", systemImage: "arrow.clockwise") { refresh += 1 }
                    .accessibilityIdentifier("builder.retry")
            } else {
                MonoLoading(title: "Проверяем график")
            }
        } header: {
            Text("Предпросмотр")
        } footer: {
            Text("Предпросмотр учитывает часовой пояс работы. Факты и уведомления не создаются.")
        }
    }

    @ViewBuilder private func promptActions(_ action: BuilderPrompt) -> some View {
        switch action {
        case .reset(let example):
            Button("Заменить дни", role: .destructive) { model.usePreset(example, source: source) }
            Button("Отмена", role: .cancel) {}
        case .removeDay:
            Button("Удалить день", role: .destructive) { model.removeDay() }
            Button("Отмена", role: .cancel) {}
        case .removeSlot(let id):
            Button("Убрать назначение", role: .destructive) { model.slots.removeAll { $0.id == id } }
            Button("Отмена", role: .cancel) {}
        case .rest:
            Button("Сделать выходным", role: .destructive) { model.slots = [] }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func reload(_ requested: BuilderQuery) async {
        guard query == requested else { return }
        preview = nil
        previewFailure = nil
        guard issue == nil else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            let value = try await BuilderProjection.load(requested, source: source, repository: session.tracker)
            try Task.checkCancellation()
            guard query == requested else { return }
            preview = value
        } catch {
            guard !Task.isCancelled, query == requested else { return }
            previewFailure = trackingMessage(error)
        }
    }

    private func beginReview() {
        guard canReview, let preview else { return }
        saveFailure = nil
        review = BuilderReviewRequest(projection: preview, types: model.savedTypes, empty: model.empty,
                                      otherModeChanged: model.otherModeChanged)
    }

    private func submit(_ request: BuilderReviewRequest) async {
        guard !saving, !saved, review?.id == request.id, !session.busy else { return }
        saving = true
        defer { saving = false }
        do {
            let input = request.projection.query
            guard input == query, request.types == model.savedTypes, issue == nil else {
                throw TrackingError.outdatedPreview
            }
            let current = try await BuilderProjection.load(input, source: source, repository: session.tracker)
            guard current == request.projection, input == query, issue == nil else {
                throw TrackingError.outdatedPreview
            }
            let accepted = !current.proposal.conflicts.isEmpty || !current.proposal.unresolved.isEmpty
            try await session.submit(.schedule(try input.edit(), types: request.types),
                                     policy: source.policy, acceptingConflicts: accepted)
            saved = true
        } catch TrackingError.outdatedPreview {
            saveFailure = "Предпросмотр изменился. Проверьте обновлённые данные перед сохранением."
        } catch {
            saveFailure = trackingMessage(error)
        }
        review = nil
    }

    private func finishReview() {
        if saved {
            dismiss()
        } else if saveFailure != nil {
            refresh += 1
            presentFailure = true
        }
    }
}
