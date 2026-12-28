import SwiftUI

struct PayHome: View {
    let profile: WorkProfile
    let generation: Int64
    let read: @Sendable (UUID, PayRequest) async throws -> PayPage
    let commit: @MainActor (PayEvent, PayRevision) async -> LocalizedStringKey?
    var showProfiles = true
    @State private var request = PayRequest()
    @State private var screen: PayScreen?
    @State private var loading = false
    @State private var failed = false
    @State private var modal: PayModal?
    @State private var retry = UUID()

    private struct Query: Equatable {
        let profile: WorkProfile
        let generation: Int64
        let request: PayRequest
        let retry: UUID
    }

    var body: some View {
        let query = Query(profile: profile, generation: generation, request: request, retry: retry)
        List {
            if profile.archived {
                Section {
                    LabeledContent("Профиль") { Text(verbatim: profile.name) }
                    Text("Архивный профиль доступен для просмотра.")
                }
            } else if showProfiles {
                ProfileMenu()
            } else {
                LabeledContent("Профиль") { Text(verbatim: profile.name) }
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
                    Section { PayExport(page: page) }
                }
                PayHistory(page: page).id(page.readID)
                PayScheduleHistory(page: page)
            } else if failed {
                Section {
                    MonoWarning("Не удалось открыть период. Выберите актуальные условия и повторите попытку.")
                    Button("Вернуться к текущему периоду") { request = PayRequest(); retry = UUID() }
                }
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Заработок")
        .overlay(alignment: .top) {
            if loading && screen != nil { ProgressView().padding().background(.regularMaterial, in: Capsule()) }
        }
        .task(id: query) { await load(query) }
        .refreshable { retry = UUID() }
        .sheet(item: $modal) { item in
            PayPresentation(item: item, read: read) { event in
                let page = item.screen.page
                guard page.profile == profile else { return PayEntryCopy.conflict }
                if let reason = await commit(event, page.revision) { return reason }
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
        loading = true
        defer { if !Task.isCancelled { loading = false } }
        do {
            let page = try await read(query.profile.id, query.request)
            let next = try await PayScreen.prepare(page)
            guard !Task.isCancelled else { return }
            guard page.profile == query.profile else { throw PayBook.Issue.stale }
            screen = next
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
        Section("Конфликт надбавок") {
            ForEach(Array(diagnosis.conflicts.enumerated()), id: \.offset) { _, conflict in
                PayOverlapNotice(conflict: conflict)
            }
            if screen.value == nil {
                PayAmountRow("Выплачено за период", diagnosis.actual.settlement.paid)
            }
            if !profile.archived {
                let parts = diagnosis.combined?.components ?? diagnosis.actual.components
                ForEach(parts.filter { $0.conflict != nil }, id: \.version.id) { part in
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
                Text("Проверьте условия доплат. Чтобы изменить порядок совмещения, откройте исправление прошлых правил или измените будущую версию.")
                    .font(Mono.detail)
            }
        }
        .disabled(loading)
    }

    private func onboarding(_ screen: PayScreen) -> some View {
        Section {
            if screen.page.window.calendar == nil {
                MonoRow(title: Text("Выберите расчётный период"), symbol: "calendar",
                        detail: Text("Укажите границы периода и даты выплат."))
            } else {
                MonoRow(title: Text("Настройте оплату"), symbol: "function",
                        detail: Text("Выберите валюту и способ расчёта."))
            }
        }
    }

    @ViewBuilder private func actions(_ screen: PayScreen) -> some View {
        let page = screen.page
        Section {
            if page.window.bucket != nil {
                action("Записать выплату", "checkmark.circle", "pay.receipt", screen, .receipt)
                action("Внести корректировку", "plusminus", "pay.adjustment", screen, .adjustment)
            }
            action("Правила оплаты", "slider.horizontal.3", "pay.rules", screen, .rules)
            action("Расчётный период", "calendar", "pay.period", screen, .period)
            if page.window.calendar != nil {
                action("Исправление прошлых правил", "clock.arrow.circlepath", "pay.history.edit", screen, .correction)
            }
            if screen.value != nil { PayExport(page: page) }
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

    @concurrent static func prepare(_ page: PayPage) async throws -> PayScreen {
        let value: PayProjection? = page.window.bucket == nil ? nil : (try? page.projection())
        let diagnosis: PayProjection?
        if page.window.bucket != nil, value == nil || value?.forecastIssue != nil,
           let check = try? page.projection(diagnoseOverlaps: true), !check.conflicts.isEmpty {
            diagnosis = check
        } else { diagnosis = nil }
        let options = try? page.window.postingOptions(book: page.book, locale: .current)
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

private struct PayPresentation: View {
    let item: PayModal
    let read: PayCorrectionRead
    let save: @MainActor (PayEvent) async -> LocalizedStringKey?
    @State private var posting: PayScreen?
    @State private var failed = false

    var body: some View {
        switch item.route {
        case .receipt, .adjustment:
            if let posting { editor(posting) }
            else if failed { MonoWarning(PayEntryCopy.conflict) }
            else {
                ProgressView().task {
                    let original = item.screen.page
                    let query = PayRequest(calendar: original.window.calendar?.id, day: original.window.period?.first,
                                           currency: original.window.currency?.code, valuation: original.now, inventory: .destinations)
                    do {
                        let result = try await read(original.profile.id, query)
                        guard result.profile == original.profile, result.revision == original.revision,
                              result.window.period == original.window.period, result.book.sameSource(as: original.book)
                        else { throw PayBook.Issue.stale }
                        let ready = try await PayScreen.prepare(result)
                        try Task.checkCancellation()
                        posting = ready
                    } catch { if !Task.isCancelled { failed = true } }
                }
            }
        default: editor(item.screen)
        }
    }

    @ViewBuilder private func editor(_ screen: PayScreen) -> some View {
        let page = screen.page
        let profile = page.profile
        let window = page.window
        switch item.route {
        case .correction:
            PayCorrectionEditor(screen: item.screen, read: read, commit: save)
        case .trial:
            PayRulesEditor(profileName: profile.name, zone: profile.zone, currencyCode: profile.currency, source: nil)
        case .editFuture(let target):
            PayRulesEditor(profileName: profile.name, zone: target.zone, currencyCode: profile.currency, source: target,
                           future: PayFutureContext(page: page, target: target, read: read, save: save))
        case .withdrawFuture(let target):
            PayFutureWithdrawal(context: PayFutureContext(page: page, target: target, read: read, save: save))
        case .rules:
            PayRulesEditor(profileName: profile.name, zone: profile.zone, currencyCode: profile.currency,
                           source: page.book.timeline.active.last,
                           addition: PayAdditionContext(page: page, read: read, save: save))
        case .period:
            PayPeriodSheet(profileName: profile.name, zone: profile.zone, source: window.calendar,
                           credit: window.calendar.flatMap { page.book.credits[$0.id] },
                           isCurrent: window.calendar?.id == page.book.calendars.last?.id) { calendar, credit in
                do { return try await save(page.calendarEvent(calendar, credit: credit, recorded: .now)) }
                catch { return PayEntryCopy.conflict }
            }
        case .receipt:
            if let currency = window.currency, let periods = screen.options {
                PayReceiptSheet(profileName: profile.name, zone: profile.zone, currency: currency, periods: periods) {
                    payment, date, purpose in
                    do { return try await save(page.receipt(payment, received: date, purpose: purpose, recorded: .now)) }
                    catch { return PayEntryCopy.conflict }
                }
            } else { MonoWarning(PayEntryCopy.conflict) }
        case .adjustment:
            if let currency = window.currency, let periods = screen.options {
                PayAdjustmentSheet(profileName: profile.name, zone: profile.zone, currency: currency, periods: periods) {
                    delta, date in
                    do { return try await save(page.adjustment(delta, date: date, recorded: .now)) }
                    catch { return PayEntryCopy.conflict }
                }
            } else { MonoWarning(PayEntryCopy.conflict) }
        case .factors(let component):
            if let bucket = window.bucket, let option = item.screen.options?.first(where: { $0.id == bucket.id }) {
                let previous = page.book.factors(for: bucket, version: component.version.id)?.value
                let draft = PayFactorsDraft(component: component, stored: previous)
                PayFactorsSheet(profile: profile.name, title: option.title, draft: draft) { input in
                    let checked = try page.projection(adding: page.factors(input), diagnoseOverlaps: true)
                    try checked.checkInputs(for: input.version)
                    return checked
                } save: { input in
                    do {
                        let event = try page.factors(input)
                        return await save(PayEvent(id: event.id, profile: event.profile, recorded: .now, entry: event.entry))
                    } catch { return PayEntryCopy.conflict }
                }
            } else { MonoWarning(PayEntryCopy.conflict) }
        }
    }
}
