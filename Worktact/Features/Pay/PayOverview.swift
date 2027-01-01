import SwiftUI

struct PayOverview: View {
    @Environment(\.locale) private var locale
    let value: PayProjection
    let asOf: Date

    var body: some View {
        let actual = value.actual.settlement
        Section {
            // Preserve tab contrast as the gross amount scrolls behind glass.
            MonoCard {
                Text("Начислено до удержаний").font(Mono.action)
                if let gross = actual.gross {
                    PayOperationAmount(money: gross).font(Mono.display)
                        .accessibilityIdentifier("pay.total.gross")
                } else {
                    Text("Недостаточно данных").font(Mono.heading)
                }
                Divider()
                duration("Оплачиваемое время", value.actual.milliseconds)
                if let rate = value.actual.hourlyAverage {
                    LabeledContent("В среднем за час") {
                        Text(rate, format: .currency(code: value.bucket.currency.code).precision(.fractionLength(2...8)))
                    }.font(Mono.detail)
                } else { MonoValueLine("В среднем за час", value: "—") }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
        } footer: {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text("Это оценка по вашим правилам. Фактическая выплата может отличаться.")
                RegionalDateText(asOf, format: .dateTime.day().month().year().hour().minute(.twoDigits).second(.twoDigits).timeZone(),
                                 time: .standard, offset: true)
            }
        }
        if !value.actual.uncovered.spans.isEmpty {
            MonoWarning("Для части отработанного времени нет правил оплаты.")
        }
        if !value.actual.missingEligibility.isEmpty {
            MonoWarning("Укажите, когда применяются доплаты. Основная оплата показана в деталях.")
        }
        if value.forecastIssue != .archived { forecast }
        Section("Расчёты с работодателем") {
            PayAmountRow("Удержано", actual.deductions)
            PayAmountRow("Ожидается на руки", actual.net)
            PayAmountRow("Выплачено за период", actual.paid)
                .accessibilityIdentifier("pay.total.paid")
            if actual.paid.amount.decimal >= Decimal(Int64(1_000_000_000_000_000_000)) {
                MonoWarning("Сумма прежних выплат превышает лимит этого периода. Новые выплаты можно отнести к другим периодам.")
            }
            if let balance = actual.balance, balance.amount.decimal < 0 {
                PayReviewLine("Переплата") {
                    Text(-balance.amount.decimal, format: .currency(code: balance.currency.code).precision(.fractionLength(0...8)))
                        .monospacedDigit()
                }
                    .accessibilityIdentifier("pay.total.overpaid")
            } else {
                PayAmountRow("Остаток к выплате", actual.balance)
            }
            Text("Остаток равен сумме после удержаний за вычетом выплат, отнесённых к этому периоду.")
                .font(Mono.detail).foregroundStyle(Mono.muted)
                .accessibilityIdentifier("pay.total.balanceExplanation")
            if actual.unallocated.amount.decimal > 0 {
                PayReviewLine("Не распределено по периодам") {
                    Text(verbatim: actual.unallocated.amount.decimal.description
                        .replacingOccurrences(of: ".", with: locale.decimalSeparator ?? ".") + " " + actual.unallocated.currency.code)
                        .monospacedDigit().accessibilityIdentifier("pay.total.unallocated")
                }
                if actual.unallocated.amount.exceedsEntryLimit {
                    MonoWarning("Сумма прежних выплат превышает лимит. Новые выплаты полностью распределяйте по периодам.")
                }
            }
        }
    }

