import SwiftUI

extension PayDraftKind {
    var editorTitle: LocalizedStringKey {
        switch self {
        case .hourly: "Почасовая"
        case .fixed: "Фиксированная сумма"
        case .salary: "Оклад"
        case .piece: "Сдельная"
        case .percent: "Процент от суммы"
        case .premiumRate: "Доплата за час"
        case .premiumPercent: "Процент от часовой ставки"
        }
    }

    var valueTitle: LocalizedStringKey {
        switch self {
        case .hourly: "Ставка за оплачиваемый час"
        case .fixed: "Сумма"
        case .salary: "Оклад за полный период"
        case .piece: "Ставка за единицу выработки"
        case .percent, .premiumPercent: "Процент"
        case .premiumRate: "Доплата за подходящий час"
        }
    }
}

extension PayDraftBasis {
    var editorTitle: LocalizedStringKey {
        switch self {
        case .perUnit: "За смену или единицу"
        case .full: "Один раз за период"
        case .plannedTime: "По плановым часам"
        case .actualTime: "По фактическим часам"
        case .plannedUnits: "По плановым сменам"
        case .actualUnits: "По фактическим сменам"
        case .custom: "Своя доля периода"
        case .base: "Основная оплата"
        case .grossSoFar: "Основная оплата и предыдущие надбавки"
        case .gross: "Все начисления до удержаний"
        case .remaining: "После предыдущих удержаний"
        }
    }
}

extension PayDraftIssue {
    var message: LocalizedStringKey {
        switch self {
        case .system: "Выберите основную оплату."
        case .combined: "Для комбинированной оплаты добавьте хотя бы две составляющие."
        case .currency: "Выберите валюту и подтвердите суммы при её смене."
        case .rounding: "Выберите способ округления и число знаков."
        case .overlap: "Выберите порядок совмещения надбавок."
        case .night: "Укажите разные границы ночи в формате ЧЧ:ММ или ЧЧ:ММ:СС."
        case .effective: "Подтвердите начало действия в будущем, позже исходной версии."
        case .zoneChange: "Подтвердите новый часовой пояс."
        case .label: "Введите название в одну строку без табуляции."
        case .number: "Введите неотрицательное число без разделителей тысяч, до 8 знаков после запятой."
        case .unit: "Укажите единицу без пробелов по краям."
        case .basis: "Выберите базу расчёта."
        case .condition: "Задайте условия без пустых и повторных кодов или выберите все часы."
        case .source: "Добавьте почасовую ставку в основную оплату и выберите её."
        case .period: "Период примера должен пересекаться с работой."
        case .interval: "Окончание должно быть позже начала. Пример ограничен 31 сутками."
        case .rest: "Укажите оплату каждого перерыва. Перерывы должны быть внутри работы и не пересекаться."
        case .eligibility: "Уточните для каждого условия, какие часы примера ему соответствуют."
        case .count: "Для примера укажите целое количество от 0 до 10 000."
        case .share: "Укажите часть от нуля до нормы и положительную норму. Время должно давать целые миллисекунды."
        }
    }
}

enum PayEditorCopy {
    static func issue(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case let draft as PayDraftIssue: draft.message
        case PayError.overlappingPremiums: "На одни часы претендуют несколько надбавок. Измените условия или порядок совмещения."
        case PayError.negativeBasis: "Удержания превысили начисления. Процент от отрицательного остатка не рассчитывается."
        case PayError.precisionLimit: "Сумма выходит за пределы точного расчёта. Проверьте ставки и объёмы."
        case PayClock.Issue.restOutsideWork, PayClock.Issue.conflictingRest: PayDraftIssue.rest.message
        case PayClock.Issue.missingEligibility: PayDraftIssue.eligibility.message
        case PayTimeline.Issue.invalidTime, is WorkCalendar.ResolutionError:
            "Проверьте часовой пояс и доступность местного времени для выбранных дат."
        default: "Не удалось проверить правила. Проверьте значения и даты."
        }
    }

    static func money(_ value: PayMoney, scale: Int) -> String {
        let digits = value.amount.decimal.formatted(.number.precision(.fractionLength(scale)))
        return digits + " " + value.currency.code
    }
}
