import SwiftUI

/// Only the journal query state and export flow are shared with the active workspace.
struct ArchivedWorkspaceHome: View {
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var model: WorkspaceModel
    @State private var pending: UUID?
    @State private var document: JournalExportFile?
    @State private var showCatalog = false
    private let snapshot: WorkspaceSnapshot
    private let reader: ArchivedWorkspaceReader

    init(snapshot: WorkspaceSnapshot, storage: any WorkspaceStorage) {
        let reader = ArchivedWorkspaceReader(snapshot: snapshot, storage: storage)
        self.reader = reader
        self.snapshot = snapshot
        _model = State(initialValue: WorkspaceModel(snapshot: snapshot, gateway: reader, clock: SystemWorkClock()))
    }

    var body: some View {
        @Bindable var binding = model
        List {
            Section {
                LabeledContent("Профиль") { Text(verbatim: model.snapshot.profileName) }
                Label("Архивный профиль · только просмотр", systemImage: "archivebox")
                    .font(Mono.detail).foregroundStyle(Mono.muted)
                    .accessibilityIdentifier("workspace.archive.readOnly")
                if typeSize >= .xxLarge {
                    tabs(selection: $binding.section).pickerStyle(.menu)
                } else {
                    tabs(selection: $binding.section).pickerStyle(.segmented)
                }
                if model.section == .journal {
                    Button("Объекты и категории", systemImage: "shippingbox") { showCatalog = true }
                        .disabled(pending != nil)
                        .accessibilityIdentifier("workspace.archive.catalog")
                }
            }
            switch model.section {
            case .journal: WorkspaceJournalSections(model: model, pending: $pending)
            case .forms: ArchivedForms(model: model)
            case .checklists: ArchivedChecklists(model: model)
            }
        }
        .navigationTitle("Работа")
        .modifier(WorkspaceExport(model: model, owner: snapshot.profile, gateway: reader,
                                  pending: $pending, document: $document))
        .scrollDismissesKeyboard(.interactively)
        .onAppear { model.start(.journal, locale: locale) }
        .task(id: model.section == .journal ? model.pages.request : nil) {
            if model.section == .journal { await model.load() }
        }
        .onChange(of: snapshot.generation) { _, _ in
            model.receive(snapshot)
        }
        .sheet(isPresented: $showCatalog) {
            ArchivedCatalog(snapshot: model.snapshot, reader: reader) { item in
                model.showHistory(item, locale: locale)
                showCatalog = false
            }
        }
        .sheet(item: $binding.sheet) { presentation in
            if case .filters = presentation.editor {
                WorkspaceFilterSheet(snapshot: presentation.snapshot, filters: model.filters,
                                     now: presentation.initial) { filters in
                    guard model.snapshot.generation == presentation.snapshot.generation,
                          model.snapshot.profile == presentation.snapshot.profile
                    else { return WorkspaceProblem.stale.message }
                    model.apply(filters, locale: locale)
                    return nil
                }
            } else {
                NavigationStack {
                    detail(presentation)
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Закрыть") { model.sheet = nil }
                            }
                        }
                }
                .privacySensitive()
            }
        }
        .alert("Ошибка", isPresented: Binding(
            get: { model.notice != nil }, set: { if !$0 { model.notice = nil } }
        ), presenting: model.notice) { _ in
            Button("Закрыть", role: .cancel) { model.notice = nil }
        } message: { problem in
            Text(problem.message)
        }
        .environment(\.timeZone, model.snapshot.zone)
        .privacySensitive()
    }

    private func tabs(selection: Binding<WorkspaceSection>) -> some View {
        Picker("Раздел работы", selection: selection) {
            Text("Журнал").tag(WorkspaceSection.journal)
            Text("Шаблоны").tag(WorkspaceSection.forms)
            Text("Чек-листы").tag(WorkspaceSection.checklists)
        }
        .accessibilityIdentifier("workspace.tabs")
    }

    @ViewBuilder private func detail(_ presentation: WorkspaceSheet) -> some View {
        let source = presentation.snapshot
        switch presentation.editor {
        case .record(let record?, _, _):
            ArchivedRecord(record: record, snapshot: source, reader: reader)
        case .template(let template?, false):
            ArchivedFormTemplate(template: template, snapshot: source, reader: reader) {
                var filter = WorkspaceFilters(today: model.clock.now())
                filter.template = template.id
                model.apply(filter, locale: locale)
                model.sheet = nil
            }
        case .checklist(let template?):
            ArchivedChecklistTemplate(template: template, snapshot: source)
        case .run(let run, false):
            ArchivedRun(run: run, snapshot: source)
        default:
            MonoWarning("Не удалось загрузить рабочие записи.")
        }
    }
}

struct ArchivedTemplateLabel: View {
    let title: String
    let version: Int
    let archived: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(verbatim: title).font(Mono.action)
            LabeledContent("Версия") { Text(version, format: .number) }
                .font(Mono.detail).foregroundStyle(Mono.muted)
            if archived {
                Label("В архиве", systemImage: "archivebox").font(Mono.detail).foregroundStyle(Mono.muted)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// SwiftUI List gathers row IDs eagerly. Reveal already-loaded references in
/// slices so a long archive doesn't need every row ID for the initial layout.
struct ArchivedRows<Row: Identifiable, Content: View>: View {
    let rows: [Row]
    @ViewBuilder let content: @MainActor (Row) -> Content
    @State private var visible = 50

    var body: some View {
        ForEach(rows.prefix(visible)) { row in content(row) }
        if visible < rows.count {
            Button {
                visible += min(50, rows.count - visible)
            } label: {
                HStack {
                    Label("Показать ещё", systemImage: "chevron.down")
                    Spacer()
                    Text(verbatim: "\(visible) / \(rows.count)").font(Mono.detail).monospacedDigit()
                }
            }
            .frame(minHeight: Mono.minimumTarget)
        }
    }
}
