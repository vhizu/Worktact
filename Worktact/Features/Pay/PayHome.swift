import SwiftUI

struct PayHome: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    let profile: WorkProfile
    let generation: Int64
    let read: @Sendable (UUID, PayRequest) async throws -> PayPage
    let commit: @MainActor (PayEvent, PayRevision) async -> LocalizedStringKey?
    var showProfiles = true
    @State private var request = PayRequest()
    @State private var screen: PayScreen?
    @State private var exporting = false
    @State private var preparation = PayExportPreparation()
    @State private var loadedQuery: Query?
    @State private var loading = false
    @State private var failed = false
    @State private var modal: PayModal?
    @State private var retry = UUID()

    private struct Query: Equatable {
        let profile: WorkProfile
        let generation: Int64
        let store: UUID
        let request: PayRequest
        let retry: UUID
        let display: RegionalDisplay
    }

    private var query: Query {
        Query(profile: profile, generation: generation, store: session.storeIdentity,
              request: request, retry: retry, display: region)
    }

    private var exportRead: UUID? {
        guard session.loaded, !session.busy, generation == Int64(session.state.revision),
              loadedQuery == query, !loading, modal == nil, let screen,
              screen.page.revision.workRevision == generation,
              screen.value != nil, screen.page.profile == profile else { return nil }
        return screen.page.readID
    }

    @ViewBuilder private func export(_ page: PayPage) -> some View {
        if exportRead == page.readID {
            Menu {
                Button("Табель и заработок в CSV") { startExport(.csv, page: page) }
                Button("Табель и заработок в PDF") { startExport(.pdf, page: page) }
            } label: {
                Label("Экспорт за период", systemImage: "square.and.arrow.up")
                    .frame(minHeight: Mono.minimumTarget)
            }
            .accessibilityIdentifier("pay.export")
            .disabled(exporting || preparation.pending != nil)
        }
    }

    private func startExport(_ format: PayExportPreparation.Format, page: PayPage) {
        guard !exporting, exportRead == page.readID, preparation.pending == nil else { return }
        preparation.start(format, page: page)
    }

    var body: some View {
        let query = self.query
        List {
            if profile.archived {
                Section {
                    LabeledContent("Профиль") { Text(verbatim: profileLabels[profile.id] ?? profile.name) }
                    Text("Архивный профиль доступен для просмотра.")
                }
            } else if showProfiles {
                ProfileMenu()
            } else {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[profile.id] ?? profile.name) }
            }
            if let screen, screen.page.profile == profile {
                let page = screen.page
                if page.archiveHistoryIncomplete {
                    MonoWarning("Дата архивирования неизвестна. В этом периоде план и начисления за полный период могут быть неполными. Проверьте записи и выплаты.")
                }
                if page.window.calendar != nil { controls(page) }
                if let diagnosis = screen.diagnosis {
                    conflictDetails(screen, diagnosis: diagnosis)
                }
                if let value = screen.value {
                    PayOverview(value: value, asOf: page.now)
                    NavigationLink {
                        PayStatistics(page: page).id(page.readID)
                    } label: {
                        Label("Статистика заработка", systemImage: "chart.bar")
                    }.disabled(loading)
                    PayComponents(screen: screen) { modal = PayModal(screen, .factors($0)) }
                        .disabled(loading)
                } else if page.window.bucket != nil {
                    Section {
                        if !page.work.pendingBreaks.isEmpty {
                            MonoWarning("Уточните окончание перерыва в истории смен, чтобы рассчитать заработок.")
                            NavigationLink("История смен") { WorkHistory(profile: profile) }
                        } else if screen.diagnosis == nil {
                            MonoWarning("Расчёт недоступен. Проверьте часы, пересечения доплат и точность сумм.")
                        }
                    }
                } else {
                    if !profile.archived { onboarding(screen) }
                }
                if !profile.archived {
                    actions(screen)
                    PayFutureList(versions: page.book.timeline.active.filter { $0.effective > page.now },
                                  edit: { modal = PayModal(screen, .editFuture($0)) },
                                  withdraw: { modal = PayModal(screen, .withdrawFuture($0)) })
                        .disabled(loading)
                } else if screen.value != nil {
                    Section { export(page) }
                }
                PayHistory(page: page).id(page.readID)
                PayScheduleHistory(page: page)
            } else if failed {
                Section {
                    MonoWarning("Не удалось открыть период. Выберите актуальные условия и повторите попытку.")
                    Button("Повторить загрузку") { retry = UUID() }
                        .accessibilityIdentifier("pay.period.retry")
                    Button("Вернуться к текущему периоду") { request = PayRequest(); retry = UUID() }
                }
            } else {
                ProgressView()
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .navigationTitle("Заработок")
        .overlay(alignment: .top) {
            if loading && screen != nil { ProgressView().padding().background(.regularMaterial, in: Capsule()) }
        }
        .modifier(PayExport(page: screen?.page, currentRead: { exportRead },
                            preparation: $preparation, exporting: $exporting))
        .task(id: query) { await load(query) }
        .refreshable { retry = UUID() }
        .sheet(item: $modal) { item in
            PayPresentation(item: item, read: read, refresh: {
                modal = nil
                retry = UUID()
            }) { event, revision in
                let page = item.screen.page
                guard !Task.isCancelled, modal?.id == item.id, page.profile == profile, !profile.archived,
                      revision.profile == profile.id, revision.profileRevision == profile.revision,
                      revision.lastEvent == page.revision.lastEvent, event.profile == profile.id
                else { return PayEntryCopy.conflict }
                if let reason = await commit(event, revision) { return reason }
                switch event.entry {
                case .calendar(let calendar, _):
                    // A schedule revision keeps the period the user was viewing.
                    request = PayRequest(calendar: calendar.id, day: event.id == calendar.id ? nil : request.day,
                                         currency: request.currency)
                case .change(let change):
                    request.currency = change.replacement?.rules.currency.code
                default: break
                }
                retry = UUID()
                return nil
            }
        }
        .onChange(of: profile.id) {
            request = PayRequest()
            screen = nil
        }
    }

    private func load(_ query: Query) async {
        failed = false
        loadedQuery = nil
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let page = try await read(query.profile.id, query.request)
            let next = try await PayScreen.prepare(page, region: query.display)
            guard !Task.isCancelled else { return }
            guard page.profile == query.profile, page.revision.workRevision == query.generation,
                  session.storeIdentity == query.store, Int64(session.state.revision) == query.generation
            else { throw PayBook.Issue.stale }
            screen = next
            loadedQuery = query
        } catch {
            guard !Task.isCancelled else { return }
            screen = nil
            failed = true
        }
    }

    @ViewBuilder private func controls(_ page: PayPage) -> some View {
        let window = page.window
        if let period = window.period, let calendar = window.calendar {
            Section {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    ViewThatFits(in: .horizontal) {
                        HStack {
                            PayDateText(day: period.first)
                            Text(verbatim: "–")
                            PayDateText(day: period.last)
                        }.fixedSize()
                        VStack(alignment: .leading) {
                            PayDateText(day: period.first)
                            PayDateText(day: period.last)
                        }
                    }.font(Mono.action)
                    Text(verbatim: calendar.zone).font(Mono.detail).foregroundStyle(Mono.muted)
                }.accessibilityElement(children: .combine)
                if window.earlier != nil || window.later != nil {
                    HStack {
                        step(window.earlier, symbol: "chevron.left", title: "Предыдущий период")
                        Spacer()
                        Button("Сегодня") { request.day = nil }.frame(minHeight: Mono.minimumTarget)
                        Spacer()
                        step(window.later, symbol: "chevron.right", title: "Следующий период")
                    }.buttonStyle(.borderless)
                    PayDayField(title: "Период на дату", day: Binding(
                        get: { request.day ?? period.first }, set: { request.day = $0 }
                    ), zone: calendar.zone)
                }
                if page.book.calendars.count > 1 {
                    Picker("Версия периода", selection: Binding(get: { calendar.id }, set: {
                        request.calendar = $0
                        request.day = nil
                    })) {
                        ForEach(Array(page.book.calendars.enumerated()), id: \.element.id) { index, value in
                            Text(verbatim: "№ \(index + 1) · " + value.zone).tag(value.id)
                        }
                    }.pickerStyle(.navigationLink)
                }
                if let currency = window.currency, window.currencies.count > 1 {
                    Picker("Валюта", selection: Binding(get: { currency.code }, set: { request.currency = $0 })) {
                        ForEach(window.currencies, id: \.self) { code in Text(verbatim: code).tag(code) }
                    }
                }
                if let due = window.due {
                    ForEach(due, id: \.rule) { payment in
                        if let rule = calendar.payments.first(where: { $0.id == payment.rule }) {
                            PayReviewLine(verbatim: rule.label) { PayDateText(day: payment.due) }
                        }
                    }
                } else {
                    MonoWarning("Проверьте даты выплат и время напоминаний в этом периоде.")
                }
            }.disabled(loading)
        }
    }

    private func step(_ day: LocalDay?, symbol: String, title: LocalizedStringKey) -> some View {
        Button { request.day = day } label: {
            Image(systemName: symbol).frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                .contentShape(Rectangle())
        }.disabled(day == nil).accessibilityLabel(Text(title))
    }

    @ViewBuilder private func conflictDetails(_ screen: PayScreen, diagnosis: PayProjection) -> some View {
        Section("Проверьте правила оплаты") {
            ForEach(Array(diagnosis.conflicts.enumerated()), id: \.offset) { _, conflict in
                PayOverlapNotice(conflict: conflict)
            }
            if screen.value == nil {
                PayAmountRow("Выплачено за период", diagnosis.actual.settlement.paid)
            }
            if !profile.archived {
                let affected = Set(diagnosis.conflicts.map(\.version))
                let parts = diagnosis.combined?.components ?? diagnosis.actual.components
                ForEach(parts.filter { affected.contains($0.version.id) }, id: \.version.id) { part in
                    if let zone = TimeZone(identifier: part.version.zone) {
                        PayReviewLine("Начало действия") { PayEventText(instant: part.version.effective, zone: zone) }
                    }
                    if !PayCheckField.fields(part.version.rules).isEmpty {
                        Button("Проверить данные версии", systemImage: "pencil") {
                            modal = PayModal(screen, .factors(part))
                        }
                        .accessibilityIdentifier("pay.conflict.inputs")
                    }
                }
                Text("Проверьте надбавки и удержания. Исправьте прошлые правила или измените будущую версию.")
                    .font(Mono.detail)
            }
        }
        .disabled(loading)
    }

    private func onboarding(_ screen: PayScreen) -> some View {
        Section {
            if screen.page.window.calendar == nil {
                Button { modal = PayModal(screen, .period) } label: {
                    MonoRow(title: Text("Выберите расчётный период"), symbol: "calendar",
                            detail: Text("Укажите границы периода и даты выплат."))
                }
                .accessibilityIdentifier("pay.period")
            } else {
                Button { modal = PayModal(screen, .rules) } label: {
                    MonoRow(title: Text("Настройте оплату"), symbol: "function",
                            detail: Text("Выберите валюту и способ расчёта."))
                }
                .accessibilityIdentifier("pay.rules")
            }
        }.disabled(loading)
    }

    @ViewBuilder private func actions(_ screen: PayScreen) -> some View {
        let page = screen.page
        Section {
            if page.window.bucket != nil {
                action("Записать выплату", "checkmark.circle", "pay.receipt", screen, .receipt)
                action("Внести корректировку", "plusminus", "pay.adjustment", screen, .adjustment)
            }
            // The recommended first step already has a full-width button.
            if page.window.calendar == nil || page.window.bucket != nil {
                action("Правила оплаты", "slider.horizontal.3", "pay.rules", screen, .rules)
            }
            if page.window.calendar != nil {
                action("Расчётный период", "calendar", "pay.period", screen, .period)
                action("Исправление прошлых правил", "clock.arrow.circlepath", "pay.history.edit", screen, .correction)
            }
            export(page)
            LabeledContent("Событий в истории профиля") {
                Text(page.book.decisionCount, format: .number).monospacedDigit()
            }
            .accessibilityIdentifier("pay.history.count")
        }.disabled(loading)
        Section {
            action("Проверить расчёт", "function", "preview.earnings", screen, .trial)
        } footer: {
            Text("Пробный режим. Данные не сохраняются.")
        }
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ identifier: String,
                        _ screen: PayScreen, _ route: PayModal.Route) -> some View {
        Button { modal = PayModal(screen, route) } label: {
            Label(title, systemImage: symbol).frame(minHeight: Mono.minimumTarget)
        }.accessibilityIdentifier(identifier)
    }
}

