import SwiftUI

struct PayReceiptSheet: View {
    let profileName: String
    let zone: String
    let currency: PayCurrency
    let periods: [PayPeriodOption]
    let save: @MainActor (PaySettlement.Payment, Date, String) async -> LocalizedStringKey?

    var body: some View {
        PayPostingEditor(mode: .receipt, scope: PayPostingScope(
            profileName: profileName, zone: zone, currency: currency, periods: periods
        )) { result in
            guard case let .receipt(payment, date, purpose, _) = result else {
                return PayPostingIssue.invalidMode.message
            }
            return await save(payment, date, purpose)
        }
    }
}

struct PayAdjustmentSheet: View {
    let profileName: String
    let zone: String
    let currency: PayCurrency
    let periods: [PayPeriodOption]
    let save: @MainActor (PaySettlement.Adjustment, Date) async -> LocalizedStringKey?

    var body: some View {
        PayPostingEditor(mode: .adjustment, scope: PayPostingScope(
            profileName: profileName, zone: zone, currency: currency, periods: periods
        )) { result in
            guard case let .adjustment(adjustment, date) = result else {
                return PayPostingIssue.invalidMode.message
            }
            return await save(adjustment, date)
        }
    }
}

private enum PostingFocus: Hashable {
    case amount, note, allocation(UUID)
}

private struct PayPostingEditor: View {
    private struct Removal {
        let row: PayPostingDraft.Allocation
        let position: Int
        let detail: String
    }

    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var scheme
    @State private var removal: Removal?
    let mode: PayPostingDraft.Mode
    let scope: PayPostingScope
    let save: @MainActor (PayPostingDraft.Review) async -> LocalizedStringKey?
    @State private var initialScope: PayPostingScope
    @State private var initial: PayPostingDraft
    @State private var draft: PayPostingDraft
    @State private var reviewed: PayPostingDraft.Review?
    @FocusState private var focus: PostingFocus?

    init(mode: PayPostingDraft.Mode, scope: PayPostingScope,
         save: @escaping @MainActor (PayPostingDraft.Review) async -> LocalizedStringKey?) {
        self.mode = mode
        self.scope = scope
        self.save = save
        let blank = PayPostingDraft(mode: mode)
        _initialScope = State(initialValue: scope)
        _initial = State(initialValue: blank)
        _draft = State(initialValue: blank)
    }

    private var isReceipt: Bool { draft.mode == .receipt }
    private var conflict: Bool { mode != draft.mode || scope != initialScope }

    var body: some View {
        ScrollViewReader { scroll in
            editor
                .task(id: focus) { @MainActor in
                    guard let target = focus else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard target == focus, !Task.isCancelled else { return }
                    scroll.scrollTo(target, anchor: .center)
                }
        }
    }

