import SwiftUI
import UIKit

@MainActor
func workspaceDismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

struct WorkspaceFilterSheet: View {
    @Environment(\.profileLabels) private var profileLabels
    @State private var draft: WorkspaceFilters
    @State private var original: WorkspaceFilters.Baseline
    @Environment(\.locale) private var locale
    @Environment(\.workspaceHistory) private var history
    let presentation: WorkspaceSheet
    let model: WorkspaceModel
    private var snapshot: WorkspaceSnapshot { presentation.snapshot }

    init(presentation: WorkspaceSheet, model: WorkspaceModel) {
        self.presentation = presentation
        self.model = model
        _original = State(initialValue: WorkspaceFilters.Baseline(model.filters, in: presentation.snapshot))
        _draft = State(initialValue: model.filters)
    }

    private var validDates: Bool {
        guard draft.useDates else { return true }
        let clock = WorkCalendar(timeZone: snapshot.zone)
        guard let first = clock.localDay(containing: draft.first), let last = clock.localDay(containing: draft.last)
        else { return false }
        return first <= last
    }

    private var valid: Bool {
        validDates && (draft.objectMode != .free || draft.freeName.isFormLabel)
            && (draft.objectMode != .selected || draft.object != nil)
            && (draft.shiftMode != .linked || draft.shift != nil)
    }

    var body: some View {
        MonoEditorSheet("Фильтры журнала", hasChanges: original.hasChanges(draft, in: snapshot), isValid: valid,
                        keyboardDone: { workspaceDismissKeyboard() }) {
            let issue = await model.apply(draft, from: presentation, locale: locale) { profile, generation, id in
                guard let history else { throw JournalIssue.missingLink }
                return try await history.shiftChoice(profile, generation: generation, id: id)
            }
            if issue == .stale {
                return "Данные фильтра изменились. Снимите изменившиеся условия или сбросьте фильтры."
            }
            return issue?.message
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName) }
                MonoField("Поиск по журналу", text: $draft.text, inputID: "workspace.filter.text")
                Picker("Порядок", selection: $draft.oldestFirst) {
                    Text("Сначала новые").tag(false)
                    Text("Сначала старые").tag(true)
                }
                Toggle("За период", isOn: $draft.useDates)
                if draft.useDates {
                    DatePicker("Начало периода", selection: $draft.first, displayedComponents: .date)
                    DatePicker("Конец периода", selection: $draft.last, displayedComponents: .date)
                    if !validDates { MonoWarning("Конец периода раньше начала.") }
                    Text(verbatim: snapshot.zone.identifier).font(Mono.detail).foregroundStyle(Mono.muted)
                }
            }
            Section {
                Picker("Привязка к смене", selection: $draft.shiftMode) {
                    Text("Любая").tag(WorkspaceFilters.ShiftMode.all)
                    Text("Вне смены").tag(WorkspaceFilters.ShiftMode.outside)
                    Text("Выбранная смена").tag(WorkspaceFilters.ShiftMode.linked)
                }
                if draft.shiftMode == .linked {
                    WorkspaceShiftPicker(presentation: presentation, selection: $draft.shift, filtering: true,
                                         filterGeneration: model.snapshot.generation)
                        .disabled(!model.profileActive)
                    if draft.shift == nil { MonoWarning("Выберите смену.") }
                }
                itemPicker(.category, selection: $draft.category, title: "Категория")
                Picker("Шаблон", selection: $draft.template) {
                    Text("Все шаблоны").tag(nil as UUID?)
                    ForEach(snapshot.forms) { template in
                        Text(verbatim: snapshot.templateTitles.title(template.current)).tag(Optional(template.id))
                    }
                }
            }
            Section {
                Picker("Объект", selection: $draft.objectMode) {
                    Text("Любой").tag(WorkspaceFilters.ObjectMode.all)
                    Text("Без объекта").tag(WorkspaceFilters.ObjectMode.none)
                    Text("Из справочника").tag(WorkspaceFilters.ObjectMode.selected)
                    Text("Свободный ввод").tag(WorkspaceFilters.ObjectMode.free)
                }
                if draft.objectMode == .selected {
                    itemPicker(.object, selection: $draft.object, title: "Объект")
                    if draft.object == nil { MonoWarning("Выберите объект.") }
                }
                if draft.objectMode == .free {
                    MonoField("Точное название", text: $draft.freeName,
                              issue: draft.freeName.isFormLabel ? nil : FormInputIssue.title.message)
                }
            }
            Button("Сбросить поиск и фильтры") { draft = WorkspaceFilters(today: presentation.initial) }
        }
        .environment(\.timeZone, snapshot.zone)
        .environment(\.calendar, Calendar(identifier: .gregorian))
    }

    @ViewBuilder
    private func itemPicker(_ kind: JournalReference.Kind, selection: Binding<UUID?>, title: LocalizedStringKey) -> some View {
        let none = kind == .category ? String(localized: "Все категории", locale: locale)
            : String(localized: "Выберите объект", locale: locale)
        let labels = JournalChoices(snapshot.catalog, reserving: [none])
        Picker(title, selection: selection) {
            Text(verbatim: none).tag(nil as UUID?)
            ForEach(snapshot.catalog.filter { $0.kind == kind }) { row in
                if row.archived {
                    Label { Text(verbatim: labels.title(row.reference)) } icon: { Image(systemName: "archivebox") }
                        .tag(Optional(row.id))
                } else {
                    Text(verbatim: labels.title(row.reference)).tag(Optional(row.id))
                }
            }
        }
        if let id = selection.wrappedValue,
           let item = snapshot.catalog.first(where: { $0.id == id && $0.kind == kind }) {
            WorkspaceReferenceDetail(item: item.reference)
        }
    }
}
