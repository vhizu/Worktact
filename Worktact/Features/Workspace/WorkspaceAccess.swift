import SwiftUI

/// The host supplies transient staging and a cached thumbnail. An absent adapter
/// never opens a system picker or assumes that a reference resolves to a file.
@MainActor
struct WorkspaceAttachments {
    enum Owner { case record(UUID), object(UUID) }
    let profile: UUID
    let choose: @MainActor (Owner) async -> FormPhotoAccess.Outcome
    let thumbnail: @MainActor (UUID) -> Image?
    var forms: FormPhotoAccess?
    var preview: (@MainActor (UUID) -> PhotoThumbnailState)? = nil
    var discard: (@MainActor (Set<UUID>) -> Void)? = nil
}

typealias WorkspaceSave = @MainActor (WorkspaceChange) async -> LocalizedStringKey?

extension WorkspaceProblem {
    var message: LocalizedStringKey {
        switch self {
        case .stale: "Данные изменились. Обновите раздел и сверьте правки перед повторным сохранением."
        case .missing: "Связанные данные недоступны для этого профиля."
        case .archived: "Объект находится в архиве или больше недоступен."
        case .required: "Сначала отметьте обязательные пункты."
        case .invalid: "Проверьте заполнение и ограничения полей."
        case .failed: "Не удалось выполнить действие. Повторите попытку."
        case .busy: "Выполняется другая операция. Дождитесь её завершения и повторите попытку."
        }
    }
}
