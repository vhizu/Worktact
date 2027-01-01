import SwiftUI
import UIKit

/// Inputs are deliberately separate from the rule editor's disposable sample.
struct PayFactorsSheet: View {
    @Environment(\.regionalDisplay) private var region
    let profile: String
    let title: String
    let page: PayPage
    let read: PayCorrectionRead
    let save: PayEditorSave
    @State private var draft: PayFactorsDraft
    @State private var initial: PayFactorsDraft
    @State private var preview: Preview?
    @State private var error: LocalizedStringKey?
    @State private var conflicts: [String] = []
    @State private var confirmed = false
    @State private var allowAccrual = false
    @State private var calculating = false
    private enum ReviewFailure: Error { case read }

    struct Preview: Sendable {
        let event: PayEvent
        let revision: PayRevision
        let consent: PayFactorReview
        let before: PayProjection
        let result: PayProjection
    }

    init(profile: String, title: String, draft: PayFactorsDraft,
         page: PayPage, read: @escaping PayCorrectionRead, save: @escaping PayEditorSave) {
        self.profile = profile
        self.title = title
        self.page = page
        self.read = read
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
                    Text(verbatim: region.interval(span, zone: draft.version.zone, exact: true))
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
                    .accessibilityIdentifier("pay.inputs.calculate")
                if calculating { ProgressView() }
                if let error { MonoWarning(error) }
                ForEach(Array(conflicts.enumerated()), id: \.offset) { _, name in
                    Text(verbatim: name).font(Mono.action)
                }
                if let preview {
                    let next = preview.result
                    PayReviewLine("Расчёт на момент") {
                        PayEventText(instant: preview.consent.asOf, zone: TimeZone(identifier: draft.version.zone) ?? .gmt)
                    }
                    .accessibilityIdentifier("pay.inputs.instant")
                    ForEach(Array(next.conflicts.enumerated()), id: \.offset) { _, conflict in
                        PayOverlapNotice(conflict: conflict)
                    }
                    amounts("До изменения", preview.before, id: "before")
                    amounts("После изменения", next, id: "after")
                    if preview.consent.active {
                        Toggle("Учитывать продолжение смены до сохранения", isOn: $allowAccrual)
                            .accessibilityIdentifier("pay.inputs.accrual")
                            .onChange(of: allowAccrual) { _, _ in confirmed = false }
                        Text("Суммы могут измениться с ходом смены. Новая доплата или изменение направления расчёта потребует повторной проверки.")
                            .font(Mono.detail)
                    }
                    Toggle("Подтверждаю изменения расчёта за этот период", isOn: $confirmed)
                        .accessibilityIdentifier("pay.inputs.confirm")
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

    @ViewBuilder private func amounts(_ title: LocalizedStringKey, _ value: PayProjection, id: String) -> some View {
        Text(title).font(Mono.action)
        PayAmountRow("Начислено до удержаний", value.actual.settlement.gross)
            .accessibilityIdentifier("pay.inputs.\(id).gross")
        PayAmountRow("Удержано", value.actual.settlement.deductions)
            .accessibilityIdentifier("pay.inputs.\(id).deductions")
        PayAmountRow("Ожидается на руки", value.actual.settlement.net)
            .accessibilityIdentifier("pay.inputs.\(id).net")
        PayAmountRow("Прогноз до удержаний с учётом факта", value.combined?.settlement.gross)
            .accessibilityIdentifier("pay.inputs.\(id).forecast")
        PayAmountRow("Прогноз удержаний", value.combined?.settlement.deductions)
            .accessibilityIdentifier("pay.inputs.\(id).forecastDeductions")
        PayAmountRow("Прогноз на руки", value.combined?.settlement.net)
            .accessibilityIdentifier("pay.inputs.\(id).forecastNet")
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func check() {
        dismissKeyboard()
        let current = draft
        let original = page
        let reader = read
        calculating = true
        allowAccrual = false
        preview = nil
        error = nil
        conflicts = []
        confirmed = false
        Task {
            defer { calculating = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    let values = try current.validated()
                    let page: PayPage
                    do { page = try await PayEditorRetry(original: original).forReview(read: reader) }
                    catch PayEditorRetry.Issue.stale { throw PayEditorRetry.Issue.stale }
                    catch { throw ReviewFailure.read }
                    let event = try page.factors(values)
                    let before = try page.projection(diagnoseOverlaps: true)
                    let checked = try page.projection(adding: event, diagnoseOverlaps: true)
                    let consent = try PayFactorReview(event: event, before: before, after: checked, at: page.now, work: page.work)
                    return Preview(event: event, revision: page.revision, consent: consent, before: before, result: checked)
                }.value
                if draft == current { preview = result }
            } catch PayEditorRetry.Issue.stale {
                if draft == current { self.error = PayEntryCopy.conflict }
            } catch ReviewFailure.read {
                if draft == current { self.error = "Не удалось открыть период. Выберите актуальные условия и повторите попытку." }
            } catch PayError.overlappingPremiums(let ids) {
                if draft == current {
                    self.error = "На одни часы претендуют несколько надбавок. Измените условия или порядок совмещения."
                    let titles = draft.version.componentTitles
                    conflicts = ids.compactMap { titles[$0] }
                }
            } catch PayError.negativeBasis(let id) {
                if draft == current {
                    self.error = "Удержания превысили начисления. Процент от отрицательного остатка не рассчитывается."
                    conflicts = [draft.version.componentTitles[id]].compactMap { $0 }
                }
            } catch {
                if draft == current { self.error = "Проверьте числа, доли и границы интервалов. Начисления не изменены." }
            }
        }
    }

    private func commit() async -> LocalizedStringKey? {
        guard confirmed, let preview else { return "Проверьте расчёт перед сохранением." }
        do {
            let latest = try await PayEditorRetry(original: page).forReview(read: read)
            guard latest.revision == preview.revision, self.preview?.event == preview.event, confirmed else {
                throw PayCorrectionIssue.stale
            }
            let event = preview.event
            let stamped = PayEvent(id: event.id, profile: event.profile, recorded: .now, entry: event.entry)
            var consent = preview.consent
            consent.allowAccrual = allowAccrual
            var expected = preview.revision
            expected.factorReview = consent
            let failure = await save(stamped, expected)
            if failure == nil { return nil }
            self.preview = nil
            confirmed = false
            return failure
        } catch {
            self.preview = nil
            confirmed = false
            return PayCorrectionCopy.message(error)
        }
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
            PayEditorField("Фактическая выработка", text: $row.actual).keyboardType(.decimalPad)
            PayEditorField("Ожидаемая дополнительная выработка", text: $row.future).keyboardType(.decimalPad)
        case .units(let code):
            Text(verbatim: code).font(Mono.action)
            PayEditorField("Заработано единиц", text: $row.actual).keyboardType(.numberPad)
            PayEditorField("Ожидается ещё единиц", text: $row.future).keyboardType(.numberPad)
            Text("Считайте части одной оплачиваемой смены один раз. При смене ставки отнесите единицу только к одной версии.")
                .font(Mono.detail)
        case .share(let measure):
            Text(PayDraftBasis(.proportion(measure)).editorTitle).font(Mono.action)
            if case let .custom(name) = measure { Text(verbatim: name) }
            PayEditorField(row.key.isHours ? "Фактические часы" : "Выполнено", text: $row.actual).keyboardType(.decimalPad)
            PayEditorField("Ожидаемый итог вместе с фактом", text: $row.future).keyboardType(.decimalPad)
            PayEditorField(row.key.isHours ? "Норма часов" : "Норма за период", text: $row.target).keyboardType(.decimalPad)
        case .eligibility(let mark):
            markTitle(mark).font(Mono.action)
            eligibility(mark)
        }
    }

    private func markTitle(_ mark: PayMark) -> Text {
        switch mark {
        case .overtime: Text("Сверхурочные")
        case .night: Text("Ночные часы")
        case .specialDay: Text("Особые дни")
        case .custom(let name): Text("Код условия — \(name)")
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
        .accessibilityLabel(Text("Подходящее время — \(markTitle(mark))"))
        if row.mode == .after {
            PayEditorField("Порог в оплачиваемых часах", text: $row.actual).keyboardType(.decimalPad)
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
                if let index = row.periods.firstIndex(where: { $0.id == part.id }) {
                    FactorPeriod(part: $part, position: index + 1, name: markTitle(mark)) { selected in
                        row.removeWindow(selected, at: index, for: mark)
                    }
                }
            }
            Button("Добавить интервал", systemImage: "plus") {
                if let first = coverage.spans.first {
                    row.periods.append(.init(start: first.start, end: first.end))
                }
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(Text("Добавить интервал — \(markTitle(mark))"))
        }
    }
}

private struct FactorPeriod: View {
    @Binding var part: PayFactorsDraft.Range
    let position: Int
    let name: Text
    let remove: (PayFactorsDraft.Range) -> Void
    @State private var pending: PayFactorsDraft.Range?

    var body: some View {
        Text("Интервал \(position)").font(Mono.action)
        DatePicker("Начало", selection: $part.start)
            .accessibilityLabel(Text("Начало интервала \(position) — \(name)"))
        DatePicker("Окончание", selection: $part.end)
            .accessibilityLabel(Text("Окончание интервала \(position) — \(name)"))
        Button("Убрать интервал \(position)", role: .destructive) { pending = part }
            .buttonStyle(.borderless)
            .frame(minHeight: Mono.minimumTarget)
            .accessibilityLabel(Text("Убрать интервал \(position) — \(name)"))
            .confirmationDialog("Убрать интервал \(position)?", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { selected in
                Button("Убрать", role: .destructive) { remove(selected) }
                Button("Отмена", role: .cancel) {}
            } message: { _ in
                name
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
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
