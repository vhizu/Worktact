import SwiftUI

private struct ScheduleSheet: Identifiable {
    enum Route {
        case build(EditorSource, PlanVersion?)
        case cancel(EditorSource, PlanVersion, ScheduleProposal)
        case automatic(TrackingPolicy)
        case exception(TrackingPolicy, Date, PlannedPeriod?, PlanChange?)
        case details(ActualShift, TrackingPolicy)
    }
    let id = UUID()
    let route: Route
    init(_ route: Route) { self.route = route }
}

struct ScheduleHome: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize
    let profile: WorkProfile
    @State private var date = Date.now
    @State private var all = false
    @State private var list = false
    @State private var upcomingOnly = true
    @State private var slice: CalendarSlice?
    @State private var source: EditorSource?
    @State private var sheet: ScheduleSheet?
    @State private var error: LocalizedStringKey?
    @State private var query = ""
    @State private var working = false

    private struct Request: Equatable {
        let profile: UUID
        let revision: Int
        let range: WorkInterval?
        let all: Bool
    }

    private var request: Request {
        Request(profile: profile.id, revision: session.state.revision,
                range: try? CalendarSlice.month(of: date, in: profile.zone), all: all)
    }
    private var zone: TimeZone { TimeZone(identifier: profile.zone) ?? .gmt }
    private var day: LocalDay? { WorkCalendar(timeZone: zone).localDay(containing: date) }

    var body: some View {
        List {
            Section {
                ProfileMenu()
                Toggle("Все работы", isOn: $all).tint(session.state.preferences.accent.switchTint)
                if typeSize.isAccessibilitySize {
                    viewSelector.pickerStyle(.inline)
                } else {
                    viewSelector.pickerStyle(.segmented)
                }
                if list {
                    Toggle("Только предстоящие смены", isOn: $upcomingOnly)
                        .tint(session.state.preferences.accent.switchTint)
                    if upcomingOnly, let next = nearest {
                        Button {
                            query = ""
                            date = next.span.start
                        } label: {
                            MonoRow(title: Text("К ближайшей смене"), symbol: "calendar.badge.clock",
                                    detail: Text(verbatim: region.stamp(next.span.start, zone: next.zone)))
                        }
                    }
                }
            }
            if let error {
                Section {
                    MonoWarning(error)
                    Button("Повторить") { Task { await load(request) } }
                }
            } else if let slice, let source, slice.page.range == request.range, source.policy.profile == profile.id {
                Section {
                    navigation
                    if list { listPage(slice) }
                    else {
                        MonthGrid(slice: slice, date: $date)
                            .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 12, trailing: 8))
                            .listRowSeparator(.hidden, edges: .top)
                    }
                }
                if !list, let selected = slice.days.first(where: { $0.id == day }) {
                    detail(selected, slice: slice, policy: source.policy)
                }
                controls(source)
                summaries(slice)
            } else { ProgressView() }
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .navigationTitle("График")
        .environment(\.timeZone, zone)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    openBuilder(nil)
                } label: {
                    Label("Настроить график", systemImage: "calendar.badge.plus")
                }
                .disabled(source == nil || working)
                .accessibilityIdentifier("calendar.builder")
            }
        }
        .sheet(item: $sheet) { item in
            switch item.route {
            case .build(let data, let plan): ScheduleBuilder(source: data, editing: plan)
            case .cancel(let data, let plan, let proposal):
                CancelVersion(source: data, version: plan, proposal: proposal)
            case .automatic(let policy): AutoTracking(policy: policy)
            case let .exception(policy, date, row, previous):
                PlanExceptionEditor(policy: policy, day: date, original: row, previous: previous)
            case .details(let shift, let policy): ShiftDetails(shift: shift, policy: policy)
            }
        }
        .task(id: request) { await load(request) }
        .onChange(of: list && upcomingOnly) { _, show in
            if show, let range = request.range, range.end <= .now { date = nearest?.span.start ?? .now }
        }
    }

    private var viewSelector: some View {
        Picker("Представление", selection: $list) {
            Text("Месяц").tag(false)
            Text("Список").tag(true)
        }
    }

    private var nearest: PlannedPeriod? {
        guard let snapshot = session.tracking else { return nil }
        let linked = Set(snapshot.shifts.compactMap { $0.planned?.id })
        return snapshot.periods.filter {
            (all || $0.id.profile == profile.id) && $0.span.start >= snapshot.asOf && !linked.contains($0.id)
        }.min { $0.span.start < $1.span.start }
    }

    private func load(_ key: Request) async {
        error = nil
        do {
            guard let range = key.range else { throw PlanError.invalidRange }
            let ids = Set(session.state.active.map(\.id))
            let page = try await session.tracker.page(for: ids, range: range)
            let data = try await session.tracker.editor(for: key.profile)
            let shown: Set<UUID> = key.all ? ids : [key.profile]
            let result = try CalendarSlice(page: page, ids: shown, zone: data.policy.zone)
            guard !Task.isCancelled, key == request else { return }
            slice = result
            source = data
        } catch {
            if !Task.isCancelled, key == request { self.error = trackingMessage(error) }
        }
    }

    private var navigation: some View {
        HStack {
            Button { step(-1) } label: {
                Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("Предыдущий месяц")
                .disabled(list && upcomingOnly && (request.range?.start ?? .distantPast) <= .now)
            Spacer()
            Button { date = .now } label: {
                Text(date, format: .dateTime.month(.wide).year()).font(.headline)
                    .frame(minHeight: 44).multilineTextAlignment(.center)
            }.accessibilityHint("Вернуться к сегодняшнему дню")
            Spacer()
            Button { step(1) } label: {
                Image(systemName: "chevron.forward").frame(minWidth: 44, minHeight: 44)
            }.accessibilityLabel("Следующий месяц")
                .accessibilityIdentifier("calendar.next")
        }.buttonStyle(.plain)
    }

    private func step(_ count: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        if let next = calendar.date(byAdding: .month, value: count, to: date) { date = next }
    }

    @ViewBuilder private func listPage(_ slice: CalendarSlice) -> some View {
        TextField("Поиск по типу или профилю", text: $query)
        let now = session.tracking?.asOf ?? slice.page.asOf
        let rows = slice.starts(upcomingFrom: upcomingOnly ? now : nil).filter { row in
            query.isEmpty || row.title.localizedCaseInsensitiveContains(query)
                || owner(row.id.profile).localizedCaseInsensitiveContains(query)
        }
        if rows.isEmpty {
            Text("В этом месяце нет подходящих смен.").foregroundStyle(.secondary)
        }
        ForEach(rows) { row in
            Button {
                date = max(row.span.start, slice.page.range.start)
                list = false
            } label: { period(row, page: slice.page) }
        }
    }

    private func owner(_ id: UUID) -> String {
        profileLabels[id] ?? session.state.profiles.first { $0.id == id }?.name ?? ""
    }

    private func period(_ row: PlannedPeriod, page: TrackingPage) -> some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Label {
                Text(verbatim: row.title).font(.headline)
            } icon: {
                Image(systemName: "circle.fill").foregroundStyle(calendarTint(row.colorRGB))
            }
            Text(verbatim: owner(row.id.profile)).font(.subheadline)
            Text(verbatim: region.interval(row.span, zone: row.zone))
            Text(verbatim: row.zone + " · " + workDuration(row.span.seconds)).font(.footnote)
            if row.source != .rule { Text("Разовое изменение").font(.caption) }
            if page.conflicts.contains(row.id) { MonoWarning("Пересечение") }
            if let actual = page.linked(row.id) {
                if actual.phase == .skipped { Text("Пропуск") }
                else { Text("Есть факт") }
            } else { Text("План").foregroundStyle(.secondary) }
        }
        .frame(minHeight: 44, alignment: .leading)
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder private func detail(_ day: PlanDay, slice: CalendarSlice, policy: TrackingPolicy) -> some View {
        let edits = slice.changes(on: day)
        let facts = slice.facts(on: day)
        Section {
            if slice.isRestDay(day) { Label("Выходной", systemImage: "moon.zzz") }
            else if day.periods.isEmpty && edits.isEmpty { Text("Нет плана").foregroundStyle(.secondary) }
            Button("Добавить смену в план", systemImage: "plus") {
                sheet = ScheduleSheet(.exception(policy, day.bounds?.start ?? date, nil, nil))
            }.accessibilityIdentifier("calendar.extra")
            ForEach(day.periods) { row in
                if let rules = session.tracking?.policies[row.id.profile] {
                    let previous = edits.first { $0.id == row.id }
                    Button { sheet = ScheduleSheet(.exception(rules, row.span.start, row, previous)) } label: {
                        VStack(alignment: .leading) {
                            if day.continuationIDs.contains(row.id) { Text("Продолжение смены").font(.caption.bold()) }
                            period(row, page: slice.page)
                            Label("Изменить план", systemImage: "pencil").font(.subheadline)
                        }
                    }
                }
            }
            ForEach(edits.filter { edit in !day.periods.contains { $0.id == edit.id } }) { edit in
                if let rules = session.tracking?.policies[edit.id.profile] {
                    Button {
                        sheet = ScheduleSheet(.exception(rules, date, nil, edit))
                    } label: {
                        MonoRow(title: Text(verbatim: edit.reason), symbol: "calendar.badge.minus",
                                detail: Text(verbatim: owner(edit.id.profile)))
                    }
                }
            }
        } header: {
            RegionalDateText(date, format: .dateTime.weekday(.wide).day().month(.wide), weekday: true)
        }
        if !facts.isEmpty {
            Section("Факт") {
                ForEach(facts) { item in
                    if let rules = session.tracking?.policies[item.profile] {
                        Button { sheet = ScheduleSheet(.details(item,rules)) } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: owner(item.profile)).font(.headline)
                                Text(item.source.shiftCaption)
                                if item.phase == .skipped { Text("Пропуск") }
                                if let span = item.elapsed(at: slice.page.asOf) {
                                    Text(verbatim: region.interval(span, zone: item.zone))
                                }
                                if slice.page.factConflicts.contains(item.id) { MonoWarning("Пересечение") }
                            }.multilineTextAlignment(.leading)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func controls(_ source: EditorSource) -> some View {
        Section {
            Button("Настроить график", systemImage: "calendar.badge.plus") {
                openBuilder(nil)
            }.accessibilityIdentifier("calendar.create")
            Button { sheet = ScheduleSheet(.automatic(source.policy)) } label: {
                MonoRow(title: Text("Автоучёт"), symbol: "clock.arrow.circlepath",
                        detail: source.policy.consent == nil ? Text("Выключен") : Text("Включён"))
            }.accessibilityIdentifier("calendar.auto")
            ForEach(source.resolver.versions.filter { $0.effective > source.today }) { version in
                if let span = try? WorkCalendar(timeZone: zone).dayInterval(on: version.effective) {
                    Menu {
                        Button("Изменить версию") { openBuilder(version) }
                        Button("Отменить версию", role: .destructive) {
                            Task { await reviewCancellation(source, version) }
                        }
                    } label: {
                        MonoRow(title: Text("Будущая версия"), symbol: "calendar",
                                detail: region.numericDate(span.start, zone: zone).map { Text(verbatim: $0) }
                                    ?? Text(span.start, format: .dateTime.year().month().day()))
                    }
                    .disabled(working)
                }
            }
        } header: { Text(verbatim: profileLabels[profile.id] ?? profile.name) }
    }

    private func openBuilder(_ version: PlanVersion?) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            do {
                let fresh = try await session.tracker.editor(for: profile.id)
                if let version, !fresh.resolver.versions.contains(version) { throw StoreFailure.stale }
                sheet = ScheduleSheet(.build(fresh, version))
            } catch { session.failure = trackingMessage(error) }
        }
    }

    private func reviewCancellation(_ source: EditorSource, _ version: PlanVersion) async {
        working = true
        defer { working = false }
        do {
            let proposal = try await session.tracker.preview(.cancel(futureID: version.id), policy: source.policy)
            sheet = ScheduleSheet(.cancel(source, version, proposal))
        } catch { session.failure = trackingMessage(error) }
    }

    @ViewBuilder private func summaries(_ slice: CalendarSlice) -> some View {
        Section("За месяц") {
            if !slice.page.plan.warnings.isEmpty {
                MonoWarning("Есть особенности местного времени или изменения без исходной смены. Проверьте график.")
            }
            ForEach(session.state.active.filter { slice.ids.contains($0.id) }) { item in
                if let summary = try? slice.page.summary(profile: item.id, coverage: slice.coverage) {
                    VStack(alignment: .leading, spacing: Mono.Space.small) {
                        Text(verbatim: owner(item.id)).font(.headline)
                        MonoValueLine("Начало смен по плану", value: String(summary.plan.starts))
                        MonoValueLine("По плану", value: workDuration(summary.plan.seconds))
                        MonoValueLine("Отработано", value: summary.displayedWorkSeconds.map(workDuration) ?? "—")
                        if !summary.needsCorrection.isEmpty { MonoWarning("Уточните время перерывов") }
                    }
                    NavigationLink("Статистика за период") { WorkStatistics(profile: item) }
                        .accessibilityValue(Text(verbatim: owner(item.id)))
                } else { MonoWarning("Проверьте системное время и обновите данные.") }
            }
        }
    }
}

