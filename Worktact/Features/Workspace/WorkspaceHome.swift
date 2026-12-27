import SwiftUI

/// Present in a NavigationStack. Keep the identity stable for a profile while editing.
struct WorkspaceHome: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: WorkspaceModel
    @State private var trial: WorkspaceSnapshot?
    private let gateway: any WorkspaceGateway
    private let snapshot: WorkspaceSnapshot
    private let attachments: WorkspaceAttachments?
    private let launch: WorkspaceLaunch
    @State private var pending: UUID?
    @State private var document: JournalExportFile?
    private let chooseProfile: (@MainActor () -> Void)?

    init(
        snapshot: WorkspaceSnapshot, gateway: any WorkspaceGateway,
        attachments: WorkspaceAttachments? = nil, launch: WorkspaceLaunch = .journal,
        clock: any WorkClock = SystemWorkClock(),
        chooseProfile: (@MainActor () -> Void)? = nil
    ) {
        _model = State(initialValue: WorkspaceModel(snapshot: snapshot, gateway: gateway, clock: clock))
        self.gateway = gateway
        self.snapshot = snapshot
        self.attachments = attachments
        self.launch = launch
        self.chooseProfile = chooseProfile
    }

    var body: some View {
        @Bindable var binding = model
        List {
            Section {
                if let chooseProfile {
                    Button(action: chooseProfile) {
                        MonoRow(title: Text(verbatim: model.snapshot.profileName), symbol: "briefcase",
                                detail: Text("Выбрать профиль"))
                    }
                } else {
                    LabeledContent("Профиль") { Text(verbatim: model.snapshot.profileName) }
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
                WorkspaceJournalSections(model: model, pending: $pending)
            case .forms: WorkspaceFormSections(model: model)
            case .checklists: WorkspaceChecklistSections(model: model)
            }
        }
        .navigationTitle("Работа")
        .modifier(WorkspaceExport(model: model, owner: snapshot.profile, gateway: gateway,
                                  pending: $pending, document: $document))
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Собрать пробную форму", systemImage: "list.bullet.rectangle") { trial = model.snapshot }
                    .accessibilityIdentifier("preview.workspace")
            }
        }
        .sheet(isPresented: Binding(get: { trial != nil }, set: { if !$0 { trial = nil } })) {
            if let trial { FormTemplateSheet(profileName: trial.profileName, zone: trial.zone) }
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
        .sheet(item: $binding.sheet) { presentation in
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
    @Environment(\.locale) private var locale
    let model: WorkspaceModel
    let presentation: WorkspaceSheet
    let attachments: WorkspaceAttachments?

    private var snapshot: WorkspaceSnapshot { presentation.snapshot }

    var body: some View {
        switch presentation.editor {
        case .record(let original, let shift, let form):
            WorkspaceRecordSheet(snapshot: snapshot, previous: original, shift: shift,
                                 initialForm: form, now: presentation.initial, attachments: attachments, save: commit)
        case .item(let kind, let previous):
            WorkspaceItemSheet(snapshot: snapshot, kind: kind, previous: previous,
                               attachments: attachments, save: commit)
        case .filters:
            WorkspaceFilterSheet(snapshot: snapshot, filters: model.filters, now: presentation.initial) { filters in
                guard model.profileActive, model.snapshot.generation == snapshot.generation
                else { return WorkspaceProblem.stale.message }
                model.apply(filters, locale: locale)
                return nil
            }
        case .template(let original, let copy):
            let prior: FormTemplate? = copy ? nil : original
            let schema = copy ? original?.current.schema.duplicate(titled: "") : nil
            FormTemplateSheet(
                profileName: snapshot.profileName, zone: snapshot.zone, base: prior?.current,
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
        let failure = await model.save(change, from: snapshot)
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
            Section {
                if !archive {
                    Button {
                        model.newEntry(shift: model.snapshot.suggestedShift, form: template)
                    } label: {
                        MonoRow(title: Text(verbatim: template.current.schema.title), symbol: "square.and.pencil",
                                detail: Text("Заполнить форму"))
                    }
                    .accessibilityIdentifier("workspace.template.fill")
                } else {
                    Text(verbatim: template.current.schema.title).font(Mono.action)
                }
                LabeledContent("Версия формы") { Text(template.current.number, format: .number) }
                LabeledContent("Количество полей") { Text(template.current.schema.fields.count, format: .number) }
                DisclosureGroup("Действия с шаблоном") {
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
                }
                    .accessibilityIdentifier("workspace.template.actions")
            }
        }
    }

    private func archiveChange(_ template: FormTemplate) -> WorkspaceChange {
        var next = template
        next.setArchived(!template.archived)
        return .form(previous: template, value: next)
    }
}
