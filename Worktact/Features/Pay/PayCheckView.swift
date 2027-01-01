import SwiftUI

struct PayCheckOutcome {
    let request: PayCheckRequest
    let result: PayCheckResult?
    let warning: LocalizedStringKey?
    let conflicts: [UUID]
    let blocksSave: Bool

    @MainActor static func calculate(_ request: PayCheckRequest) async -> Self {
        do {
            let result = try await request.result()
            return Self(request: request, result: result, warning: nil, conflicts: [], blocksSave: false)
        } catch {
            let failure = request.failure(error)
            return Self(request: request, result: nil, warning: PayEditorCopy.issue(error),
                        conflicts: failure.components, blocksSave: failure.blocksSave)
        }
    }
}

struct PayCheckView: View {
    let version: PayTimeline.Version
    let source: PayTimeline.Version?
    @Binding var sample: PayCheckSample
    let outcome: PayCheckOutcome?
    @State private var old: PayCheckOutcome?

    private var request: PayCheckRequest { PayCheckRequest(version: version, sample: sample) }
    private var previous: PayCheckRequest? {
        source.map { PayCheckRequest(version: $0, sample: sample, isOriginal: true) }
    }

    private var inputs: PayCheckInputs {
        PayCheckInputs(proposed: version.rules, original: source?.rules)
    }

    var body: some View {
        let current = request
        let prior = previous
        let fields = inputs
        Section("Проверочный расчёт") {
            Text("Только пример. Каждая версия применяется ко всему примеру без учёта даты вступления в силу. Записи не создаются.")
                .font(Mono.detail)
            LabeledContent("Начало работы") {
                RegionalDateText(sample.work.start, format: .dateTime.day().month().year().hour().minute(),
                                 time: .shortened)
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Окончание работы") {
                RegionalDateText(sample.work.end, format: .dateTime.day().month().year().hour().minute(),
                                 time: .shortened)
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PayCheckFields(sample: $sample)
            PayCheckEntries(sample: $sample, keys: fields.current, original: false)
            if !fields.current.isEmpty {
                Text("Пустое поле означает отсутствие данных.").font(Mono.detail)
                if let source, !Set(fields.current).isDisjoint(with: PayCheckField.fields(source.rules)) {
                    Text("Совпадающие единицы используются в обоих расчётах.").font(Mono.detail)
                }
            }
            if let outcome, outcome.request == current {
                PayCheckSummary(outcome: outcome)
            } else {
                ProgressView("Проверяем расчёт")
            }
            if let prior {
                DisclosureGroup("Тот же пример по исходным правилам") {
                    if !fields.comparison.isEmpty {
                        Text("Только для сравнения с исходными правилами")
                            .font(Mono.action)
                            .accessibilityAddTraits(.isHeader)
                        PayCheckEntries(sample: $sample, keys: fields.comparison, original: true)
                    }
                    if let old, old.request == prior { PayCheckSummary(outcome: old) }
                    else { ProgressView("Проверяем расчёт") }
                }
            }
        }
        .task(id: prior) {
            guard let prior else { return }
            let updated = await PayCheckOutcome.calculate(prior)
            if !Task.isCancelled { old = updated }
        }
    }
}

private struct PayCheckSummary: View {
    let outcome: PayCheckOutcome

    private var version: PayTimeline.Version { outcome.request.version }
    private var prefix: String { outcome.request.isOriginal ? "pay.original." : "pay.estimate." }
    private var netTitle: LocalizedStringKey {
        outcome.request.isOriginal ? "На руки по исходным правилам" : "Ожидаемая сумма на руки"
    }

    private func money(_ value: PayMoney) -> String {
        PayEditorCopy.money(value, scale: version.rules.rounding.scale)
    }

    var body: some View {
        let labels = version.componentLabels
        if let warning = outcome.warning {
            MonoWarning(warning)
            ForEach(outcome.conflicts, id: \.self) { id in
                Text(verbatim: labels.titles[id] ?? "").font(Mono.action)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("pay.conflict.component." + id.uuidString)
            }
            if outcome.blocksSave { MonoWarning("Устраните конфликт в примере перед сохранением.") }
        }
        if let result = outcome.result {
            let estimate = result.estimate
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text(netTitle)
                    .font(Mono.detail)
                    .fixedSize(horizontal: false, vertical: true)
                if let net = estimate.net {
                    Text(verbatim: money(net)).font(Mono.display).fixedSize(horizontal: false, vertical: true)
                } else {
                    MonoWarning("Неполные данные")
                }
            }.accessibilityElement(children: .combine)
                .accessibilityIdentifier(prefix + "net")
            LabeledContent("Оплачиваемое время") { duration(result.paidMilliseconds).foregroundStyle(Mono.ink) }
            total("Основная оплата", estimate.base)
                .accessibilityIdentifier(prefix + "base")
            ForEach(estimate.lines.filter { $0.group == .base }, id: \.id) { line in
                PayLineDetail(version: version, line: line, labels: labels)
            }
            ForEach(estimate.lines.filter { $0.group == .addition }, id: \.id) { line in
                PayLineDetail(version: version, line: line, labels: labels)
            }
            total("Начислено до удержаний", estimate.gross)
                .accessibilityIdentifier(prefix + "gross")
            ForEach(estimate.lines.filter { $0.group == .deduction }, id: \.id) { line in
                PayLineDetail(version: version, line: line, labels: labels)
            }
            total("Удержано", estimate.deducted)
                .accessibilityIdentifier(prefix + "deducted")
            Text("Это оценка по вашим правилам. Фактическая выплата может отличаться.")
                .font(Mono.detail).foregroundStyle(Mono.muted)
        }
    }