    private var forecast: some View {
        Section("Прогноз") {
            if let estimate = value.combined {
                duration("Осталось по плану", estimate.milliseconds - value.actual.milliseconds)
                PayAmountRow("Ещё до удержаний", value.remainingGross)
                PayAmountRow("Прогноз до удержаний с учётом факта", estimate.settlement.gross)
                    .accessibilityIdentifier("pay.total.forecast")
                PayAmountRow("Прогноз удержаний", estimate.settlement.deductions)
                    .accessibilityIdentifier("pay.total.forecastDeductions")
                PayAmountRow("Прогноз на руки", estimate.settlement.net)
                    .accessibilityIdentifier("pay.total.forecastNet")
                if estimate.settlement.gross == nil {
                    MonoWarning("Проверьте тарифы, условия доплат и ожидаемую выработку.")
                }
            } else if value.forecastOverlap {
                MonoWarning("Плановые интервалы пересекаются. Проверьте расписание.")
            } else if case .calculation(.overlappingPremiums) = value.forecastIssue {
                MonoWarning("В прогнозе пересекаются несовместимые доплаты.")
            } else if case .calendar = value.forecastIssue {
                MonoWarning("В будущем интервале есть недоступное местное время. Проверьте ночные часы.")
            } else {
                MonoWarning("Прогноз недоступен. Проверьте правила и границы интервалов.")
            }
        }
    }

    private func duration(_ title: LocalizedStringKey, _ ticks: Int64) -> some View {
        LabeledContent(title) {
            Text(Duration.milliseconds(ticks), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                .monospacedDigit()
        }.font(Mono.detail)
    }
}

struct PayComponents: View {
    @Environment(\.regionalDisplay) private var region
    let screen: PayScreen
    let edit: (PayProjection.Component) -> Void

    var body: some View {
        if let value = screen.value {
            let components = value.combined?.components ?? value.actual.components
            ForEach(components, id: \.version.id) { component in
                let actual = value.actual.components.first { $0.version.id == component.version.id }
                Section {
                    ForEach(component.coverage.spans, id: \.self) { span in
                        Text(verbatim: region.interval(span, zone: component.version.zone, exact: true))
                    }.font(Mono.detail)
                    Text(verbatim: component.version.zone).font(Mono.detail).foregroundStyle(Mono.muted)
                    if let actual {
                        lines(actual, title: "Фактические начисления", projection: value, scope: .actual)
                    }
                    if value.combined != nil && screen.page.now < value.period.range.end {
                        lines(component, title: "Прогноз с учётом факта", projection: value, scope: .combined)
                    }
                    if !screen.page.profile.archived && !PayCheckField.fields(component.version.rules).isEmpty {
                        Button("Данные для расчёта", systemImage: "pencil") { edit(component) }
                            .accessibilityIdentifier("pay.inputs")
                    }
                } header: { Text("Версия правил") }
            }
        }
    }

    private func lines(_ component: PayProjection.Component, title: LocalizedStringKey,
                       projection: PayProjection, scope: PayShiftSources.Scope) -> some View {
        DisclosureGroup(title) {
            let labels = component.version.componentLabels
            ForEach(component.estimate.lines, id: \.id) { line in
                PayLineDetail(version: component.version, line: line, labels: labels)
            }
            PayAmountRow("Начислено до удержаний", component.estimate.gross)
            if !component.paid.spans.isEmpty {
                DisclosureGroup("Оплачиваемые интервалы") {
                    ForEach(component.paid.spans, id: \.self) { span in
                        NavigationLink {
                            PayShiftSourceScreen(page: screen.page, projection: projection,
                                selection: .interval(version: component.version.id, scope: scope, paid: span))
                                .id(screen.page.readID)
                        } label: {
                            Text(verbatim: region.interval(span, zone: component.version.zone,
                                                                exact: true, fractions: true))
                                .font(Mono.detail)
                        }
                        .accessibilityHint(Text("Открыть связанные смены"))
                        .accessibilityIdentifier(scope == .actual ? "pay.sources.actual" : "pay.sources.combined")
                    }
                }
            }
        }
    }
}

struct PayHistory: View {
    let page: PayPage
    @Environment(Session.self) private var session
    @State private var operations: [PayEvent] = []
    @State private var before: Int?
    @State private var loading = false
    @State private var loaded = false
    @State private var failed = false
    @State private var request = 0

