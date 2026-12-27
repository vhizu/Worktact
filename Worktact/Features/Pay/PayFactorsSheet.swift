import SwiftUI
import UIKit

/// Inputs are deliberately separate from the rule editor's disposable sample.
struct PayFactorsSheet: View {
    let profile: String
    let title: String
    let sample: @Sendable (PayInputs) throws -> PayProjection
    let save: @MainActor (PayInputs) async -> LocalizedStringKey?
    @State private var draft: PayFactorsDraft
    @State private var initial: PayFactorsDraft
    @State private var preview: Preview?
    @State private var error: LocalizedStringKey?
    @State private var conflicts: [String] = []
    @State private var confirmed = false
    @State private var calculating = false

    struct Preview: Sendable {
        let values: PayInputs
        let result: PayProjection
    }

    init(profile: String, title: String, draft: PayFactorsDraft,
         sample: @escaping @Sendable (PayInputs) throws -> PayProjection,
         save: @escaping @MainActor (PayInputs) async -> LocalizedStringKey?) {
        self.profile = profile
        self.title = title
        self.sample = sample
        self.save = save
        _draft = State(initialValue: draft)
        _initial = State(initialValue: draft)
    }

    var body: some View {
        MonoEditorSheet("Данные для расчёта", hasChanges: draft != initial,
                        isValid: preview != nil && confirmed && !calculating,
                        keyboardDone: dismissKeyboard, save: commit) {
            Section {
                MonoRow(title: Text(verbatim: profile), symbol: "briefcase", detail: Text(verbatim: title))
                Text("Укажите данные только для этой версии в выбранном периоде. Пустое поле означает, что значение неизвестно.")
                ForEach(draft.coverage.spans, id: \.self) { span in
                    Text(verbatim: ShiftDisplay.interval(span, zone: draft.version.zone, exact: true))
                        .font(Mono.detail)
                }
                Text(verbatim: draft.version.zone).font(Mono.detail).foregroundStyle(Mono.muted)
            }
            ForEach($draft.rows) { $row in
                Section { FactorFields(row: $row, coverage: draft.coverage) }
            }
            Section {
                Button("Проверить изменения", systemImage: "equal.circle") { check() }
                    .disabled(calculating || draft == initial)
                if calculating { ProgressView() }
                if let error { MonoWarning(error) }
                ForEach(Array(conflicts.enumerated()), id: \.offset) { _, name in
                    Text(verbatim: name).font(Mono.action)
                }
                if let preview {
                    let next = preview.result
                    ForEach(Array(next.conflicts.enumerated()), id: \.offset) { _, conflict in
                        PayOverlapNotice(conflict: conflict)
                    }
                    PayAmountRow("Начислено до удержаний", next.actual.settlement.gross)
                    PayAmountRow("Ожидается на руки", next.actual.settlement.net)
                    PayAmountRow("Прогноз с учётом факта", next.combined?.settlement.gross)
                    Toggle("Подтверждаю изменения расчёта за этот период", isOn: $confirmed)
                }
            }
        }
        .environment(\.timeZone, TimeZone(identifier: draft.version.zone) ?? .gmt)
        .onChange(of: draft) { _, _ in
            error = nil
            conflicts = []
            preview = nil
            confirmed = false
        }
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func check() {
        dismissKeyboard()
        let current = draft
        let evaluate = sample
        calculating = true
        preview = nil
        error = nil
        conflicts = []
        confirmed = false
        Task {
            defer { calculating = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let values = try current.validated()
                    return try Preview(values: values, result: evaluate(values))
                }.value
                if draft == current { preview = result }
            } catch PayError.overlappingPremiums(let ids) {
                if draft == current {
                    self.error = "На одни часы претендуют несколько надбавок. Измените условия или порядок совмещения."
                    conflicts = draft.version.labels.filter { ids.contains($0.component) }.map(\.text)
                }
            } catch {
                if draft == current { self.error = "Проверьте числа, доли и границы интервалов. Начисления не изменены." }
            }
        }
    }

