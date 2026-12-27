import SwiftUI

struct PayAdditionContext {
    let page: PayPage
    let read: PayCorrectionRead
    let save: @MainActor (PayEvent) async -> LocalizedStringKey?
}

struct PayAdditionReport: View {
    let comparison: PayFutureReview.Addition
    let zone: TimeZone

    var body: some View {
        PayReviewLine("Расчёт на момент") { PayEventText(instant: comparison.asOf, zone: zone) }
        if comparison.impacts.isEmpty {
            MonoWarning("Нет расчётного периода, пересекающегося с изменением. Сравнение сумм недоступно.")
        } else {
            Text("Показаны затронутые периоды на границах версий, текущий и открытый периоды, а также периоды с операциями. Прочие будущие периоды не показаны. Суммы разных календарей не складываются.")
                .font(Mono.detail)
            ForEach(comparison.impacts) { impact in
                PayFuturePeriod(impact: impact)
            }
            if comparison.impacts.contains(where: \.ongoing) {
                MonoWarning("Смена продолжается. Сравнение показано на момент проверки. До сохранения сумма за отработанное время может вырасти.")
            }
            if comparison.impacts.contains(where: \.incomplete) {
                MonoWarning("Часть сумм не определена. После сохранения может потребоваться повторный ввод данных.")
            }
            if comparison.impacts.contains(where: { !$0.predecessorInputs.isEmpty }) {
                MonoWarning("Данные предыдущей версии применяются в новых границах. Проверьте выработку, единицы и условия доплат.")
            }
        }
    }
}