    private func fetch() async {
        guard !loading, let bucket = page.window.bucket, !loaded || before != nil else { return }
        loading = true
        failed = false
        defer { loading = false }
        do {
            let batch = try await session.modules.payOperations(page.revision, bucket: bucket, before: before)
            try Task.checkCancellation()
            operations.append(contentsOf: batch.events)
            before = batch.before
            loaded = true
        } catch { if !Task.isCancelled { failed = true } }
    }

    var body: some View {
        if page.window.bucket != nil && (!operations.isEmpty || !loaded) {
            Section {
                DisclosureGroup("История операций") {
                    ForEach(operations) { item in
                        VStack(alignment: .leading, spacing: Mono.Space.small) {
                            switch item.entry {
                            case .receipt(let receipt):
                                Text("Выплата по профилю").font(Mono.action)
                                PayOperationAmount(money: receipt.payment.amount)
                                event(receipt.received, receipt.purpose)
                                if let bucket = page.window.bucket, let part = receipt.payment.allocations[bucket.id] {
                                    PayAmountRow("Зачтено в этом периоде", PayMoney(amount: part, currency: bucket.currency))
                                        .accessibilityIdentifier("pay.history.allocated")
                                } else {
                                    Text("Не относится к выбранному периоду")
                                }
                                if let rest = try? receipt.payment.unallocated(), rest.decimal > 0 {
                                    PayAmountRow("Не распределено", PayMoney(amount: rest, currency: receipt.payment.amount.currency))
                                }
                            case .adjustment(let delta, let date, _):
                                Text(delta.direction.caption).font(Mono.action)
                                PayOperationAmount(money: delta.amount)
                                event(date, delta.reason)
                            default: EmptyView()
                            }
                        }.font(Mono.detail)
                    }
                    if failed {
                        MonoWarning("Не удалось загрузить операции за период.")
                        Button("Обновить") { request += 1 }
                    } else if loading {
                        ProgressView()
                    } else if before != nil {
                        Button("Показать ещё") { request += 1 }
                            .accessibilityIdentifier("pay.history.more")
                    }
                }
                .task(id: request) { await fetch() }
            }
        }
        if !page.book.timeline.history.isEmpty {
            let history = page.book.timeline.history
            let versions = Dictionary(uniqueKeysWithValues: history.compactMap(\.replacement).map { ($0.id, $0) })
            let retired = Set(history.compactMap(\.retiring))
            Section {
                DisclosureGroup("История правил") {
                    ForEach(history.reversed()) { change in
                        VStack(alignment: .leading, spacing: Mono.Space.tight) {
                            if let id = change.retiring, let old = versions[id] {
                                if change.replacement == nil { Text("Отзыв версии").font(Mono.action) }
                                else { Text("Замена версии").font(Mono.action) }
                                let zone = TimeZone(identifier: old.zone) ?? .gmt
                                PayReviewLine("Дата решения") { PayEventText(instant: change.recorded, zone: zone) }
                                PayReviewLine("Прежнее начало") { PayEventText(instant: old.effective, zone: zone) }
                            }
                            if let version = change.replacement {
                                if retired.contains(version.id) { Text("Версия отозвана").foregroundStyle(Mono.muted) }
                                Text(verbatim: version.rules.currency.code + " · " + version.zone).font(Mono.action)
                                if let zone = TimeZone(identifier: version.zone) {
                                    PayEventText(instant: version.effective, zone: zone)
                                }
                                let titles = version.componentTitles
                                ForEach(version.labels, id: \.component) { label in
                                    Text(verbatim: titles[label.component] ?? label.text)
                                }
                            }
                            if let reason = change.historicalReason { Text(verbatim: reason) }
                        }
                    }
                }
                    .accessibilityIdentifier("pay.history.rules")
            }
        }
    }

    private func event(_ date: Date, _ note: String) -> some View {
        VStack(alignment: .leading) {
            Text(verbatim: note)
                .accessibilityIdentifier("pay.history.note")
            if let zone = TimeZone(identifier: page.profile.zone) {
                PayEventText(instant: date, zone: zone)
                    .accessibilityIdentifier("pay.history.date")
            }
        }
    }
}