    private func commit() async -> LocalizedStringKey? {
        guard confirmed, let preview else { return "Проверьте расчёт перед сохранением." }
        return await save(preview.values)
    }
}

private struct FactorFields: View {
    private typealias Choice = PayFactorsDraft.Eligibility
    @Binding var row: PayFactorsDraft.Row
    let coverage: IntervalSet

    var body: some View {
        switch row.key {
        case .quantity(let code):
            Text(verbatim: code).font(Mono.action)
            MonoField("Фактическая выработка", text: $row.actual).keyboardType(.decimalPad)
            MonoField("Ожидаемая дополнительная выработка", text: $row.future).keyboardType(.decimalPad)
        case .units(let code):
            Text(verbatim: code).font(Mono.action)
            MonoField("Заработано единиц", text: $row.actual).keyboardType(.numberPad)
            MonoField("Ожидается ещё единиц", text: $row.future).keyboardType(.numberPad)
            Text("Считайте части одной оплачиваемой смены один раз. При смене ставки отнесите единицу только к одной версии.")
                .font(Mono.detail)
        case .share(let measure):
            Text(PayDraftBasis(.proportion(measure)).editorTitle).font(Mono.action)
            if case let .custom(name) = measure { Text(verbatim: name) }
            MonoField(row.key.isHours ? "Фактические часы" : "Выполнено", text: $row.actual).keyboardType(.decimalPad)
            MonoField("Ожидаемый итог вместе с фактом", text: $row.future).keyboardType(.decimalPad)
            MonoField(row.key.isHours ? "Норма часов" : "Норма за период", text: $row.target).keyboardType(.decimalPad)
        case .eligibility(let mark):
            if mark == .overtime { Text("Сверхурочные").font(Mono.action) }
            if case .custom(let name) = mark { Text(verbatim: name).font(Mono.action) }
            eligibility(mark)
        }
    }

    @ViewBuilder private func eligibility(_ mark: PayMark) -> some View {
        Picker("Подходящее время", selection: $row.mode) {
            Text("Выберите").tag(Choice?.none)
            Text("Нет таких часов").tag(Optional(Choice.none))
            Text("Весь интервал").tag(Optional(Choice.entire))
            Text("Задать интервалы").tag(Optional(Choice.windows))
            if mark == .overtime {
                Text("Сверх порога за период").tag(Optional(Choice.after))
            }
        }
        if row.mode == .after {
            MonoField("Порог в оплачиваемых часах", text: $row.actual).keyboardType(.decimalPad)
            Text("Порог действует в пределах версии и расчётного периода. Неоплачиваемые перерывы не учитываются.")
                .font(Mono.detail)
        }
        if row.mode == .windows {
            if row.periods.contains(where: { part in
                guard let span = WorkInterval(start: part.start, end: part.end) else { return true }
                return coverage.clipped(to: span).spans != [span]
            }) {
                MonoWarning("За границами версии часы не учитываются. Сохранённый интервал можно оставить. Новый интервал должен помещаться в версию.")
            }
            ForEach($row.periods) { $part in
                let id = part.id
                DatePicker("Начало", selection: $part.start)
                DatePicker("Окончание", selection: $part.end)
                Button("Убрать интервал", role: .destructive) { row.periods.removeAll { $0.id == id } }
                    .buttonStyle(.borderless)
            }
            Button("Добавить интервал", systemImage: "plus") {
                if let first = coverage.spans.first {
                    row.periods.append(.init(start: first.start, end: first.end))
                }
            }.buttonStyle(.borderless)
        }
    }
}

struct PayAmountRow: View {
    let title: LocalizedStringKey
    let amount: PayMoney?

    init(_ title: LocalizedStringKey, _ amount: PayMoney?) {
        self.title = title
        self.amount = amount
    }

    var body: some View {
        LabeledContent(title) {
            if let amount {
                Text(amount.amount.decimal, format: .currency(code: amount.currency.code).precision(.fractionLength(0...8)))
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Недостаточно данных")
            }
        }
    }
}