    private func total(_ title: LocalizedStringKey, _ amount: PayMoney?) -> some View {
        LabeledContent(title) {
            if let amount {
                Text(verbatim: money(amount))
                    .monospacedDigit()
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Неполные данные").foregroundStyle(Mono.ink)
            }
        }.font(Mono.action)
    }

    private func duration(_ ms: Int64) -> some View {
        Text(Duration.milliseconds(ms), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}

struct PayLineDetail: View {
    let version: PayTimeline.Version
    let line: PayLine
    let labels: PayComponentLabels

    private func money(_ value: PayMoney) -> String {
        PayEditorCopy.money(value, scale: version.rules.rounding.scale)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            switch line.group {
            case .base: Text("Основная оплата")
            case .addition: Text("Надбавка")
            case .deduction: Text("Удержание")
            }
            Text(verbatim: labels.names[line.id] ?? "").font(Mono.action)
            if let row = labels.rows[line.id] {
                Text(row.kind.editorTitle)
                if row.kind.isPercent {
                    Text(verbatim: row.amount + " %").monospacedDigit()
                    if let rate = labels.hourlySources[line.id] {
                        Text("Часовая ставка")
                        Text(verbatim: rate).monospacedDigit()
                    }
                } else {
                    Text(row.kind.valueTitle)
                    Text(verbatim: row.amount + " " + version.rules.currency.code).monospacedDigit()
                }
                if let basis = row.basis { Text(basis.editorTitle) }
                if row.needsUnit { MonoValueLine("Единица измерения", value: row.unit) }
            }
            switch line.result {
            case .incomplete(let missing):
                missingText(missing)
            case .calculated(let amount, let factor):
                factorText(factor, id: line.id)
                Text(verbatim: money(amount)).font(Mono.action).monospacedDigit()
            }
        }
        .font(Mono.detail)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func duration(_ ms: Int64) -> some View {
        Text(Duration.milliseconds(ms), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    private func shareText(_ share: PayShare, id: UUID) -> String {
        let row = labels.rows[id]
        let divisor: Decimal = row?.basis == .actualTime || row?.basis == .plannedTime ? 3_600_000 : 1
        return (share.earned.decimal / divisor).description + " / " + (share.target.decimal / divisor).description
    }

    @ViewBuilder private func factorText(_ factor: PayFactor, id: UUID) -> some View {
        switch factor {
        case .milliseconds(let ms): duration(ms)
        case .units(let count): MonoValueLine("Единицы", value: String(count))
        case .fullPeriod: Text("Один раз за период")
        case .outsideCredit: Text("Вне даты начисления")
        case .proportion(let share):
            MonoValueLine("Доля", value: shareText(share, id: id))
        case .quantity(let value): MonoValueLine("Выработка", value: value.decimal.description)
        case .subtotal(let amount):
            LabeledContent("База расчёта") {
                Text(verbatim: money(amount)).monospacedDigit().foregroundStyle(Mono.ink)
            }
        }
    }

    @ViewBuilder private func missingText(_ reason: PayMissing) -> some View {
        switch reason {
        case .archiveHistory: Text("Дата архивирования неизвестна")
        case .segments: Text("Не задано рабочее время")
        case .units(let name): MonoValueLine("Не указано количество", value: name)
        case .quantity(let name): MonoValueLine("Не указана выработка", value: name)
        case .share(let measure):
            LabeledContent("Не указана доля") {
                Text(PayDraftBasis(.proportion(measure)).editorTitle).foregroundStyle(Mono.ink)
            }
        case .base: Text("Не хватает данных об основной оплате")
        case .gross: Text("Не хватает данных о начислениях")
        case .remaining: Text("Не хватает данных об остатке")
        case .negativeBasis: Text("Удержания превысили начисления. Процент от отрицательного остатка не рассчитывается.")
        }
    }
}
