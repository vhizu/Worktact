import SwiftUI

struct WorkspaceJournalSections: View {
    @Environment(\.locale) private var locale
    @Environment(\.workspaceExportRead) private var exportRead
    @Bindable var model: WorkspaceModel
    @State private var showArchived = false
    @FocusState private var searching: Bool

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text("Поиск по журналу")
                    .font(Mono.detail)
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityHidden(true)
                HStack {
                    TextField("", text: $model.search)
                        .textFieldStyle(.roundedBorder)
                        .overlay { MonoFieldBorder() }
                        .frame(minHeight: Mono.minimumTarget)
                        .focused($searching)
                        .submitLabel(.search)
                        .onSubmit(submit)
                        .accessibilityLabel(Text("Поиск по журналу"))
                        .accessibilityIdentifier("workspace.search")
                    Button(action: submit) {
                        Label("Найти", systemImage: "magnifyingglass")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }
                    .buttonStyle(.borderless)
                }
            }
            Button("Фильтры и порядок", systemImage: "line.3.horizontal.decrease.circle") {
                if model.filters.text != model.search { submit() }
                searching = false
                model.open(.filters)
            }
            .accessibilityIdentifier("workspace.filters")
            if model.filters.active || !model.filters.text.isEmpty {
                Button("Сбросить поиск и фильтры") {
                    model.apply(WorkspaceFilters(today: model.clock.now()), locale: locale)
                }
            }
            if let request = model.preparingExport {
                MonoLoading(title: "Подготовка экспорта")
                Button("Отмена", role: .cancel) { model.cancelExport(.preparing(request)) }
            } else {
                Button("Экспортировать найденные записи", systemImage: "square.and.arrow.up") {
                    model.beginExport(exportRead())
                }
                .disabled(!model.canExportJournal(exportRead()) || model.journalExport != nil)
                .accessibilityIdentifier("workspace.export")
            }
            if !model.snapshot.archived { catalog }
        }
        rows
        if model.pages.hasPrevious || model.pages.page?.next != nil {
            Section {
                if model.pages.hasPrevious {
                    Button("Предыдущая страница", systemImage: "chevron.backward") { model.previous() }
                }
                if model.pages.page?.next != nil {
                    Button("Следующая страница", systemImage: "chevron.forward") { model.next() }
                        .accessibilityIdentifier("workspace.next")
                }
            }
        }
    }

    private var catalog: some View {
        let labels = JournalChoices(model.snapshot.catalog)
        return DisclosureGroup("Объекты и категории") {
            Button("Добавить объект", systemImage: "plus") { model.open(.item(.object, nil)) }
            Button("Добавить категорию", systemImage: "plus") { model.open(.item(.category, nil)) }
            Toggle("Показать архив", isOn: $showArchived)
            ForEach(model.snapshot.catalog.filter { $0.archived == showArchived }) { item in
                Menu {
                    Button("Открыть карточку") { model.open(.item(item.kind, item)) }
                    Button("Связанные записи") { model.showHistory(item, locale: locale) }
                } label: {
                    MonoRow(title: Text(verbatim: labels.title(item.reference)),
                            symbol: item.kind == .object ? "shippingbox" : "tag",
                            detail: item.kind == .object ? Text("Объект") : Text("Категория"))
                }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        if let failure = model.readFailure {
            Section {
                MonoNotice(.error, failure.message)
                Button("Повторить загрузку") { model.retry() }
            }
        } else if let page = model.pages.page {
            if page.records.isEmpty {
                if page.next != nil {
                    MonoNotice(.info, "На этой странице совпадений нет. Продолжите поиск на следующей.")
                } else {
                    MonoEmpty("Записей нет", symbol: "book.closed",
                              detail: model.snapshot.archived ? "В архиве нет записей по этому запросу."
                                  : "Добавьте запись или измените параметры поиска.")
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("workspace.journal.empty")
                }
            } else {
                let labels = JournalChoices(model.snapshot.catalog, records: page.records)
                ForEach(groups(page.records)) { group in
                    Section {
                        ForEach(group.records) { record in
                            Button {
                                model.open(.record(record, shift: nil, form: nil))
                            } label: {
                                WorkspaceJournalRow(record: record, labels: labels, titles: model.snapshot.templateTitles)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("workspace.journal.row.\(record.id)")
                        }
                    } header: {
                        RegionalDateText(group.date)
                    }
                }
            }
        } else {
            MonoLoading(title: "Загрузка журнала")
        }
    }

    private struct DayGroup: Identifiable {
        enum ID: Hashable { case civil(LocalDay), ungrouped(UUID) }
        let id: ID
        let date: Date
        var records: [JournalRecord]
    }

    private func groups(_ records: [JournalRecord]) -> [DayGroup] {
        var result = [DayGroup]()
        var index = [LocalDay: Int]()
        let clock = WorkCalendar(timeZone: model.snapshot.zone)
        for row in records {
            guard let day = clock.localDay(containing: row.draft.occurred) else {
                result.append(DayGroup(id: .ungrouped(row.id), date: row.draft.occurred, records: [row]))
                continue
            }
            if let position = index[day] {
                result[position].records.append(row)
            } else {
                index[day] = result.count
                result.append(DayGroup(id: .civil(day), date: row.draft.occurred, records: [row]))
            }
        }
        return result
    }

    private func submit() {
        searching = false
        model.submit(locale: locale)
    }

}

private struct WorkspaceJournalRow: View {
    @Environment(\.regionalDisplay) private var region
    let record: JournalRecord
    let labels: JournalChoices
    let titles: WorkspaceTemplateTitles
    @Environment(\.locale) private var locale

    private var heading: Text {
        let draft = record.draft
        if !draft.title.isEmpty { return Text(verbatim: draft.title) }
        if let form = draft.form { return Text(verbatim: titles.title(form.version)) }
        if draft.downtime != nil { return Text("Простой") }
        return Text("Заметка")
    }

    var body: some View {
        let draft = record.draft
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            HStack(alignment: .firstTextBaseline) {
                heading.font(Mono.action).lineLimit(draft.form == nil ? 2 : nil)
                Spacer()
                Text(draft.occurred, style: .time).font(Mono.detail).monospacedDigit()
            }
            if let form = draft.form, !draft.title.isEmpty, draft.title != titles.title(form.version) {
                Text(verbatim: titles.title(form.version)).font(Mono.detail)
            }
            if let category = draft.category { Text(verbatim: labels.title(category)).font(Mono.detail) }
            if let object = draft.object {
                if let linked = object.reference {
                    Label { Text(verbatim: labels.title(linked)) } icon: { Image(systemName: "shippingbox") }
                        .font(Mono.detail)
                        .accessibilityLabel(Text("Объект из справочника · \(labels.title(linked))"))
                } else {
                    Label { Text("Свободный ввод · \(object.title)") } icon: { Image(systemName: "pencil") }
                        .font(Mono.detail)
                }
            }
            if !draft.text.isEmpty {
                Text(verbatim: draft.text).lineLimit(2).font(Mono.detail).foregroundStyle(Mono.muted)
            }
            if let form = draft.form {
                let lines = WorkspaceFormPreview.lines(for: form, locale: locale,
                    yes: String(localized: "Да", locale: locale), no: String(localized: "Нет", locale: locale),
                    formats: region.choices)
                ForEach(lines) { line in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: line.label).font(Mono.detail).foregroundStyle(Mono.muted)
                        Text(verbatim: line.value).font(Mono.detail).lineLimit(line.freeText ? 2 : nil)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: line.label + " · " + line.value))
                }
            }
            if let downtime = draft.downtime {
                Label {
                    Text(Duration.seconds(downtime.seconds),
                         format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                } icon: { Image(systemName: "pause.circle") }
                .font(Mono.detail)
            }
            if !draft.attachmentIDs.isEmpty {
                Label("Есть вложения", systemImage: "paperclip").font(Mono.detail)
            }
        }
        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
