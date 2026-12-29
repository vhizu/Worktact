import SwiftUI

struct PayCorrectionDetails: View {
    let review: PayCorrectionReview
    @Binding var consent: PayCorrectionConsent

    var body: some View {
        Section("Что изменится") {
            if let zone = TimeZone(identifier: review.replacement.zone) {
                PayReviewLine("Начало действия") { PayEventText(instant: review.replacement.effective, zone: zone) }
                PayReviewLine("Расчёт на момент") { PayEventText(instant: review.asOf, zone: zone) }
            }
            PayReviewLine("Причина исправления") { Text(verbatim: review.draft.reason) }
            MonoValueLine("Проверено периодов по валютам", value: String(review.impacts.count))
            Text("Показаны прошедшие периоды, открытый период и будущие периоды с операциями. Разные календари могут охватывать одни и те же смены. Суммы между ними не складываются.")
                .font(Mono.detail)
            ForEach(review.impacts) { impact in
                PayCorrectionPeriodView(impact: impact)
            }
        }
        Section("Подтверждение исправления") {
            if review.hasConflicts {
                MonoWarning("Из-за прежних правил часть сумм не удалось рассчитать. Неизвестные суммы оставлены без значения.")
                Toggle("Проверены периоды с ошибками расчёта", isOn: $consent.unavailableTotals)
                    .accessibilityIdentifier("pay.correction.overlap")
            }
            if review.ongoing {
                MonoWarning("Смена продолжается. Сравнение показано на момент проверки. До сохранения сумма за отработанное время может вырасти.")
                Toggle("Учитываю время работы до сохранения", isOn: $consent.ongoingWork)
                    .accessibilityIdentifier("pay.correction.ongoing")
            }
            if review.hasInputs {
                MonoWarning("Выработка, единицы, доли и условия доплат связаны с прежней версией. Они останутся в истории. Для новой версии их нужно указать заново.")
                Toggle("Учитываю необходимость повторного ввода", isOn: $consent.previousInputs)
                    .accessibilityIdentifier("pay.correction.inputs")
            }
            if review.hasAmounts {
                MonoWarning("Расчётные суммы и остаток могут измениться. Записанные выплаты и разовые корректировки сохранятся.")
                Toggle("Суммы и операции проверены", isOn: $consent.previousAmounts)
                    .accessibilityIdentifier("pay.correction.amounts")
            }
            if review.incomplete {
                MonoWarning("После исправления некоторые суммы останутся неопределёнными или станут недоступны до заполнения данных.")
                Toggle("Принимаю неполный расчёт", isOn: $consent.incomplete)
                    .accessibilityIdentifier("pay.correction.incomplete")
            }
            Toggle("Подтверждаю пересчёт прошлых начислений", isOn: $consent.changeHistory)
                .accessibilityIdentifier("pay.correction.confirm")
        }
    }
}

private struct PayCorrectionPeriodView: View {
    let impact: PayCorrectionReview.Impact

