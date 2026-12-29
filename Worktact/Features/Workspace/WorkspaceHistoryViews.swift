import SwiftUI

extension EnvironmentValues {
    @Entry var workspaceHistory: (any WorkspaceHistory)? = nil
}

/// Retain just one decoded page and small seek positions. The identity of this
/// child changes with scope, never the identity of an open record or run sheet.
private struct WorkspaceHistoryRows<Item: Identifiable & Sendable, Content: View>: View {
    let profile: UUID
    let generation: Int
    let empty: LocalizedStringKey
    let owner: (Item) -> UUID
    var onStale: (() -> Void)? = nil
    let load: @MainActor (WorkspaceHistoryPosition?) async throws -> WorkspaceHistoryPage<Item>
    @ViewBuilder let content: @MainActor (Item, WorkspaceHistoryPage<Item>) -> Content
    @State private var page: WorkspaceHistoryPage<Item>?
    @State private var trail: [WorkspaceHistoryPosition] = []
    @State private var failedGeneration: Int?
    @State private var stale = false
    @State private var request = UUID()

    private struct Request: Hashable {
        let requestID: UUID
        let generation: Int
    }

    var body: some View {
        if !trail.isEmpty {
            Button("Предыдущая страница", systemImage: "chevron.backward") {
                trail.removeLast()
                restart()
            }
            .accessibilityIdentifier("workspace.history.previous")
        }
        if let page, page.profile == profile && page.generation == generation {
            if page.rows.isEmpty { Text(empty).foregroundStyle(Mono.muted) }
            ForEach(page.rows) { row in content(row, page) }
            if let next = page.next {
                Button("Следующая страница", systemImage: "chevron.forward") {
                    trail.append(next)
                    restart()
                }
                .accessibilityIdentifier("workspace.history.next")
            }
        } else if failedGeneration == generation {
            MonoWarning("Не удалось загрузить рабочие записи.")
            if stale, let onStale {
                Button("Сверить список смен", action: onStale)
            } else {
                Button("Повторить загрузку") { restart() }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget)
                .task(id: Request(requestID: request, generation: generation)) {
                    let requestID = request
                    do {
                        // Profile and group changes recreate this view. For a refresh of
                        // the same scope retain only the boundary, never the old page.
                        let position = trail.last.map {
                            WorkspaceHistoryPosition(profile: profile, generation: generation, boundary: $0.boundary)
                        }
                        let fetched = try await load(position)
                        try Task.checkCancellation()
                        guard requestID == request else { return }
                        guard fetched.profile == profile, fetched.generation == generation,
                              fetched.rows.allSatisfy({ owner($0) == profile }),
                              Set(fetched.rows.map(\.id)).count == fetched.rows.count
                        else { throw JournalIssue.stale }
                        if let next = fetched.next {
                            guard next.profile == profile, next.generation == generation, next != position
                            else { throw JournalIssue.stale }
                        }
                        page = fetched
                    } catch {
                        guard !Task.isCancelled, requestID == request else { return }
                        failedGeneration = generation
                        stale = WorkspaceProblem.explain(error) == .stale
                    }
                }
        }
    }

    private func restart() {
        request = UUID()
        failedGeneration = nil
        page = nil
    }
}

struct WorkspaceRunRows<Content: View>: View {
    @Environment(\.workspaceHistory) private var history
    let model: WorkspaceModel
    let group: WorkspaceRunGroup
    @ViewBuilder let content: @MainActor (ChecklistRun) -> Content

    private struct Scope: Hashable {
        let profile: UUID
        let group: WorkspaceRunGroup
    }

    var body: some View {
        let snapshot = model.snapshot
        WorkspaceHistoryRows<ChecklistRun, ContentRow>(
            profile: snapshot.profile, generation: snapshot.generation,
            empty: "Нет выполнений в выбранной группе.", owner: { $0.version.profile }, load: { cursor in
                if let history {
                    return try await history.runPage(snapshot.profile, generation: snapshot.generation,
                                                     group: group, after: cursor)
                }
                let rows = snapshot.runs.filter { group == .all || $0.completed == (group == .completed) }
                return WorkspaceHistoryPage(profile: snapshot.profile, generation: snapshot.generation,
                                            rows: rows, next: nil)
            }
        ) { run, page in
            ContentRow(model: model, run: run, page: page, label: content(run))
        }
        .id(Scope(profile: snapshot.profile, group: group))
    }

