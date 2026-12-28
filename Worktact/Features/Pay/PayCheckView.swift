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
            let conflicts: [UUID]
            let blocks: Bool
            switch error {
            case PayError.overlappingPremiums(let ids): conflicts = ids; blocks = true
            case PayError.negativeBasis, PayError.precisionLimit: conflicts = []; blocks = true
            default: conflicts = []; blocks = false
            }
            return Self(request: request, result: nil, warning: PayEditorCopy.issue(error),
                        conflicts: conflicts, blocksSave: blocks)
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
    private var previous: PayCheckRequest? { source.map { PayCheckRequest(version: $0, sample: sample) } }

    private var keys: [PayCheckField] {
        let keys = PayCheckField.fields(version.rules)
        guard let source else { return keys }
        return keys + PayCheckField.fields(source.rules).filter { !keys.contains($0) }
    }

    var body: some View {
        let current = request
        let prior = previous
        Section("Проверочный расчёт") {
            Text("Только пример. Каждая версия применяется ко всему примеру без учёта даты вступления в силу. Записи не создаются.")
                .font(Mono.detail)
            LabeledContent("Начало работы") {
                Text(sample.work.start, format: .dateTime.day().month().year().hour().minute())
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            LabeledContent("Окончание работы") {
                Text(sample.work.end, format: .dateTime.day().month().year().hour().minute())
                    .foregroundStyle(Mono.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            PayCheckFields(sample: $sample, keys: keys)
            if !keys.isEmpty {
                Text("Пустое поле означает отсутствие данных. Для сравнения могут потребоваться единицы прежней версии.")
                    .font(Mono.detail)
            }
            if let outcome, outcome.request == current {
                PayCheckSummary(outcome: outcome)
            } else {
                ProgressView("Проверяем расчёт")
            }
            if let prior {
                DisclosureGroup("Тот же пример по исходным правилам") {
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

    private func label(_ id: UUID) -> String {
        version.labels.first(where: { $0.component == id })?.text ?? ""
    }

    private func money(_ value: PayMoney) -> String {
        PayEditorCopy.money(value, scale: version.rules.rounding.scale)
    }

    var body: some View {
        if let warning = outcome.warning {
            MonoWarning(warning)
            ForEach(outcome.conflicts, id: \.self) { id in
                Text(verbatim: label(id)).font(Mono.action)
                    .accessibilityIdentifier("pay.conflict.component." + id.uuidString)
            }
            if outcome.blocksSave { MonoWarning("Устраните конфликт в примере перед сохранением.") }
        }
        if let result = outcome.result {
            let estimate = result.estimate
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text("Ожидаемая сумма на руки").font(Mono.detail)
                if let net = estimate.net {
                    Text(verbatim: money(net)).font(Mono.display).fixedSize(horizontal: false, vertical: true)
                } else {
                    MonoWarning("Неполные данные")
                }
            }.accessibilityElement(children: .combine)
                .accessibilityIdentifier("pay.estimate.net")
            LabeledContent("Оплачиваемое время") { duration(result.paidMilliseconds).foregroundStyle(Mono.ink) }
            total("Основная оплата", estimate.base)
                .accessibilityIdentifier("pay.estimate.base")
            ForEach(estimate.lines.filter { $0.group == .base }, id: \.id) { line in detail(line) }
            ForEach(estimate.lines.filter { $0.group == .addition }, id: \.id) { line in detail(line) }
            total("Начислено до удержаний", estimate.gross)
                .accessibilityIdentifier("pay.estimate.gross")
            ForEach(estimate.lines.filter { $0.group == .deduction }, id: \.id) { line in detail(line) }
            total("Удержано", estimate.deducted)
                .accessibilityIdentifier("pay.estimate.deducted")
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

    private func detail(_ line: PayLine) -> some View {
        PayLineDetail(version: version, line: line)
    }

    private func duration(_ ms: Int64) -> some View {
        Text(Duration.milliseconds(ms), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}

struct PayLineDetail: View {
    let version: PayTimeline.Version
    let line: PayLine

    private func label(_ id: UUID) -> String {
        version.labels.first(where: { $0.component == id })?.text ?? ""
    }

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
            Text(verbatim: label(line.id)).font(Mono.action)
            if let row = component(line.id) {
                Text(row.kind.editorTitle)
                if let basis = row.basis { Text(basis.editorTitle) }
                if row.needsUnit { LabeledContent("Единица измерения", value: row.unit) }
            }
            switch line.result {
            case .incomplete(let missing):
                missingText(missing)
            case .calculated(let amount, let factor):
                Text(verbatim: money(amount)).monospacedDigit()
                factorText(factor, id: line.id)
            }
        }
        .font(Mono.detail)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func duration(_ ms: Int64) -> some View {
        Text(Duration.milliseconds(ms), format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }

    private func component(_ id: UUID) -> PayComponentDraft? {
        let rules = version.rules
        if let base = rules.bases.first(where: { $0.id == id }) { return PayComponentDraft(base) }
        if let addition = rules.additions.first(where: { $0.id == id }) { return PayComponentDraft(addition) }
        if let deduction = rules.deductions.first(where: { $0.id == id }) { return PayComponentDraft(deduction) }
        return nil
    }

    private func shareText(_ share: PayShare, id: UUID) -> String {
        let row = component(id)
        let divisor: Decimal = row?.basis == .actualTime || row?.basis == .plannedTime ? 3_600_000 : 1
        return (share.earned.decimal / divisor).description + " / " + (share.target.decimal / divisor).description
    }

    @ViewBuilder private func factorText(_ factor: PayFactor, id: UUID) -> some View {
        switch factor {
        case .milliseconds(let ms): duration(ms)
        case .units(let count): LabeledContent("Единицы", value: String(count))
        case .fullPeriod: Text("Один раз за период")
        case .outsideCredit: Text("Вне даты начисления")
        case .proportion(let share):
            LabeledContent("Доля", value: shareText(share, id: id))
        case .quantity(let value): LabeledContent("Выработка", value: value.decimal.description)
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
        case .units(let name): LabeledContent("Не указано количество", value: name)
        case .quantity(let name): LabeledContent("Не указана выработка", value: name)
        case .share(let measure):
            LabeledContent("Не указана доля") { Text(PayDraftBasis(.proportion(measure)).editorTitle) }
        case .base: Text("Не хватает данных об основной оплате")
        case .gross: Text("Не хватает данных о начислениях")
        case .remaining: Text("Не хватает данных об остатке")
        }
    }
}
