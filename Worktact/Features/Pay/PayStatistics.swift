import SwiftUI

struct PayStatistics: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(\.profileLabels) private var profileLabels
    let page: PayPage
    @Environment(\.locale) private var locale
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
        let types: [Group<PayShiftIdentity>]
        let names: [PayShiftIdentity: String]
        let periodAmount: PayMoney?
        let factTimes: [UUID: String]
        let versions: [UUID: PayTimeline.Version]

        @concurrent static func build(_ page: PayPage, none: String, region: RegionalDisplay) async throws -> Analysis {
            let distribution = try PayAttribution(page: page)
            let value = distribution.projection
            func groups<Key: Hashable & Sendable>(_ field: KeyPath<PayAttribution.Row, Key>,
                                                  by precedes: (Key, Key) -> Bool) throws -> [Group<Key>] {
                let parts = Dictionary(grouping: distribution.rows, by: { $0[keyPath: field] })
                return try parts.keys.sorted(by: precedes).map { key in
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
            guard let calendar = page.window.calendar else { throw PayBook.Issue.unknownPeriod }
            let included = Set(distribution.rows.map(\.shift))
            var times = [UUID: String]()
            for fact in page.work.facts where included.contains(fact.id) {
                try Task.checkCancellation()
                let span: WorkInterval?
                switch fact.stage {
                case .cancelled: span = nil
                case .closed(let work): span = work.interval
                case .active(let start, _, _): span = WorkInterval(start: start, end: page.now)
                }
                if let span {
                    times[fact.id] = region.interval(span, zone: calendar.zone, exact: true, fractions: true)
                }
            }
            let versions = Dictionary(uniqueKeysWithValues: value.actual.components.map { ($0.version.id, $0.version) })
            let names = distribution.typeNames(reserving: none)
            let types = try groups(\.shiftType) { (names[$0] ?? "") < (names[$1] ?? "") }
            return try Analysis(value: value, days: groups(\.day, by: <), types: types, names: names,
                                periodAmount: distribution.nonTimedGross, factTimes: times, versions: versions)
        }
    }

    var body: some View {
        List {
            Section {
                Text(verbatim: profileLabels[page.profile.id] ?? page.profile.name).font(Mono.heading)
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
                                row(group, stats) { PayDateText(day: group.id) }
                            }
                        case .type:
                            ForEach(stats.types) { group in
                                row(group, stats) { shiftType(stats.names[group.id] ?? "") }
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
                let none = String(localized: "Без типа смены", locale: locale)
                let result = try await Analysis.build(page, none: none, region: region)
                try Task.checkCancellation()
                stats = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }

    @ViewBuilder private func shiftType(_ name: String) -> some View {
        if name.isEmpty { Text("Без типа смены") }
        else { Text(verbatim: name) }
    }

    private func row<Key, Title: View>(_ group: Group<Key>, _ analysis: Analysis,
                                       @ViewBuilder title: () -> Title) -> some View {
        DisclosureGroup {
            ForEach(group.entries.indices, id: \.self) { index in
                let entry = group.entries[index]
                NavigationLink {
                    PayShiftSourceScreen(page: page, projection: analysis.value, selection: .statistic(entry))
                        .id(page.readID)
                } label: {
                    VStack(alignment: .leading, spacing: Mono.Space.tight) {
                        if grouping == .type { PayDateText(day: entry.day) }
                        shiftType(entry.name)
                        if let time = analysis.factTimes[entry.shift] {
                            PayReviewLine("Фактическое время смены") { Text(verbatim: time) }
                        }
                        if let version = analysis.versions[entry.version], let zone = TimeZone(identifier: version.zone) {
                            PayReviewLine("Начало действия") { PayEventText(instant: version.effective, zone: zone) }
                        }
                        amounts(entry.milliseconds, entry.timedGross)
                    }.font(Mono.detail)
                }
                .accessibilityHint(Text("Открыть смену и расчёт"))
                .accessibilityIdentifier("pay.statistics.source")
            }
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                title().font(Mono.action)
                amounts(group.ticks, group.amount)
                ProgressView(value: Double(group.ticks), total: Double(max(1, analysis.value.actual.milliseconds)))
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