    private struct ContentRow: View {
        @Environment(\.workspaceHistory) private var history
        @State private var opening = false
        let model: WorkspaceModel
        let run: ChecklistRun
        let page: WorkspaceHistoryPage<ChecklistRun>
        let label: Content

        var body: some View {
            Button { opening = true } label: { label }
                .buttonStyle(.plain)
                .disabled(opening)
                .accessibilityIdentifier(model.snapshot.archived ? "workspace.archive.run" : "workspace.run.open")
                .task(id: opening) {
                    guard opening else { return }
                    defer { opening = false }
                    if let history {
                        await model.openRun(run, from: page) { owner, generation, id in
                            try await history.shiftChoice(owner, generation: generation, id: id)
                        }
                    } else {
                        model.openRun(run, from: page)
                    }
                }
        }
    }
}

/// Keep the compact menu for common choices. The complete list has multiline
/// labels so the end, zone and distinguishing reference remain visible on SE.
struct WorkspaceShiftPicker: View {
    @Environment(\.workspaceHistory) private var history
    let presentation: WorkspaceSheet
    @Binding var selection: UUID?
    let filtering: Bool
    var original: UUID?
    var filterGeneration: Int?
    var recordModel: WorkspaceModel?
    @State private var browsing = false
    @State private var retryID = UUID()

    private struct Lookup: Equatable {
        let selection: UUID?
        let generation: Int
        let attempt: UUID
    }

    private var snapshot: WorkspaceSnapshot { presentation.snapshot }
    private var generation: Int { filterGeneration ?? snapshot.generation }

    private var selectedTitle: Text {
        if let selection {
            guard let row = snapshot.shifts.first(where: { $0.id == selection }) else {
                return Text("Исходная смена")
            }
            return Text(verbatim: row.title)
        }
        return filtering ? Text("Выберите смену") : Text("Вне смены")
    }

    var body: some View {
        Menu {
            Picker("Смена", selection: $selection) {
                if filtering { Text("Выберите смену").tag(nil as UUID?) }
                else { Text("Вне смены").tag(nil as UUID?) }
                if let original, !snapshot.shifts.contains(where: { $0.id == original }) {
                    Text("Исходная смена").tag(Optional(original))
                }
                ForEach(snapshot.shifts.filter { filtering || !$0.skipped || $0.id == original }) { row in
                    Text(verbatim: row.title).tag(Optional(row.id))
                }
            }
            .pickerStyle(.inline)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Text("Смена").foregroundStyle(Mono.ink)
                    selectedTitle
                        .font(Mono.detail)
                        .foregroundStyle(Mono.muted)
                        .lineLimit(nil)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Mono.Space.tight)
                Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("Смена"))
        .accessibilityValue(selectedTitle)
        .accessibilityIdentifier(filtering ? "workspace.filters.shift" : "workspace.record.shift")
        if let history {
            let request = Lookup(selection: selection, generation: generation, attempt: retryID)
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                Button("Все смены", systemImage: "calendar") { browsing = true }
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityIdentifier("workspace.history.shifts")
                if let selection, presentation.unavailableChoice == selection {
                    if presentation.staleChoice && recordModel != nil {
                        MonoWarning("Список смен изменился. Откройте «Все смены» и выберите актуальную привязку.")
                    } else {
                        MonoWarning("Не удалось загрузить рабочие записи.")
                        Button("Повторить загрузку") { retryID = UUID() }
                            .frame(minHeight: Mono.minimumTarget)
                            .accessibilityIdentifier("workspace.history.retryShift")
                    }
                }
            }
            .buttonStyle(.borderless)
            .sheet(isPresented: $browsing) {
                WorkspaceShiftList(presentation: presentation, selection: $selection, filtering: filtering,
                                   generation: generation, history: history, model: recordModel)
            }
            .task(id: request) {
                await presentation.resolveChoice(request.selection, generation: request.generation) { owner, version, id in
                    try await history.shiftChoice(owner, generation: version, id: id)
                }
            }
        }
    }
}

