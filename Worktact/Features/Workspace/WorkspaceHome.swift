import SwiftUI

extension WorkspaceTemplateTitles {
    // Reserve picker actions in every bundled language. The code on a
    // saved template should stay the same after a language switch.
    private static let commands: Set<String> = {
        let keys = ["Все шаблоны", "Не указано", "Недоступно", "Цель напоминания недоступна."]
        var labels = keys
        for language in Bundle.main.localizations {
            guard let url = Bundle.main.url(forResource: language, withExtension: "lproj"),
                  let resources = Bundle(url: url) else { continue }
            labels += keys.map { resources.localizedString(forKey: $0, value: nil, table: nil) }
        }
        return Set(labels.map(WorkspaceTemplateTitles.normalized))
    }()

    func title(_ form: FormVersion) -> String {
        caption(.form(form.templateID), saved: form.schema.title, reserving: Self.commands) ?? form.schema.title
    }

    func title(_ list: ChecklistVersion) -> String {
        caption(.checklist(list.template), saved: list.schema.title, reserving: Self.commands) ?? list.schema.title
    }

    func title(of target: Target) -> String? {
        caption(target, reserving: Self.commands)
    }
}

/// Present in a NavigationStack. Keep the identity stable for a profile while editing.
struct WorkspaceHome: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: WorkspaceModel
    @State private var trial: WorkspaceSnapshot?
    private let gateway: any WorkspaceGateway
    private let snapshot: WorkspaceSnapshot
    private let attachments: WorkspaceAttachments?
    private let launch: WorkspaceLaunch
    @State private var document: JournalExportFile?
    private let showProfiles: Bool
    private let onClosed: @MainActor () -> Void

    init(
        snapshot: WorkspaceSnapshot, gateway: any WorkspaceGateway,
        attachments: WorkspaceAttachments? = nil, launch: WorkspaceLaunch = .journal,
        clock: any WorkClock = SystemWorkClock(),
        showProfiles: Bool = false, onClosed: @escaping @MainActor () -> Void = {}
    ) {
        _model = State(initialValue: WorkspaceModel(snapshot: snapshot, gateway: gateway, clock: clock))
        self.gateway = gateway
        self.snapshot = snapshot
        self.attachments = attachments
        self.launch = launch
        self.showProfiles = showProfiles
        self.onClosed = onClosed
    }

    var body: some View {
        @Bindable var binding = model
        List {
            Section {
                if showProfiles {
                    ProfileMenu()
                } else {
                    LabeledContent("Профиль") { Text(verbatim: profileLabels[model.snapshot.profile] ?? model.snapshot.profileName) }
                }
                Button {
                    model.newEntry(shift: model.snapshot.suggestedShift)
                } label: {
                    Label("Запись", systemImage: "plus")
                }
                .buttonStyle(MonoPrimaryStyle())
                .accessibilityIdentifier("workspace.new")
                if typeSize >= .xxLarge {
                    tabs(selection: $binding.section).pickerStyle(.menu)
                } else {
                    tabs(selection: $binding.section).pickerStyle(.segmented)
                }
            }
            switch model.section {
            case .journal:
                WorkspaceJournalSections(model: model)
            case .forms: WorkspaceFormSections(model: model)
            case .checklists: WorkspaceChecklistSections(model: model)
            }
        }
        // Keep the scrolling primary action out of the inline title's backdrop.
        .toolbarBackground(Mono.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationTitle("Работа")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(WorkspaceExport(model: model, owner: snapshot.profile, gateway: gateway,
                                  document: $document))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Собрать пробную форму", systemImage: "list.bullet.rectangle") { trial = model.snapshot }
                    .disabled(model.journalExport != nil)
                    .accessibilityIdentifier("preview.workspace")
            }
        }
        .sheet(isPresented: Binding(get: { trial != nil }, set: { if !$0 { trial = nil } })) {
            if let trial { FormTemplateSheet(profileName: profileLabels[trial.profile] ?? trial.profileName, zone: trial.zone) }
        }
        .scrollDismissesKeyboard(.interactively)
        .environment(\.timeZone, model.snapshot.zone)
        .onAppear { model.start(launch, locale: locale) }
        .task(id: model.section == .journal && model.profileActive ? model.pages.request : nil) {
            if model.section == .journal && model.profileActive { await model.load() }
        }
        .onChange(of: snapshot.generation) { _, _ in synchronize() }
        .onChange(of: snapshot.profile) { _, _ in synchronize() }
        .onChange(of: model.sheet?.id) { _, id in if id == nil { synchronize() } }
        .onChange(of: model.saving) { _, saving in if !saving { synchronize() } }
        .sheet(item: $binding.sheet, onDismiss: onClosed) { presentation in
            let owner = presentation.snapshot.profile
            let accessible = snapshot.profile == owner && attachments?.profile == owner && model.profileActive
            WorkspaceEditorHost(model: model, presentation: presentation, attachments: accessible ? attachments : nil)
        }
        .alert("Ошибка", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        ), presenting: model.notice) { _ in
            Button("Закрыть", role: .cancel) { model.notice = nil }
        } message: { problem in
            Text(problem.message)
        }
    }

    private func synchronize() {
        model.selecting(snapshot.profile)
        if model.profileActive {
            model.receive(snapshot)
        } else if model.sheet == nil && !model.saving {
            model = WorkspaceModel(snapshot: snapshot, gateway: gateway, clock: model.clock)
            model.start(.journal, locale: locale)
        }
    }

    private func tabs(selection: Binding<WorkspaceSection>) -> some View {
        Picker("Раздел работы", selection: selection) {
            Text("Журнал").tag(WorkspaceSection.journal)
            Text("Шаблоны").tag(WorkspaceSection.forms)
            Text("Чек-листы").tag(WorkspaceSection.checklists)
        }
        .accessibilityIdentifier("workspace.tabs")
    }
}

