import SwiftUI

struct WorkspaceJournalSections: View {
    @Environment(\.locale) private var locale
    @Bindable var model: WorkspaceModel
    let export: WorkspaceExport?
    @State private var exporting = false
    @State private var showArchived = false
    @FocusState private var searching: Bool

    var body: some View {
        Section {
            HStack {
                TextField("Поиск по журналу", text: $model.search)
                    .textFieldStyle(.roundedBorder)
                    .focused($searching)
                    .submitLabel(.search)
                    .onSubmit(submit)
                    .accessibilityIdentifier("workspace.search")
                Button(action: submit) {
                    Label("Найти", systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                        .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                }
                .buttonStyle(.borderless)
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
            if let export {
                if exporting { MonoLoading(title: "Подготовка экспорта") }
                else {
                    Button("Экспортировать найденные записи", systemImage: "square.and.arrow.up") {
                        exportCurrent(export)
                    }
                    .disabled(model.search != model.filters.text || model.pages.page == nil)
                }
            }
            catalog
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
        DisclosureGroup("Объекты и категории") {
            Button("Добавить объект", systemImage: "plus") { model.open(.item(.object, nil)) }
            Button("Добавить категорию", systemImage: "plus") { model.open(.item(.category, nil)) }
            Toggle("Показать архив", isOn: $showArchived)
            ForEach(model.snapshot.catalog.filter { $0.archived == showArchived }) { item in
                Menu {
                    Button("Открыть карточку") { model.open(.item(item.kind, item)) }
                    Button("Связанные записи") { model.showHistory(item, locale: locale) }
                } label: {
                    MonoRow(title: Text(verbatim: item.detail.title),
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
                              detail: "Добавьте запись или измените параметры поиска.")
                }
            } else {
                ForEach(groups(page.records)) { group in
                    Section {
                        ForEach(group.records) { record in
                            Button {
                                model.open(.record(record, shift: nil, form: nil))
                            } label: {
                                WorkspaceJournalRow(record: record)
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(group.date, style: .date)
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

    private func exportCurrent(_ callback: WorkspaceExport) {
        let request = model.pages
        exporting = true
        Task { @MainActor in
            defer { exporting = false }
            guard model.profileActive, callback.profile == request.query.profile,
                  model.snapshot.profile == callback.profile,
                  model.pages.request == request.request else { return }
            do { try await callback.prepare(request.query, request.generation) }
            catch is CancellationError { return }
            catch {
                if model.profileActive && model.pages.request == request.request {
                    model.notice = WorkspaceProblem.explain(error)
                }
            }
        }
    }
}

private struct WorkspaceJournalRow: View {
    let record: JournalRecord
    @Environment(\.locale) private var locale

    private var heading: Text {
        let draft = record.draft
        if !draft.title.isEmpty { return Text(verbatim: draft.title) }
        if let form = draft.form { return Text(verbatim: form.version.schema.title) }
        if draft.downtime != nil { return Text("Простой") }
        return Text("Заметка")
    }

    var body: some View {
        let draft = record.draft
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            HStack(alignment: .firstTextBaseline) {
                heading.font(Mono.action).lineLimit(2)
                Spacer()
                Text(draft.occurred, style: .time).font(Mono.detail).monospacedDigit()
            }
            if let category = draft.category { Text(verbatim: category.title).font(Mono.detail) }
            if let object = draft.object {
                Label { Text(verbatim: object.title) } icon: { Image(systemName: "shippingbox") }
                    .font(Mono.detail)
            }
            if !draft.text.isEmpty {
                Text(verbatim: draft.text).lineLimit(2).font(Mono.detail).foregroundStyle(Mono.muted)
            } else if let form = draft.form, let values = try? FormTable.searchValues(for: form, locale: locale),
                      !values.isEmpty {
                Text(verbatim: values.prefix(2).joined(separator: " · "))
                    .lineLimit(2).font(Mono.detail).foregroundStyle(Mono.muted)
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