private struct WorkspaceShiftList: View {
    @Environment(\.dismiss) private var dismiss
    let presentation: WorkspaceSheet
    @Binding var selection: UUID?
    let filtering: Bool
    let generation: Int
    let history: any WorkspaceHistory
    let model: WorkspaceModel?
    @State private var selectionError: WorkspaceProblem?
    @State private var pageID = UUID()
    @State private var refreshing = false
    @State private var retryReview = false
    @State private var review: WorkspaceShiftReview?
    @State private var conflict = false

    private var owner: UUID { presentation.snapshot.profile }
    private var version: Int { review?.generation ?? generation }

    var body: some View {
        NavigationStack {
            List {
                if refreshing {
                    ProgressView().task { await refresh() }
                } else if conflict {
                    MonoWarning("Запись или профиль изменились. Черновик сохранён на экране. Проверьте данные перед выходом.")
                } else {
                    if let review {
                        Text("Выберите смену заново. Остальные поля черновика не изменятся.")
                        if let linked = review.linked {
                            Section("Текущая привязка") { option(linked, page: nil) }
                        }
                    }
                    WorkspaceHistoryRows(profile: owner, generation: version,
                                         empty: review?.linked == nil ? "Смен нет." : "Других смен нет.",
                                         owner: { (row: WorkspaceShift) in row.profile },
                                         onStale: model == nil ? nil : { refreshing = true },
                                         load: { cursor in
                        if filtering {
                            return try await history.filterShiftPage(owner, generation: version, after: cursor)
                        }
                        return try await history.shiftPage(owner, generation: version, after: cursor)
                    }) { row, page in
                        if row.id != review?.linked?.id { option(row, page: page) }
                    }
                    .id(pageID)
                }
            }
            .alert(selectionError?.message ?? "Не удалось загрузить рабочие записи.",
                   isPresented: Binding(get: { selectionError != nil }, set: { if !$0 { selectionError = nil } })) {
                if model != nil && (retryReview || selectionError == .stale) {
                    Button("Сверить список смен") { refreshing = true }
                } else {
                    Button("Повторить загрузку") { pageID = UUID() }
                }
                Button("Отмена", role: .cancel) {}
            }
            .navigationTitle("Все смены")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
        }
        .privacySensitive()
    }

    private func refresh() async {
        defer { refreshing = false }
        guard let model else { return }
        let previous = selection
        retryReview = false
        do {
            let fresh = try await model.reviewShifts(in: presentation, selection: previous)
            guard !Task.isCancelled, previous == selection else { return }
            review = fresh
            pageID = UUID()
        } catch {
            guard !Task.isCancelled else { return }
            let problem = WorkspaceProblem.explain(error)
            if problem == .stale { conflict = true }
            else {
                retryReview = true
                selectionError = problem
            }
        }
    }

    private func option(_ row: WorkspaceShift, page: WorkspaceHistoryPage<WorkspaceShift>?) -> some View {
        let selected = review == nil && row.id == selection
        return Button {
            retryReview = false
            do {
                if let review, let model {
                    try model.acceptShift(row, page: page, review: review, in: presentation, selection: selection)
                } else {
                    try presentation.select(row, from: page)
                }
                selection = row.id
                dismiss()
            } catch { selectionError = WorkspaceProblem.explain(error) }
        } label: {
            HStack {
                Text(verbatim: row.title).fixedSize(horizontal: false, vertical: true)
                if selected { Image(systemName: "checkmark") }
            }
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: row.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(page == nil ? "workspace.history.linked" : "workspace.history.shift")
    }
}

struct WorkspaceShiftLabel: View {
    @Environment(\.workspaceHistory) private var history
    let snapshot: WorkspaceSnapshot
    let id: UUID
    @State private var loaded: WorkspaceShift?

    private struct Request: Hashable {
        let owner: UUID
        let generation: Int
        let id: UUID
    }

    var body: some View {
        Group {
            if let row = snapshot.shifts.first(where: { $0.id == id }) { Text(verbatim: row.title) }
            else if let loaded, loaded.profile == snapshot.profile, loaded.id == id { Text(verbatim: loaded.title) }
            else { Text("Исходная смена") }
        }
        .task(id: Request(owner: snapshot.profile, generation: snapshot.generation, id: id)) {
            loaded = nil
            guard let history, !snapshot.shifts.contains(where: { $0.id == id }) else { return }
            let row = try? await history.shiftChoice(snapshot.profile, generation: snapshot.generation, id: id)
            if !Task.isCancelled { loaded = row }
        }
    }
}