struct PayScreen: Sendable {
    let page: PayPage
    let value: PayProjection?
    let options: [PayPeriodOption]?
    let diagnosis: PayProjection?

    @concurrent static func prepare(_ page: PayPage, region: RegionalDisplay = .init()) async throws -> PayScreen {
        let value: PayProjection? = page.window.bucket == nil ? nil : (try? page.projection())
        let diagnosis: PayProjection?
        if let value, value.forecastIssue == nil, !value.conflicts.isEmpty {
            diagnosis = value
        } else if page.window.bucket != nil, value == nil || value?.forecastIssue != nil,
           let check = try? page.projection(diagnoseOverlaps: true), !check.conflicts.isEmpty {
            diagnosis = check
        } else { diagnosis = nil }
        let options = try? page.window.postingOptions(book: page.book, locale: region.locale, formats: region.choices)
        try Task.checkCancellation()
        return PayScreen(page: page, value: value, options: options, diagnosis: diagnosis)
    }
}

private struct PayModal: Identifiable {
    enum Route {
        case trial, rules, period, receipt, adjustment, correction
        case editFuture(PayTimeline.Version), withdrawFuture(PayTimeline.Version)
        case factors(PayProjection.Component)
    }
    let id = UUID()
    let screen: PayScreen
    let route: Route

