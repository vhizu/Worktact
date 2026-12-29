import SwiftUI

struct PayFutureSummary: View {
    let version: PayTimeline.Version

    var body: some View {
        let draft = PayVersionDraft(zone: version.zone, currencyCode: nil, source: version,
                                    now: version.effective, replacingFuture: true)
        let labels = draft.componentLabels
        DisclosureGroup {
            components("Основная оплата", draft.bases, labels)
            components("Надбавки", draft.additions, labels)
            components("Удержания", draft.deductions, labels)
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                PayEventText(instant: version.effective, zone: TimeZone(identifier: version.zone) ?? .gmt)
                    .font(Mono.action)
                Text(verbatim: version.zone + " · " + version.rules.currency.code)
                    .font(Mono.detail).foregroundStyle(Mono.muted)
                Text(verbatim: version.labels.map { labels.titles[$0.component] ?? $0.text }.joined(separator: " · "))
            }.fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func components(_ title: LocalizedStringKey, _ rows: [PayComponentDraft],
                                         _ labels: PayComponentLabels) -> some View {
        if !rows.isEmpty {
            Text(title).font(Mono.action)
            ForEach(rows) { row in
                PayComponentSummary(row: row, currency: version.rules.currency.code, labels: labels)
            }
        }
    }
}

struct PayFutureDetails: View {
    let review: PayFutureReview
    @Binding var consent: PayFutureConsent

    var body: some View {
        let target = review.change.target
        let zone = TimeZone(identifier: target.zone) ?? .gmt
        Section("Что изменится") {
            PayReviewLine("Расчёт на момент") { PayEventText(instant: review.asOf, zone: zone) }
            PayReviewLine("Прежнее начало") { PayEventText(instant: target.effective, zone: zone) }
            if let replacement = review.change.replacement {
                Text("Новая версия").font(Mono.action)
                PayFutureSummary(version: replacement)
            }
            if review.change.replacement?.effective != target.effective {
                if let previous = review.previous {
                    Text("Предыдущая версия продолжит действовать до начала следующих правил.")
                    PayFutureSummary(version: previous)
                } else if review.change.replacement == nil && review.next == nil {
                    MonoWarning("После отмены в профиле не останется правил оплаты.")
                } else {
                    MonoWarning("До начала первой версии нет ставки для расчёта.")
                }
            }
            if let next = review.next {
                PayReviewLine("Следующая версия без изменений") { PayEventText(instant: next.effective, zone: zone) }
            } else {
                Text("Более поздних версий нет.")
            }
            Text("Прошлые смены, выплаты и корректировки сохранятся. Время делится на границе версий. Фиксированная сумма за период зависит от правил на дату начисления.")
                .font(Mono.detail)
        }
        Section("Сравнение прогнозов") {
            if review.impacts.isEmpty {
                MonoWarning("Нет расчётного периода, пересекающегося с изменением. Сравнение сумм недоступно.")
            } else {
                Text("Показаны затронутые периоды на границах версий, текущий и открытый периоды, а также периоды с операциями. Прочие будущие периоды не показаны. Суммы разных календарей не складываются.")
                    .font(Mono.detail)
                ForEach(review.impacts) { impact in PayFuturePeriod(impact: impact) }
            }
        }
        Section("Подтверждение") {
            if review.availabilityChanged {
                MonoWarning("До начала первой ставки сумма может быть нулевой или неопределённой. Изменится доступность итога и остатка. Выплаты и корректировки сохранятся.")
                Toggle("Проверены начисления и остаток", isOn: $consent.availability)
                    .accessibilityIdentifier("pay.future.availability")
            }
            if review.hasInputs {
                MonoWarning("Данные отменяемой версии останутся в истории и не перенесутся. Данные предыдущей версии применяются в новых границах. Проверьте выработку, единицы и условия доплат.")
                Toggle("Связанные данные проверены", isOn: $consent.inputs)
                    .accessibilityIdentifier("pay.future.inputs")
            }
            if review.incomplete {
                MonoWarning("Часть сумм не определена. После сохранения может потребоваться повторный ввод данных.")
                Toggle("Принимаю неполный расчёт", isOn: $consent.incomplete)
                    .accessibilityIdentifier("pay.future.incomplete")
            }
            if review.ongoing {
                MonoWarning("Смена продолжается. Сравнение показано на момент проверки. До сохранения сумма за отработанное время может вырасти.")
                Toggle("Учитываю время работы до сохранения", isOn: $consent.ongoing)
                    .accessibilityIdentifier("pay.future.ongoing")
            }
            let title: LocalizedStringKey = review.change.replacement == nil
                ? "Подтверждаю отмену этой версии" : "Подтверждаю замену этой версии"
            Toggle(title, isOn: $consent.confirmed)
                .accessibilityIdentifier("pay.future.confirm")
        }
    }
}

struct PayFuturePeriod: View {
    let impact: PayFutureReview.Impact

    var body: some View {
        DisclosureGroup {
            amounts("До изменения", impact.before, impact.earnedBefore)
            amounts("После изменения", impact.after, impact.earnedAfter)
            PayAmountRow("Выплачено за период", impact.earnedBefore.paid)
            if impact.adjustments > 0 {
                MonoValueLine("Разовые корректировки", value: String(impact.adjustments))
            }
            fields("Данные отменяемой версии", impact.retiredInputs)
            fields("Данные предыдущей версии", impact.predecessorInputs)
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.small) {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        PayDateText(day: impact.id.first)
                        Text(verbatim: "–")
                        PayDateText(day: impact.last)
                    }.fixedSize()
                    VStack(alignment: .leading) {
                        PayDateText(day: impact.id.first)
                        PayDateText(day: impact.last)
                    }
                }.font(Mono.action)
                Text(verbatim: "№ " + String(impact.calendarNumber) + " · " + impact.zone + " · " + impact.id.currency)
                    .font(Mono.detail).foregroundStyle(Mono.muted)
                if !impact.retiredInputs.isEmpty || !impact.predecessorInputs.isEmpty {
                    Label("Есть связанные данные", systemImage: "exclamationmark.circle")
                        .font(Mono.detail)
                }
            }.fixedSize(horizontal: false, vertical: true)
        }
        PayAmountRow("Прогноз на руки до изменения", impact.before?.net)
            .accessibilityIdentifier("pay.future.before")
        PayAmountRow("Прогноз на руки после изменения", impact.after?.net)
            .accessibilityIdentifier("pay.future.after")
        ForEach(Array(impact.unresolved.enumerated()), id: \.offset) { _, issue in
            PayOverlapNotice(conflict: issue.conflict)
            PayReviewLine("Начало действия") {
                PayEventText(instant: issue.effective, zone: TimeZone(identifier: issue.zone) ?? .gmt)
            }
        }
    }

    @ViewBuilder private func amounts(_ title: LocalizedStringKey, _ forecast: PaySettlement?,
                                      _ earned: PaySettlement) -> some View {
        Text(title).font(Mono.action)
        PayAmountRow("Начислено до удержаний", earned.gross)
        PayAmountRow("Остаток к выплате", earned.balance)
        PayAmountRow("Прогноз до удержаний с учётом факта", forecast?.gross)
        PayAmountRow("Прогноз удержаний", forecast?.deductions)
        PayAmountRow("Прогноз на руки", forecast?.net)
    }

    @ViewBuilder private func fields(_ title: LocalizedStringKey, _ items: [PayInputs.Input]) -> some View {
        if !items.isEmpty {
            DisclosureGroup(title) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, field in PayCorrectionPriorInput(input: field) }
            }
        }
    }
}