private struct CancelVersion: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    let source: EditorSource
    let version: PlanVersion
    let proposal: ScheduleProposal
    @State private var confirm = false
    @State private var accept = false

    private var needsReview: Bool { !proposal.unresolved.isEmpty || !proposal.conflicts.isEmpty }

    var body: some View {
        MonoEditorSheet("Отменить версию", hasChanges: confirm, isValid: confirm && (!needsReview || accept), save: save) {
            if let title = profileLabels[source.policy.profile]
                ?? session.state.profiles.first(where: { $0.id == source.policy.profile })?.name {
                MonoRow(title: Text(verbatim: title), symbol: "briefcase", detail: Text(verbatim: source.policy.zone))
            }
            RegionalDateText(proposal.previewRange.start, format: .dateTime.year().month().day())
                .environment(\.timeZone, TimeZone(identifier: source.policy.zone) ?? .gmt)
            MonoValueLine("Убрано из плана", value: String(proposal.replaced.count))
            MonoValueLine("Возвращено в план", value: String(proposal.added.count))
            MonoValueLine("Пересечения", value: String(proposal.conflicts.count))
            MonoValueLine("Непрерывная проверка пересечений до",
                           value: region.stamp(proposal.checkedUntil, zone: source.policy.zone))
            Text("У повторяющегося графика за пределами проверки могут быть другие пересечения.")
            if let conflict = proposal.outsideConflict {
                MonoWarning("Пересечение за пределами предпросмотра")
                Text(verbatim: region.interval(conflict, zone: source.policy.zone))
            }
            MonoValueLine("Изменения без исходной смены", value: String(proposal.unresolved.count))
            Text("Количество изменений плана показано за первые 14 дней. Фактические смены сохранятся.")
            if needsReview { Toggle("Сохранить с предупреждениями", isOn: $accept) }
            Toggle("Подтвердить отмену версии", isOn: $confirm)
        }
    }

    private func save() async -> LocalizedStringKey? {
        do {
            try await session.submit(.schedule(.cancel(futureID: version.id), types: []),
                                     policy: source.policy, acceptingConflicts: accept)
            return nil
        } catch { return trackingMessage(error) }
    }
}