    private var editor: some View {
        let result = Result { try draft.review(in: initialScope, now: .now) }
        let value = try? result.get()
        let valid = !conflict && value != nil && reviewed == value
        return MonoEditorSheet(isReceipt ? "Полученная выплата" : "Разовая корректировка",
                               hasChanges: draft != initial, isValid: valid,
                               keyboardDone: { focus = nil }, save: commit) {
            Section {
                MonoRow(title: Text(verbatim: initialScope.profileName), symbol: "briefcase",
                        detail: Text(verbatim: initialScope.currency.code + " · " + initialScope.zone))
                if conflict { MonoWarning(PayEntryCopy.conflict) }
                if !initialScope.validOptions { MonoWarning(PayPostingIssue.periods.message) }
                if isReceipt {
                    Text("Укажите полученную сумму, в том числе аванс. Распределённая часть уменьшает остаток к выплате и не меняет начисления.")
                        .font(Mono.detail)
                } else {
                    Text("Корректировка применяется только к выбранному периоду. Факты работы и выплаты сохраняются.")
                        .font(Mono.detail)
                }
            }
            operation
            PostingTimeFields(when: $draft.when, zone: initialScope.zone, isReceipt: isReceipt)
            if isReceipt && initialScope.validOptions { distribution }
            switch result {
            case .success(let preview):
                PayPostingReview(result: preview, scope: initialScope, reviewed: $reviewed)
            case .failure(let error):
                Section("Проверка") { MonoNotice(.info, PayEntryCopy.message(error)) }
            }
        }
        .onChange(of: draft) { reviewed = nil }
        .onChange(of: conflict) { reviewed = nil }
        .alert("Убрать часть выплаты?", isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { request in
            Button("Убрать", role: .destructive) {
                // A delayed confirmation must still refer to the same row and values.
                let index = request.position - 1
                guard draft.allocations.indices.contains(index),
                      draft.allocations[index] == request.row else { return }
                reviewed = nil
                draft.allocations.remove(at: index)
            }
            Button("Отмена", role: .cancel) {}
        } message: { request in
            Text("Часть \(request.position) — \(request.detail). Общая сумма выплаты не изменится.")
        }
    }

    private var operation: some View {
        let title: LocalizedStringKey = isReceipt ? "Выплата" : "Корректировка"
        return Section(title) {
            if !isReceipt {
                if initialScope.validOptions && !initialScope.periods.isEmpty {
                    PayTargetPicker(selection: $draft.target, periods: initialScope.periods)
                } else if initialScope.periods.isEmpty {
                    MonoWarning("Для корректировки нужен сохранённый расчётный период.")
                }
                Picker("Вид корректировки", selection: $draft.direction) {
                    Text("Выберите").tag(PaySettlement.Adjustment.Direction?.none)
                    ForEach(PaySettlement.Adjustment.Direction.options, id: \.self) { direction in
                        Text(direction.caption).tag(Optional(direction))
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("adjustment.direction")
            }
            PayAmountField(title: "Сумма", text: $draft.amount, inputID: "posting.amount")
                .focused($focus, equals: .amount)
                .id(PostingFocus.amount)
            PayEditorField(isReceipt ? "Назначение выплаты" : "Основание корректировки", text: $draft.note,
                      issue: draft.note.isEmpty || draft.note.hasPayReason ? nil :
                        (isReceipt ? PayPostingIssue.purpose.message : PayPostingIssue.reason.message),
                      inputID: "posting.note")
                .focused($focus, equals: .note)
                .id(PostingFocus.note)
        }
    }

    private var distribution: some View {
        Section {
            if initialScope.periods.isEmpty {
                Text("Периодов пока нет. Сумма останется без распределения.")
            } else {
                ForEach($draft.allocations) { $row in
                    if let index = draft.allocations.firstIndex(where: { $0.id == row.id }) {
                        allocation($row, position: index + 1)
                    }
                }
                if draft.allocations.count < initialScope.periods.count {
                    Button("Добавить период", systemImage: "plus") {
                        draft.allocations.append(.init())
                    }
                    .accessibilityIdentifier("receipt.allocate")
                    .frame(minHeight: Mono.minimumTarget)
                }
            }
        } header: {
            Text("Распределение по периодам")
        } footer: {
            Text("В остатке каждого периода учитывается только отнесённая к нему часть выплаты.")
        }
    }

    @ViewBuilder private func allocation(_ binding: Binding<PayPostingDraft.Allocation>, position: Int) -> some View {
        let row = binding.wrappedValue
        let split = draft.allocations.count > 1
        let periodTitle: LocalizedStringKey = split ? "Период для части \(position)" : "Расчётный период"
        let amountTitle: LocalizedStringKey = split ? "Сумма части \(position)" : "Сумма за период"
        let detail = allocationDetail(row)
        PayTargetPicker(selection: binding.period, periods: initialScope.periods, title: periodTitle)
        PayAmountField(title: amountTitle, text: binding.amount, inputID: "posting.part." + row.id.uuidString)
            .focused($focus, equals: .allocation(row.id))
            .id(PostingFocus.allocation(row.id))
        if let selected = row.period, draft.allocations.contains(where: {
            $0.id != row.id && $0.period == selected
        }) {
            MonoWarning(PayPostingIssue.duplicatedPeriod.message)
        }
        Button(role: .destructive) {
            focus = nil
            removal = Removal(row: row, position: position, detail: detail)
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Label("Убрать часть \(position)", systemImage: "trash")
                    .foregroundStyle(Mono.Status.error.color(in: scheme))
                Text(verbatim: detail)
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(Text("Убрать часть \(position) — \(detail)"))
        .accessibilityIdentifier("posting.part.remove." + row.id.uuidString)
    }

    private func allocationDetail(_ row: PayPostingDraft.Allocation) -> String {
        let period = initialScope.periods.first { $0.id == row.period }?.title
            ?? String(localized: "Период не выбран", locale: locale)
        let amount: String
        if let value = try? PayPostingDraft.positive(row.amount) {
            amount = PayEntryDisplay.amount(PayMoney(amount: value, currency: initialScope.currency), locale: locale)
        } else if row.amount.isEmpty {
            amount = String(localized: "Сумма не указана", locale: locale)
        } else {
            amount = String(localized: "Проверьте сумму", locale: locale)
        }
        return period + " · " + amount
    }

    private func commit() async -> LocalizedStringKey? {
        guard !conflict else { return PayEntryCopy.conflict }
        do {
            let latest = try draft.review(in: initialScope, now: .now)
            guard reviewed == latest else { return "Сверьте операцию перед сохранением." }
            return await save(latest)
        } catch { return PayEntryCopy.message(error) }
    }
}

private struct PostingTimeFields: View {
    @Binding var when: PayPostingTime
    let zone: String
    let isReceipt: Bool

    var body: some View {
        let title: LocalizedStringKey = isReceipt ? "Дата получения" : "Дата корректировки"
        Section(title) {
            if !TimeZone.supportsWorkIdentifier(zone) {
                MonoWarning(PayPostingIssue.zone.message)
            } else if when.day == nil && when.time == nil {
                Button("Указать текущую дату и время", systemImage: "clock") {
                    let now = Date.now
                    if let clock = try? PayPostingTime.clock(zone) {
                        when.day = clock.localDay(containing: now)
                        when.time = clock.wallTime(at: now)
                    }
                }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityIdentifier("posting.now")
                Text("После выбора можно изменить дату и время.").font(Mono.detail)
            } else {
                PayDayField(title: "Дата", day: $when.day, zone: zone)
                PayWallField(title: "Время", time: $when.time, zone: zone)
                if let tz = TimeZone(identifier: zone), let options = try? when.choices(in: zone),
                   let second = options.secondOccurrence {
                    MonoWarning(PayPostingIssue.fold.message)
                    Picker("Смещение от UTC", selection: $when.occurrence) {
                        Text("Выберите").tag(PayPostingTime.Occurrence?.none)
                        PayEventText(instant: options.date, zone: tz).tag(Optional(PayPostingTime.Occurrence.earlier))
                        PayEventText(instant: second, zone: tz).tag(Optional(PayPostingTime.Occurrence.later))
                    }.pickerStyle(.inline)
                } else if let issue {
                    MonoWarning(issue)
                }
            }
        }
    }

    private var issue: LocalizedStringKey? {
        do {
            _ = try when.instant(in: zone, now: .now)
            return nil
        } catch { return PayEntryCopy.message(error) }
    }
}

private struct PayAmountField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var inputID: String? = nil

    var body: some View {
        let valid = text.isEmpty || (try? PayPostingDraft.positive(text)) != nil
        PayEditorField(title, text: $text, issue: valid ? nil : PayPostingIssue.amount.message, inputID: inputID)
            .keyboardType(.decimalPad)
    }
}

private struct PayTargetPicker: View {
    @Binding var selection: UUID?
    let periods: [PayPeriodOption]
    var title: LocalizedStringKey = "Расчётный период"

    var body: some View {
        Picker(title, selection: $selection) {
            Text("Выберите").tag(UUID?.none)
            ForEach(periods) { choice in
                Text(verbatim: choice.title).tag(Optional(choice.id))
            }
        }
        .pickerStyle(.navigationLink)
        .accessibilityIdentifier("posting.period")
    }
}

extension PaySettlement.Adjustment.Direction {
    static var options: [Self] { [.increaseGross, .reduceGross, .increaseDeduction, .refundDeduction] }

    var caption: LocalizedStringKey {
        switch self {
        case .increaseGross: "Увеличить начисление"
        case .reduceGross: "Уменьшить начисление"
        case .increaseDeduction: "Увеличить удержание"
        case .refundDeduction: "Вернуть удержание"
        }
    }

    var consequence: LocalizedStringKey {
        switch self {
        case .increaseGross, .refundDeduction: "При полном расчёте сумма на руки увеличится."
        case .reduceGross, .increaseDeduction: "При полном расчёте сумма на руки уменьшится."
        }
    }
}

private struct PayPostingReview: View {
    let result: PayPostingDraft.Review
    let scope: PayPostingScope
    @Binding var reviewed: PayPostingDraft.Review?

    var body: some View {
        Section("Проверка перед сохранением") {
            Text(verbatim: scope.profileName).font(Mono.action)
            switch result {
            case let .receipt(payment, date, purpose, rest):
                amount(payment.amount, at: date)
                PayReviewLine("Назначение выплаты") { Text(verbatim: purpose) }
                ForEach(scope.periods.filter { payment.allocations[$0.id] != nil }) { option in
                    if let portion = payment.allocations[option.id] {
                        PayReviewLine(verbatim: option.title) {
                            PayOperationAmount(money: PayMoney(amount: portion, currency: scope.currency))
                        }
                    }
                }
                PayReviewLine("Не распределено") {
                    PayOperationAmount(money: PayMoney(amount: rest, currency: scope.currency))
                }
                    .accessibilityIdentifier("posting.unallocated")
                if rest.decimal > 0 {
                    MonoWarning("Эта часть выплаты не уменьшит остаток ни одного периода.")
                }
            case let .adjustment(row, date):
                if let option = scope.periods.first(where: { $0.id == row.period }) {
                    PayReviewLine("Расчётный период") { Text(verbatim: option.title).font(Mono.action) }
                }
                PayReviewLine("Вид корректировки") { Text(row.direction.caption) }
                amount(row.amount, at: date)
                Text(row.direction.consequence)
                PayReviewLine("Основание корректировки") { Text(verbatim: row.reason) }
            }
            Toggle("Подтверждаю данные операции", isOn: Binding(
                get: { reviewed == result }, set: { reviewed = $0 ? result : nil }
            )).accessibilityIdentifier("posting.confirm")
        }
    }

    @ViewBuilder private func amount(_ money: PayMoney, at date: Date) -> some View {
        PayReviewLine("Сумма") { PayOperationAmount(money: money).font(Mono.figure) }
        if let zone = TimeZone(identifier: scope.zone) {
            PayEventText(instant: date, zone: zone)
        }
    }
}
