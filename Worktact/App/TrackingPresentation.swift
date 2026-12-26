import SwiftUI

func trackingMessage(_ error: any Error) -> LocalizedStringKey {
    switch error {
    case StoreFailure.stale, TrackingError.stale, TrackingError.outdatedPreview:
        "Данные изменились. Проверьте черновик перед повторным сохранением."
    case TrackingIssue.activeShift:
        "Завершите активную смену перед архивированием профиля."
    case TrackingIssue.zoneInUse:
        "Часовой пояс привязан к графику или активной смене. Изменение затронуло бы историю."
    case TrackingIssue.conflict:
        "Есть пересечение с другой сменой. Проверьте границы и подтвердите пересечение."
    case TrackingIssue.unresolved, TrackingIssue.unknownTarget:
        "Разовое изменение потеряет связь с графиком. Проверьте версию и дату."
    case TrackingIssue.disabled:
        "Сначала включите график в разделе «Ещё»."
    case TrackingIssue.inactiveProfile:
        "Профиль недоступен. Выберите активный профиль."
    case RestError.overlap, RestError.duplicate, RestError.alreadyActive:
        "Перерывы пересекаются. Проверьте начало и окончание."
    case RestError.invalidRule, RestError.unknownKind:
        "Проверьте виды перерыва, длительность и предупреждения."
    case RestError.invalidTime, RestError.outsideShift:
        "Проверьте время. Перерывы должны находиться в границах смены."
    case TrackingError.inactive, RestError.shiftClosed, RestError.notActive:
        "Состояние смены изменилось. Откройте её заново."
    case PlanError.duplicate:
        "На эту дату уже назначена версия графика."
    case is PlanError, is WorkCalendar.ResolutionError, is TrackingError:
        "Проверьте даты и время. Окончание должно быть позже начала."
    case StoreFailure.tooLarge:
        "Слишком большой объём данных для резервной копии."
    default: "Не удалось сохранить изменения"
    }
}