private struct WorkspaceEditorHost: View {
    @Environment(\.profileLabels) private var profileLabels
    let model: WorkspaceModel
    let presentation: WorkspaceSheet
    let attachments: WorkspaceAttachments?

    private var snapshot: WorkspaceSnapshot { presentation.snapshot }

    var body: some View {
        switch presentation.editor {
        case .record(let original, let shift, let form):
            WorkspaceRecordSheet(model: model, presentation: presentation, previous: original, shift: shift,
                                 initialForm: form, now: presentation.initial, attachments: attachments, save: commit)
        case .item(let kind, let previous):
            WorkspaceItemSheet(snapshot: snapshot, kind: kind, previous: previous,
                               attachments: attachments, save: commit)
        case .filters:
            WorkspaceFilterSheet(presentation: presentation, model: model)
        case .template(let original, let copy):
            let prior: FormTemplate? = copy ? nil : original
            let schema = copy ? original?.current.schema.duplicate(titled: "") : nil
            FormTemplateSheet(
                profileName: profileLabels[snapshot.profile] ?? snapshot.profileName, zone: snapshot.zone, base: prior?.current,
                draft: schema, photos: attachments?.forms
            ) { base, proposal in
                guard prior?.current == base else { return WorkspaceProblem.stale.message }
                do {
                    var template: FormTemplate
                    if let prior {
                        template = prior
                        try template.publish(proposal, basedOn: prior.current.id)
                    } else {
                        template = try FormTemplate(profileID: snapshot.profile, schema: proposal)
                    }
                    return await commit(.form(previous: prior, value: template))
                } catch { return WorkspaceProblem.explain(error).message }
            }
        case .checklist(let previous):
            WorkspaceChecklistSheet(snapshot: snapshot, previous: previous, now: presentation.initial, save: commit)
        case .run(let run, let creating):
            WorkspaceRunSheet(snapshot: snapshot, run: run, creating: creating, clock: model.clock, save: commit)
        case .reminder(let previous):
            WorkspaceReminderSheet(snapshot: snapshot, previous: previous, now: presentation.initial, save: commit)
        }
    }

