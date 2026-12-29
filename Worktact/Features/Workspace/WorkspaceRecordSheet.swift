import SwiftUI

struct WorkspaceRecordSheet: View {
    @Environment(\.profileLabels) private var profileLabels
    private struct Capture: Identifiable {
        let id = UUID()
        let source: FormEntrySource
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    let model: WorkspaceModel
    let presentation: WorkspaceSheet
    private var snapshot: WorkspaceSnapshot { presentation.snapshot }
    let attachments: WorkspaceAttachments?
    let save: WorkspaceSave
    @State private var initial: WorkspaceRecordDraft
    @State private var draft: WorkspaceRecordDraft
    @State private var selectedTemplate: FormTemplate?
    @State private var opened = false
    @State private var capture: Capture?
    @State private var entryPhotos = DraftPhotoSelections()
    @State private var transferPhotos = DraftPhotoSelections()
    @State private var transfer: WorkspaceFormTransfer?
    @State private var transferred = false
    @State private var transferFailure: LocalizedStringKey?
    @State private var picking = false
    @State private var deleting = false
    @State private var askDelete = false
    @State private var askRemoveForm = false
    @State private var acknowledged: JournalDraft?
    @State private var deleteFailure: LocalizedStringKey?

    init(
        model: WorkspaceModel, presentation: WorkspaceSheet, previous: JournalRecord?, shift: UUID?,
        initialForm: FormTemplate?, now: Date, attachments: WorkspaceAttachments?,
        save: @escaping WorkspaceSave
    ) {
        let initial = WorkspaceRecordDraft(previous: previous, zone: presentation.snapshot.zone, shift: shift, now: now)
        _initial = State(initialValue: initial)
        self.model = model
        self.presentation = presentation
        self.attachments = attachments
        self.save = save
        _draft = State(initialValue: initial)
        _selectedTemplate = State(initialValue: initialForm)
    }

    private var changed: Bool { draft != initial || selectedTemplate != nil }
    private var editing: Bool { draft.original != nil }
    private var title: LocalizedStringKey { editing ? "Запись журнала" : "Новая запись" }
    private var pendingForm: Bool { selectedTemplate != nil && draft.value.form == nil }
    private var valid: Bool { !pendingForm && (try? draft.change(in: snapshot)) != nil }
    private var confirmed: Bool { acknowledged != nil && (try? draft.proposed()) == acknowledged }

    var body: some View {
        MonoEditorSheet(title, hasChanges: changed,
                        isValid: valid && (!editing || confirmed) && !picking && !deleting,
                        keyboardDone: { workspaceDismissKeyboard() }, save: commit) {
            context
            Section {
                MonoField("Заголовок", text: $draft.value.title,
                          issue: draft.value.title.isEmpty || draft.value.title.isFormLabel ? nil : FormInputIssue.title.message,
                          inputID: "workspace.record.title")
                MonoField("Текст записи", text: $draft.value.text,
                          inputID: "workspace.record.text", lines: 3...12)
                if draft.value.text.utf8.contains(0) { MonoWarning("Проверьте текст записи.") }
                WorkspaceReferencePicker(snapshot: snapshot, kind: .category,
                                         original: draft.original?.draft.category, selection: $draft.value.category)
            }
            form
            object
            downtime
            WorkspaceAttachmentPicker(owner: .record(draft.id), adapter: attachments, files: $draft.value.files, picking: $picking)
            verification
        }
        .disabled(picking || deleting)
        .interactiveDismissDisabled(changed || picking || deleting)
        .sheet(item: $capture, onDismiss: finishEntryPhotos) { target in
            FormEntrySheet(profileName: profileLabels[snapshot.profile] ?? snapshot.profileName, zone: draft.zone, source: target.source,
                           sourceTitle: snapshot.templateTitles.title(target.source.version),
                           locale: locale, photos: attachments?.forms?.tracking(entryPhotos), save: acceptForm)
        }
        .sheet(item: $transfer, onDismiss: {
            let unused = transferPhotos.finish(keeping: [])
            attachments?.forms?.discard?(unused)
            if transferred { dismiss() }
        }) { review in
            WorkspaceTransferSheet(review: review, profileName: profileLabels[snapshot.profile] ?? snapshot.profileName,
                                   titles: snapshot.templateTitles, zone: draft.zone,
                                   photos: attachments?.forms?.tracking(transferPhotos)) { change in
                guard !changed, !deleting, !picking else { return WorkspaceProblem.stale.message }
                let failure = await save(change)
                transferred = failure == nil
                return failure
            }
        }
        .task {
            guard !opened, let selectedTemplate else { return }
            opened = true
            await Task.yield()
            if !Task.isCancelled { capture = Capture(source: .new(selectedTemplate.current)) }
        }
    }