    var body: some View {
        DisclosureGroup {
            amounts("До исправления", impact.before)
            amounts("После исправления", impact.after)
            if !impact.previousInputs.isEmpty {
                DisclosureGroup("Данные прежней версии") {
                    ForEach(Array(impact.previousInputs.enumerated()), id: \.offset) { _, field in
                        PayCorrectionPriorInput(input: field)
                    }
                }
            }
            if impact.adjustments > 0 {
                MonoValueLine("Разовые корректировки", value: String(impact.adjustments))
            }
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
                PayAmountRow("Начислено раньше", impact.before.actual.gross)
                PayAmountRow("Будет начислено", impact.after.actual.gross)
                if !impact.previousInputs.isEmpty {
                    Label("Есть данные прежней версии", systemImage: "exclamationmark.circle")
                        .font(Mono.detail)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func amounts(_ title: LocalizedStringKey, _ sums: PayCorrectionReview.Amounts) -> some View {
        Text(title).font(Mono.action).accessibilityAddTraits(.isHeader)
        ForEach(Array(sums.conflicts.enumerated()), id: \.offset) { _, issue in
            PayOverlapNotice(conflict: issue)
        }
        if sums.uncovered { MonoWarning("Для части отработанного времени нет правил оплаты.") }
        PayReviewLine("Оплачиваемое время") {
            Text(Duration.milliseconds(sums.milliseconds),
                 format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
        }
        PayAmountRow("Начислено до удержаний", sums.actual.gross)
        PayAmountRow("Удержано", sums.actual.deductions)
        PayAmountRow("Ожидается на руки", sums.actual.net)
        PayAmountRow("Выплачено за период", sums.actual.paid)
        PayAmountRow("Остаток к выплате", sums.actual.balance)
        if let forecast = sums.forecast {
            PayAmountRow("Прогноз до удержаний с учётом факта", forecast.gross)
            PayAmountRow("Прогноз удержаний", forecast.deductions)
            PayAmountRow("Прогноз на руки", forecast.net)
        }
        if !sums.estimates.isEmpty {
            DisclosureGroup("Состав начислений") {
                ForEach(Array(sums.estimates.enumerated()), id: \.offset) { _, estimate in
                    if let version = estimate.appliedVersion {
                        if let zone = TimeZone(identifier: version.zone) {
                            PayEventText(instant: version.effective, zone: zone)
                        }
                        let labels = version.componentLabels
                        ForEach(estimate.lines, id: \.id) { line in
                            PayLineDetail(version: version, line: line, labels: labels)
                        }
                    }
                }
            }
        }
    }
}

struct PayOverlapNotice: View {
    let conflict: PayProjection.Conflict
    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            if conflict.negativeBasis {
                if conflict.forecast {
                    MonoWarning("В прогнозе удержания превысили начисления. Процент от отрицательного остатка не рассчитывается.")
                } else {
                    MonoWarning("Удержания превысили начисления. Процент от отрицательного остатка не рассчитывается.")
                }
            } else if conflict.forecast {
                MonoWarning("В прогнозе пересекаются несовместимые доплаты.")
            } else {
                MonoWarning("Надбавки пересекаются. Сумма за отработанное время не определена.")
            }
            ForEach(Array(conflict.titles.enumerated()), id: \.offset) { _, label in
                Text(verbatim: label).font(Mono.action).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct PayCorrectionPriorInput: View {
    let input: PayInputs.Input

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            switch input {
            case .units(let code, let actual, let remaining):
                Text(verbatim: code).font(Mono.action)
                MonoValueLine("Единицы", value: String(actual.count))
                if let remaining { MonoValueLine("Осталось по плану", value: String(remaining.count)) }
            case .quantity(let code, let actual, let remaining):
                Text(verbatim: code).font(Mono.action)
                MonoValueLine("Выработка", value: actual.decimal.description)
                if let remaining { MonoValueLine("Осталось по плану", value: remaining.decimal.description) }
            case .share(let measure, let actual, let projected, let target):
                Text(PayDraftBasis(.proportion(measure)).editorTitle)
                if case let .custom(code) = measure { Text(verbatim: code) }
                let time = measure == .actualMilliseconds || measure == .plannedMilliseconds
                let title: LocalizedStringKey = time ? "Доля времени в миллисекундах" : "Доля"
                MonoValueLine(title, value: actual.decimal.description + " / " + target.decimal.description)
                if let projected { MonoValueLine("Прогноз", value: projected.decimal.description) }
            case .eligible(let mark, let spans):
                if case let .custom(code) = mark { Text("Код условия — \(code)") }
                if mark == .overtime { Text("Сверхурочные") }
                MonoValueLine("Интервалы доплаты", value: String(spans.count))
            case .afterPaidMilliseconds(let value):
                PayReviewLine("Порог сверхурочных") {
                    Text(Duration.milliseconds(value),
                         format: .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
                }
            }
        }.font(Mono.detail)
    }
}
