import SwiftUI
import UIKit

@MainActor
func workspaceDismissKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}

struct WorkspaceFilterSheet: View {
    @State private var draft: WorkspaceFilters
    @Environment(\.locale) private var locale
    let snapshot: WorkspaceSnapshot
    let original: WorkspaceFilters
    let now: Date
    let apply: @MainActor (WorkspaceFilters) -> LocalizedStringKey?

    init(
        snapshot: WorkspaceSnapshot, filters: WorkspaceFilters, now: Date,
        apply: @escaping @MainActor (WorkspaceFilters) -> LocalizedStringKey?
    ) {
        self.snapshot = snapshot
        original = filters
        _draft = State(initialValue: filters)
        self.now = now
        self.apply = apply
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
        MonoEditorSheet("Фильтры журнала", hasChanges: draft != original, isValid: valid,
                        keyboardDone: { workspaceDismissKeyboard() }) {
            guard (try? draft.query(in: snapshot, locale: locale)) != nil else { return WorkspaceProblem.invalid.message }
            return apply(draft)
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: snapshot.profileName) }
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
                    Picker("Смена", selection: $draft.shift) {
                        Text("Выберите смену").tag(nil as UUID?)
                        ForEach(snapshot.shifts) { row in Text(verbatim: row.title).tag(Optional(row.id)) }
                    }
                    if draft.shift == nil { MonoWarning("Выберите смену.") }
                }
                itemPicker(.category, selection: $draft.category, title: "Категория")
                Picker("Шаблон", selection: $draft.template) {
                    Text("Все шаблоны").tag(nil as UUID?)
                    ForEach(snapshot.forms) { template in
                        Text(verbatim: template.current.schema.title).tag(Optional(template.id))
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
            Button("Сбросить поиск и фильтры") { draft = WorkspaceFilters(today: now) }
        }
        .environment(\.timeZone, snapshot.zone)
        .environment(\.calendar, Calendar(identifier: .gregorian))
    }

    private func itemPicker(_ kind: JournalReference.Kind, selection: Binding<UUID?>, title: LocalizedStringKey) -> some View {
        Picker(title, selection: selection) {
            if kind == .category { Text("Все категории").tag(nil as UUID?) }
            else { Text("Выберите объект").tag(nil as UUID?) }
            ForEach(snapshot.catalog.filter { $0.kind == kind }) { row in
                if row.archived {
                    Label { Text(verbatim: row.detail.title) } icon: { Image(systemName: "archivebox") }
                        .tag(Optional(row.id))
                } else {
                    Text(verbatim: row.detail.title).tag(Optional(row.id))
                }
            }
        }
    }
}
