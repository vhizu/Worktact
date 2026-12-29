import SwiftUI

/// Transfer only the persisted form. Nothing is written until the user has
/// verified the target and saved this sheet. The regular editor stays pinned.
struct WorkspaceTransferSheet: View {
    @Environment(\.locale) private var locale
    @State private var draft: WorkspaceFormTransfer
    @State private var picking: UUID?
    private let profileName: String
    private let titles: WorkspaceTemplateTitles
    private let zone: TimeZone
    private let photos: FormPhotoAccess?
    private let save: WorkspaceSave

    init(review: WorkspaceFormTransfer, profileName: String, titles: WorkspaceTemplateTitles,
         zone: TimeZone, photos: FormPhotoAccess?,
         save: @escaping WorkspaceSave) {
        _draft = State(initialValue: review)
        self.profileName = profileName
        self.titles = titles
        self.zone = zone
        self.photos = photos
        self.save = save
    }

    var body: some View {
        MonoEditorSheet("Перенос записи", hasChanges: draft.modified,
                        isValid: draft.ready && picking == nil,
                        actionID: "workspace.transfer", keyboardDone: { workspaceDismissKeyboard() }, save: commit) {
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileName).foregroundStyle(Mono.muted) }
                LabeledContent("Исходный шаблон") { Text(verbatim: titles.title(draft.source.version)).foregroundStyle(Mono.muted) }
                LabeledContent("Исходная версия") { Text(draft.source.version.number, format: .number).foregroundStyle(Mono.muted) }
                LabeledContent("Название новой версии") { Text(verbatim: titles.title(draft.target.current)).foregroundStyle(Mono.muted) }
                LabeledContent("Новая версия") { Text(draft.target.current.number, format: .number).foregroundStyle(Mono.muted) }
                Text("Перенос затронет только эту запись. Прежняя версия останется в истории.")
            }
            if draft.incompatible.isEmpty {
                compatible
            } else {
                Section {
                    MonoWarning("Эти значения нельзя перенести без потерь. Проверьте типы полей, единицы измерения и ограничения новой версии.")
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("workspace.transfer.incompatible")
                    let sourceTitles = draft.source.version.schema.responseTitles(locale: locale)
                    ForEach(draft.incompatible) { field in
                        let title = sourceTitles[field.id] ?? field.label
                        Text(verbatim: title).font(Mono.action)
                        if let value = draft.retained[field.id] {
                            WorkspaceStoredValue(field: field, title: title, value: value, reader: nil, photos: photos)
                        }
                    }
                }
            }
        }
        .disabled(picking != nil)
        .interactiveDismissDisabled(draft.modified || picking != nil)
    }

    @ViewBuilder private var compatible: some View {
        Section {
            Text("Заполненные значения сохранятся. Пустые поля не заполняются автоматически.")
        }
        let responseTitles = draft.target.current.schema.responseTitles(locale: locale)
        ForEach(draft.target.current.schema.fields) { field in
            let title = responseTitles[field.id] ?? field.label
            Section {
                Text(verbatim: title).font(Mono.action).accessibilityAddTraits(.isHeader)
                if let original = draft.originals[field.id], original.label != field.label {
                    LabeledContent("Прежнее название") { Text(verbatim: original.label).foregroundStyle(Mono.muted) }
                }
                if let value = draft.retained[field.id] {
                    if let original = draft.originals[field.id],
                       case .choice(let selected) = value, case .choice(let old) = original.kind,
                       case .choice(let options) = field.kind,
                       let before = old.first(where: { $0.id == selected }),
                       before.label != options.first(where: { $0.id == selected })?.label {
                        LabeledContent("Прежний вариант") { Text(verbatim: before.label).foregroundStyle(Mono.muted) }
                    }
                    WorkspaceStoredValue(field: field, title: title, value: value, reader: nil, photos: photos)
                } else {
                    if field.required { Text("Обязательное поле").font(Mono.detail.weight(.semibold)) }
                    if !field.hint.isEmpty { Text(verbatim: field.hint).font(Mono.detail) }
                    FormValueControl(field: field, input: Binding(
                        get: { draft[field.id] }, set: { draft[field.id] = $0 }
                    ), zone: zone, purpose: .entry, photos: photos, picking: $picking, responseTitle: title)
                    if let issue = draft.issues[field.id], issue != .missing || draft[field.id] != .missing {
                        MonoNotice(.error, issue.message)
                    }
                }
            }
        }
        Section {
            if !draft.issues.isEmpty {
                LabeledContent("Полей для проверки") { Text(draft.issues.count, format: .number).foregroundStyle(Mono.muted) }
            }
            MonoSwitchRow(
                title: Text("Подтверждаю перенос в новую версию"), id: "workspace.transfer.confirm",
                isOn: Binding(get: { draft.ready }, set: { draft.confirm($0) })
            )
            .disabled(!draft.canConfirm)
        }
    }

    private func commit() async -> LocalizedStringKey? {
        guard picking == nil, draft.ready else { return WorkspaceProblem.invalid.message }
        do { return await save(try draft.change()) }
        catch { return WorkspaceProblem.explain(error).message }
    }
}