    init(_ screen: PayScreen, _ route: Route) {
        self.screen = screen
        self.route = route
    }
}

typealias PayEditorSave = @MainActor (PayEvent, PayRevision) async -> LocalizedStringKey?

private struct PayPresentation: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    let item: PayModal
    let read: PayCorrectionRead
    let refresh: @MainActor () -> Void
    let save: PayEditorSave
    @Environment(\.dismiss) private var dismiss
    @State private var posting: PayScreen?
    @State private var failed = false
    @State private var stale = false

    var body: some View {
        switch item.route {
        case .receipt, .adjustment:
            if let posting { editor(posting) }
            else if failed { unavailable(retryable: !stale) }
            else {
                VStack {
                    ProgressView()
                    Button("Закрыть", role: .cancel) { dismiss() }
                        .frame(minHeight: Mono.minimumTarget)
                }.task {
                    let original = item.screen.page
                    let query = PayRequest(calendar: original.window.calendar?.id, day: original.window.period?.first,
                                           currency: original.window.currency?.code, inventory: .destinations)
                    do {
                        let result = try await read(original.profile.id, query)
                        guard result.profile == original.profile, result.revision == original.revision, result.now >= original.now,
                              result.window.period == original.window.period, result.book.sameSource(as: original.book)
                        else {
                            try Task.checkCancellation()
                            stale = true
                            failed = true
                            return
                        }
                        let ready = try await PayScreen.prepare(result, region: region)
                        try Task.checkCancellation()
                        guard ready.options?.isEmpty == false else { failed = true; return }
                        posting = ready
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }
        default: editor(item.screen)
        }
    }

    private func unavailable(retryable: Bool = false) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                MonoWarning("Не удалось открыть период. Выберите актуальные условия и повторите попытку.")
                if retryable {
                    Button("Повторить") { failed = false }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                        .accessibilityIdentifier("pay.open.retry")
                }
                Button("Обновить") { refresh() }
                    .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                    .accessibilityIdentifier("pay.open.refresh")
                Button("Закрыть", role: .cancel) { dismiss() }
                    .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                    .accessibilityIdentifier("pay.open.close")
            }.padding()
        }
    }

    private func saveIndependent(_ event: PayEvent, from page: PayPage) async -> LocalizedStringKey? {
        let attempt = MonoEditorAttempt.current
        do {
            let revision = try await PayEditorRetry(original: page)
                .independentRevision(for: event, confirmed: attempt?.retrying == true, read: read)
            try Task.checkCancellation()
            return await save(event, revision)
        } catch PayEditorRetry.Issue.confirm {
            attempt?.retryTitle = "Сверить и сохранить"
            return "Данные обновились. Сохранить черновик, если профиль, период и история оплаты не изменились?"
        } catch PayEditorRetry.Issue.stale {
            return PayEntryCopy.conflict
        } catch {
            return "Не удалось сохранить расчёт. Проверьте данные и повторите попытку."
        }
    }

    @ViewBuilder private func editor(_ screen: PayScreen) -> some View {
        let page = screen.page
        let profile = page.profile
        let profileTitle = profileLabels[profile.id] ?? profile.name
        let window = page.window
        switch item.route {
        case .correction:
            PayCorrectionEditor(screen: item.screen, read: read, commit: save)
        case .trial:
            PayRulesEditor(profileName: profileTitle, zone: profile.zone, currencyCode: profile.currency, source: nil)
        case .editFuture(let target):
            PayRulesEditor(profileName: profileTitle, zone: target.zone, currencyCode: profile.currency, source: target,
                           future: PayFutureContext(page: page, target: target, read: read, save: save))
        case .withdrawFuture(let target):
            PayFutureWithdrawal(context: PayFutureContext(page: page, target: target, read: read, save: save))
        case .rules:
            PayRulesEditor(profileName: profileTitle, zone: profile.zone, currencyCode: profile.currency,
                           source: page.book.timeline.active.last,
                           addition: PayAdditionContext(page: page, read: read, save: save))
        case .period:
            PayPeriodSheet(profileName: profileTitle, zone: profile.zone, source: window.calendar,
                           credit: window.calendar.flatMap { page.book.credits[$0.id] },
                           isCurrent: window.calendar?.id == page.book.calendars.last?.id) { calendar, credit in
                do {
                    let event = try page.calendarEvent(calendar, credit: credit, recorded: .now)
                    return await saveIndependent(event, from: page)
                } catch { return PayEntryCopy.conflict }
            }
        case .receipt:
            if let currency = window.currency, let periods = screen.options {
                PayReceiptSheet(profileName: profileTitle, zone: profile.zone, currency: currency, periods: periods) {
                    payment, date, purpose in
                    do {
                        let event = try page.receipt(payment, received: date, purpose: purpose, recorded: .now)
                        return await saveIndependent(event, from: page)
                    } catch { return PayEntryCopy.conflict }
                }
            } else { unavailable() }
        case .adjustment:
            if let currency = window.currency, let periods = screen.options {
                PayAdjustmentSheet(profileName: profileTitle, zone: profile.zone, currency: currency, periods: periods) {
                    delta, date in
                    do {
                        let event = try page.adjustment(delta, date: date, recorded: .now)
                        return await saveIndependent(event, from: page)
                    } catch { return PayEntryCopy.conflict }
                }
            } else { unavailable() }
        case .factors(let component):
            if let bucket = window.bucket, let option = item.screen.options?.first(where: { $0.id == bucket.id }) {
                let previous = page.book.factors(for: bucket, version: component.version.id)?.value
                let draft = PayFactorsDraft(component: component, stored: previous)
                PayFactorsSheet(profile: profileTitle, title: option.title, draft: draft,
                                page: page, read: read, save: save)
            } else { unavailable() }
        }
    }
}