    private func commit(_ change: WorkspaceChange) async -> LocalizedStringKey? {
        let attempt = MonoEditorAttempt.current
        if attempt?.retrying == true {
            let failure = await model.recheckAndSave(change, in: presentation)
            if failure == .stale {
                return "Сохранить не удалось. Запись или связанные данные изменились. Черновик остался открыт."
            }
            return failure?.message
        }
        let failure = await model.save(change, from: snapshot)
        if failure == .stale, let attempt, model.sheet === presentation,
           (try? presentation.reviewScope(for: change)) != nil {
            attempt.retryTitle = "Сверить и сохранить"
            return "Данные обновились. Сохранить правки, если запись и связанные данные не изменились?"
        }
        return failure?.message
    }
}

struct WorkspaceArchiveButton: View {
    let archived: Bool
    let change: WorkspaceChange
    let model: WorkspaceModel
    @State private var confirming = false
    @State private var base: WorkspaceSnapshot?
    @State private var pending: WorkspaceChange?

    private var title: LocalizedStringKey { archived ? "Вернуть из архива" : "В архив" }

    var body: some View {
        Button {
            pending = change
            base = model.snapshot
            confirming = true
        } label: {
            Label(title, systemImage: archived ? "arrow.uturn.backward" : "archivebox")
        }
        .buttonStyle(.borderless)
        .frame(minHeight: Mono.minimumTarget)
        .disabled(model.saving)
        .confirmationDialog(title, isPresented: $confirming, titleVisibility: .visible) {
            Button(title) {
                guard let pending, let base else { return }
                Task { @MainActor in model.notice = await model.save(pending, from: base) }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            if archived {
                Text("Шаблон снова станет доступен для новых записей и выполнений.")
            } else {
                Text("Шаблон исчезнет из списка активных. Прежние записи и выполнения сохранятся.")
            }
        }
    }
}

private struct WorkspaceFormSections: View {
    @Environment(\.locale) private var locale
    let model: WorkspaceModel
    @State private var archive = false

    var body: some View {
        let templates = model.snapshot.forms.filter { $0.archived == archive }
        Section {
            Button("Создать шаблон", systemImage: "plus") { model.open(.template(nil, copy: false)) }
                .accessibilityIdentifier("workspace.template.create")
            Toggle("Показать архив", isOn: $archive)
        }
        if templates.isEmpty {
            MonoEmpty("Шаблонов нет", symbol: "list.bullet.rectangle",
                      detail: "Для повторяющихся записей создайте собственную форму.")
        }
        ForEach(templates) { template in
            let name = model.snapshot.templateTitles.title(template.current)
            Section {
                if !archive {
                    Button {
                        model.newEntry(shift: model.snapshot.suggestedShift, form: template)
                    } label: {
                        MonoRow(title: Text(verbatim: name), symbol: "square.and.pencil",
                                detail: Text("Заполнить форму"))
                    }
                    .accessibilityIdentifier("workspace.template.fill")
                } else {
                    Text(verbatim: name).font(Mono.action)
                }
                LabeledContent("Версия формы") { Text(template.current.number, format: .number) }
                LabeledContent("Количество полей") { Text(template.current.schema.fields.count, format: .number) }
                DisclosureGroup {
                    if !archive {
                        Button("Изменить шаблон") { model.open(.template(template, copy: false)) }
                            .accessibilityIdentifier("workspace.template.edit")
                    }
                    Button("Создать копию") { model.open(.template(template, copy: true)) }
                    Button("Записи по шаблону") {
                        var filter = WorkspaceFilters(today: model.clock.now())
                        filter.template = template.id
                        model.apply(filter, locale: locale)
                    }
                    WorkspaceArchiveButton(archived: archive, change: archiveChange(template), model: model)
                } label: {
                    Text("Действия с шаблоном")
                        .accessibilityValue(Text(verbatim: name))
                        .accessibilityIdentifier("workspace.template.actions")
                }
            }
        }
    }

    private func archiveChange(_ template: FormTemplate) -> WorkspaceChange {
        var next = template
        next.setArchived(!template.archived)
        return .form(previous: template, value: next)
    }
}