    private var context: some View {
        Section {
            LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName).foregroundStyle(Mono.muted) }
            WorkspaceShiftPicker(presentation: presentation, selection: $draft.value.shift,
                                 filtering: false, original: draft.original?.draft.shift, recordModel: model)
            WorkspaceInstantControl(date: $draft.value.occurred, invalid: $draft.invalidDate,
                                    zone: draft.zone, context: "Запись")
        }
    }

    private var form: some View {
        Section("Форма") {
            if let entry = draft.value.form {
                Button {
                    capture = Capture(source: .editing(entry))
                } label: {
                    MonoRow(title: Text(verbatim: snapshot.templateTitles.title(entry.version)),
                            symbol: "list.bullet.rectangle", detail: Text("Открыть значения формы"))
                }
                    .accessibilityIdentifier("workspace.record.form")
                LabeledContent("Версия формы") { Text(entry.version.number, format: .number).foregroundStyle(Mono.muted) }
                if draft.original?.draft.form == nil {
                    Button("Убрать форму", role: .destructive) { askRemoveForm = true }
                } else if let previous = draft.original, !snapshot.archived,
                          let target = snapshot.forms.first(where: { $0.id == entry.version.templateID }),
                          !target.archived, target.current.number > entry.version.number {
                    Button("Перенести в новую версию", systemImage: "arrow.right.circle") {
                        guard !changed else { return }
                        do {
                            transferFailure = nil
                            transfer = try WorkspaceFormTransfer(previous: previous, target: target)
                        } catch { transferFailure = WorkspaceProblem.explain(error).message }
                    }
                    .accessibilityIdentifier("workspace.record.migrate")
                    .disabled(changed)
                    if changed {
                        Text("Перед переносом сохраните изменения записи или отмените их.").font(Mono.detail)
                    }
                    if let transferFailure { MonoNotice(.error, transferFailure) }
                }
            } else if let selectedTemplate {
                Button {
                    capture = Capture(source: .new(selectedTemplate.current))
                } label: {
                    MonoRow(title: Text(verbatim: snapshot.templateTitles.title(selectedTemplate.current)),
                            symbol: "square.and.pencil", detail: Text("Заполнить форму"))
                }
                Button("Продолжить без формы") { self.selectedTemplate = nil }
            } else if snapshot.forms.contains(where: { !$0.archived }) {
                Menu("Добавить форму", systemImage: "plus") {
                    ForEach(snapshot.forms.filter { !$0.archived }) { form in
                        Button {
                            opened = true
                            selectedTemplate = form
                            capture = Capture(source: .new(form.current))
                        } label: { Text(verbatim: snapshot.templateTitles.title(form.current)) }
                    }
                }
            } else {
                Text("Активных шаблонов нет. Можно сохранить обычную запись.").font(Mono.detail)
            }
            if draft.value.form != nil || pendingForm {
                MonoNotice(.info, "Значения формы входят в черновик. Для записи в журнал сохраните его целиком.")
            }
        }
        .confirmationDialog("Убрать форму и её значения?", isPresented: $askRemoveForm, titleVisibility: .visible) {
            Button("Убрать форму", role: .destructive) {
                draft.value.form = nil
                finishEntryPhotos()
                selectedTemplate = nil
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var object: some View {
        Section {
            Picker("Объект", selection: $draft.objectMode) {
                Text("Без объекта").tag(WorkspaceRecordDraft.ObjectMode.none)
                Text("Из справочника").tag(WorkspaceRecordDraft.ObjectMode.selected)
                Text("Свободный ввод").tag(WorkspaceRecordDraft.ObjectMode.free)
            }
            .accessibilityIdentifier("workspace.record.objectMode")
            if draft.objectMode == .selected {
                WorkspaceReferencePicker(snapshot: snapshot, kind: .object,
                                         original: draft.original?.draft.object?.reference, selection: $draft.object)
                if draft.object == nil {
                    MonoWarning("Выберите объект.")
                        .accessibilityIdentifier("workspace.record.missingObject")
                }
            } else if draft.objectMode == .free {
                MonoField("Название объекта", text: $draft.freeName,
                          issue: draft.freeName.isFormLabel ? nil : FormInputIssue.title.message)
            }
        }
    }

    private var downtime: some View {
        Section {
            Picker("Простой", selection: $draft.downtimeMode) {
                Text("Нет").tag(WorkspaceRecordDraft.DowntimeMode.none)
                Text("Начало и конец").tag(WorkspaceRecordDraft.DowntimeMode.end)
                Text("Начало и длительность").tag(WorkspaceRecordDraft.DowntimeMode.duration)
            }
            if draft.downtimeMode != .none {
                Text("Начало простоя").font(Mono.action)
                WorkspaceInstantControl(date: $draft.start, invalid: $draft.invalidStart,
                                        zone: draft.zone, context: "Начало простоя")
                if draft.downtimeMode == .end {
                    Text("Конец простоя").font(Mono.action)
                    WorkspaceInstantControl(date: $draft.end, invalid: $draft.invalidEnd,
                                            zone: draft.zone, context: "Конец простоя")
                    if draft.end <= draft.start { MonoWarning("Конец простоя должен быть позже начала.") }
                } else {
                    MonoField("Минуты или ЧЧ:ММ:СС", text: $draft.duration)
                        .keyboardType(.numbersAndPunctuation)
                    if ((try? DurationInput.parse(draft.duration)) ?? 0) <= 0 {
                        MonoWarning("Укажите положительную длительность.")
                    }
                }
            }
        }
    }

    private var verification: some View {
        Section {
            if changed && !valid && !pendingForm {
                switch draft.invalidSaveHint {
                case .objectField:
                    EmptyView()
                case .unchanged:
                    Text("Итоговые данные совпадают с сохранёнными.").font(Mono.detail)
                case .missingContent:
                    MonoWarning("Укажите заголовок, текст, форму, простой или фотографию.")
                        .accessibilityIdentifier("workspace.record.missingContent")
                case .reviewValues:
                    MonoWarning("Проверьте значения и связи записи.")
                }
            }
            if editing && valid {
                Toggle("Подтверждаю изменение записи", isOn: Binding(
                    get: { confirmed }, set: { acknowledged = $0 ? (try? draft.proposed()) : nil }
                ))
                MonoNotice(.info, "Прежняя версия останется в истории.")
            }
            if editing {
                Button("Удалить запись", role: .destructive) { askDelete = true }
                    .disabled(changed)
                if let deleteFailure { MonoNotice(.error, deleteFailure) }
            }
        }
        .confirmationDialog("Удалить запись из журнала?", isPresented: $askDelete, titleVisibility: .visible) {
            Button("Удалить запись", role: .destructive) { delete() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Запись исчезнет из журнала. Связанные справочники и прежние версии сохранятся.")
        }
    }

    private func finishEntryPhotos() {
        let unused = entryPhotos.finish(keeping: draft.value.attachmentIDs)
        attachments?.forms?.discard?(unused)
    }

    private func acceptForm(_ source: FormEntrySource, answers: [FormAnswer]) async -> LocalizedStringKey? {
        let before = draft
        do {
            let edited = try await before.applying(source, answers: answers, in: snapshot)
            try Task.checkCancellation()
            guard before == draft else { return WorkspaceProblem.stale.message }
            draft = edited
            selectedTemplate = nil
            return nil
        } catch { return WorkspaceProblem.explain(error).message }
    }

    private func commit() async -> LocalizedStringKey? {
        guard !pendingForm, !picking, !deleting, !editing || confirmed else { return WorkspaceProblem.invalid.message }
        do { return await save(try draft.change(in: snapshot)) }
        catch { return WorkspaceProblem.explain(error).message }
    }

    private func delete() {
        guard let previous = draft.original, !changed, !deleting else { return }
        deleting = true
        Task { @MainActor in
            deleteFailure = await save(.delete(previous))
            deleting = false
            if deleteFailure == nil { dismiss() }
        }
    }
}

private struct WorkspaceInstantControl: View {
    @Binding var date: Date
    @Binding var invalid: Bool
    let zone: TimeZone
    let context: LocalizedStringKey
    @State private var field = FormField(label: "◷", kind: .dateTime, required: true)

    var body: some View {
        FormTemporalControl(field: field, input: Binding(
            get: { WorkspaceInstant.input(date: date, zone: zone, invalid: invalid) },
            set: { input in
                guard let value = WorkspaceInstant.resolve(input, prior: date, zone: zone) else {
                    invalid = true
                    return
                }
                date = value
                invalid = false
            }
        ), zone: zone, context: Text(context))
        if invalid { MonoWarning(FormInputIssue.clock.message) }
    }
}

private struct WorkspaceReferencePicker: View {
    @Environment(\.locale) private var locale
    enum Choice: Hashable { case none, original, current(UUID) }
    let snapshot: WorkspaceSnapshot
    let kind: JournalReference.Kind
    let original: JournalReference?
    @Binding var selection: JournalReference?

    private var title: LocalizedStringKey { kind == .category ? "Категория" : "Карточка объекта" }

    var body: some View {
        let none = String(localized: "Не указано", locale: locale)
        let saved = original.map { String(localized: "В записи · \($0.caption)", locale: locale) }
        let labels = JournalChoices(snapshot.catalog, original: original, reserving: [none, saved].compactMap { $0 })
        Picker(title, selection: Binding(get: {
            guard let selection else { return Choice.none }
            return selection == original ? .original : .current(selection.id)
        }, set: { value in
            switch value {
            case .none: selection = nil
            case .original: selection = original
            case .current(let id):
                selection = snapshot.catalog.first { $0.id == id && $0.kind == kind && !$0.archived }?.reference
            }
        })) {
            Text(verbatim: none).tag(Choice.none)
            if let saved {
                Text(verbatim: saved).tag(Choice.original)
            }
            ForEach(snapshot.catalog.filter { $0.kind == kind && !$0.archived && $0.reference != original }) { item in
                Text(verbatim: labels.title(item.reference)).tag(Choice.current(item.id))
            }
        }
        .accessibilityIdentifier(kind == .category ? "workspace.record.category" : "workspace.record.object")
        if let selection { WorkspaceReferenceDetail(item: selection) }
    }
}
