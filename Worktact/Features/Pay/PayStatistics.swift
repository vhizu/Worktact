import SwiftUI

struct PayStatistics: View {
    let page: PayPage
    @State private var stats: Analysis?
    @State private var grouping = Grouping.calendar
    @State private var failed = false
    @State private var refresh = UUID()

    enum Grouping: Hashable { case calendar, type }

    struct Group<Key: Hashable & Sendable>: Identifiable, Sendable {
        let id: Key
        let entries: [PayAttribution.Row]
        let ticks: Int64
        let amount: PayMoney?
    }

    struct Analysis: Sendable {
        let value: PayProjection
        let days: [Group<LocalDay>]
        let types: [Group<String>]
        let periodAmount: PayMoney?

        @concurrent static func build(_ page: PayPage) async throws -> Analysis {
            let distribution = try PayAttribution(page: page)
            let value = distribution.projection
            func groups<Key: Comparable & Hashable & Sendable>(_ field: KeyPath<PayAttribution.Row, Key>) throws -> [Group<Key>] {
                let parts = Dictionary(grouping: distribution.rows, by: { $0[keyPath: field] })
                return try parts.keys.sorted().map { key in
                    try Task.checkCancellation()
                    let entries = parts[key] ?? []
                    var amount: PayNumber? = .zero
                    var ticks: Int64 = 0
                    for entry in entries {
                        ticks += entry.milliseconds
                        if let interval = entry.timedGross { amount = try amount?.adding(interval.amount) }
                        else { amount = nil }
                    }
                    let sum = amount.map { PayMoney(amount: $0, currency: value.bucket.currency) }
                    return Group(id: key, entries: entries, ticks: ticks, amount: sum)
                }
            }
            return try Analysis(value: value, days: groups(\.day), types: groups(\.name),
                                periodAmount: distribution.nonTimedGross)
        }
    }

    var body: some View {
        List {
            Section {
                Text(verbatim: page.profile.name).font(Mono.heading)
                if let period = page.window.period {
                    PayReviewLine("Расчётный период") {
                        PayDateText(day: period.first)
                        PayDateText(day: period.last)
                    }
                }
                if let calendar = page.window.calendar {
                    Text(verbatim: calendar.zone).font(Mono.detail).foregroundStyle(Mono.muted)
                }
                if let stats { PayAmountRow("Начислено до удержаний", stats.value.actual.settlement.gross) }
            }
            if let stats {
                Section {
                    Picker("Группировка", selection: $grouping) {
                        Text("По дням").tag(Grouping.calendar)
                        Text("По типам смен").tag(Grouping.type)
                    }
                    PayAmountRow("Вне почасового расчёта", stats.periodAmount)
                } footer: {
                    Text("По сменам распределены только почасовая оплата и доплаты за время. Оклад, выработка, прочие суммы и корректировки остаются за период.")
                }
                if !stats.value.actual.uncovered.spans.isEmpty {
                    MonoWarning("Для части отработанного времени нет правил оплаты.")
                }
                if stats.days.isEmpty {
                    Text("Нет оплачиваемых интервалов с действующей ставкой.")
                } else {
                    Section {
                        switch grouping {
                        case .calendar:
                            ForEach(stats.days) { group in
                                row(group, stats.value) { PayDateText(day: group.id) }
                            }
                        case .type:
                            ForEach(stats.types) { group in
                                row(group, stats.value) { shiftType(group.id) }
                            }
                        }
                    } header: {
                        Text("Начислено за время")
                    } footer: {
                        Text("Полоса показывает долю оплачиваемого времени. Суммы округляются по правилам версии с переносом разницы на следующую часть смены.")
                    }
                }
            } else if failed {
                MonoWarning("Не удалось сверить разбивку с итогом периода.")
                Button("Обновить") { refresh = UUID() }
            } else { ProgressView() }
        }
        .navigationTitle("Статистика заработка")
        .task(id: refresh) {
            failed = false
            do {
                let result = try await Analysis.build(page)
                try Task.checkCancellation()
                stats = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    @ViewBuilder private func shiftType(_ name: String) -> some View {
        if name.isEmpty { Text("Без типа смены") }
        else { Text(verbatim: name) }
    }

    private func row<Key, Title: View>(_ group: Group<Key>, _ value: PayProjection,
                                       @ViewBuilder title: () -> Title) -> some View {
        DisclosureGroup {
            ForEach(Array(group.entries.enumerated()), id: \.offset) { _, entry in
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    if grouping == .calendar { shiftType(entry.name) }
                    else { PayDateText(day: entry.day) }
                    if let part = value.actual.components.first(where: { $0.version.id == entry.version }),
                       let zone = TimeZone(identifier: part.version.zone) {
                        PayReviewLine("Начало действия") {
                            PayEventText(instant: part.version.effective, zone: zone)
                        }
                    }
                    amounts(entry.milliseconds, entry.timedGross)
                }.font(Mono.detail)
            }
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                title().font(Mono.action)
                amounts(group.ticks, group.amount)
                ProgressView(value: Double(group.ticks), total: Double(max(1, value.actual.milliseconds)))
                    .accessibilityLabel("Доля оплачиваемого времени")
            }.padding(.vertical, Mono.Space.tight)
        }
    }

    private func amounts(_ ticks: Int64, _ amount: PayMoney?) -> some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            if let amount { PayOperationAmount(money: amount).font(Mono.figure) }
            else { Text("Неполные данные") }
            Text(Duration.milliseconds(ticks), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                .font(Mono.detail).monospacedDigit().foregroundStyle(Mono.muted)
        }
    }
}
