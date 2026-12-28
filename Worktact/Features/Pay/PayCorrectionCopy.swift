import SwiftUI

enum PayCorrectionCopy {
    static func message(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case PayEditorRetry.Issue.stale: PayEntryCopy.conflict
        case let issue as PayCorrectionIssue: issue.message
        case is PayPostingIssue, is WorkCalendar.ResolutionError: PayEntryCopy.message(error)
        case is PayDraftIssue, is PayError: PayEditorCopy.issue(error)
        case PayBook.Issue.stale, PayBook.Issue.wrongProfile, PayBook.Issue.unknownVersion: PayEntryCopy.conflict
        default: "Не удалось проверить все затронутые периоды. Изменения не сохранены."
        }
    }
}

extension PayCorrectionIssue {
    var message: LocalizedStringKey {
        switch self {
        case .stale: "Данные или прогноз изменились. Повторите проверку. Если ошибка повторится, обновите экран заработка."
        case .reason: "Укажите причину пересмотра прошлых начислений."
        case .notPast: "Для исправления укажите момент в прошлом."
        case .notEarlier: "Это время уже покрыто правилами. Выберите существующую версию для исправления."
        case .unchanged: "Измените условия оплаты перед проверкой."
        case .changedScope: "Исправление версии сохраняет её начало, валюту и часовой пояс."
        case .noPeriods: "Нужен расчётный период, который пересекается с исправляемым временем."
        case .missingPage: "Для проверки нужны данные остальных затронутых периодов."
        case .invalidBefore: "Не удалось проверить исходные начисления или прогноз. Проверьте рабочее время и правила."
        case .invalidAfter: "Новые условия не позволяют рассчитать начисления или прогноз. Проверьте даты, ставки и пересечения доплат."
        case .unconfirmed: "Сравните начисления и подтвердите последствия исправления."
        }
    }
}
