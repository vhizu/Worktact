import SwiftUI

struct FormReorderButton: View {
    @Binding var mode: EditMode

    var body: some View {
        Button {
            mode = mode.isEditing ? .inactive : .active
        } label: {
            if mode.isEditing {
                Label("Завершить перестановку", systemImage: "checkmark")
            } else {
                Label("Изменить порядок", systemImage: "arrow.up.arrow.down")
            }
        }
        .frame(minHeight: Mono.minimumTarget)
    }
}

struct FormMoveMenu<Item: Identifiable>: View where Item.ID == UUID {
    let id: UUID
    let title: String
    @Binding var items: [Item]
    var remove: (() -> Void)? = nil

    private var actionName: Text {
        guard let position = items.firstIndex(where: { $0.id == id }) else {
            return Text("Действия со строкой")
        }
        return Text("Действия со строкой \(position + 1) — \(title)")
    }

    var body: some View {
        Menu {
            Button("Выше", systemImage: "arrow.up") { move(-1) }
                .disabled(items.first?.id == id)
            Button("Ниже", systemImage: "arrow.down") { move(1) }
                .disabled(items.last?.id == id)
            if let remove {
                Button("Удалить вариант", systemImage: "trash", role: .destructive, action: remove)
            }
        } label: {
            Label("Действия со строкой", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(actionName)
    }

    private func move(_ step: Int) {
        guard let index = items.firstIndex(where: { $0.id == id }), items.indices.contains(index + step) else { return }
        items.swapAt(index, index + step)
    }
}

struct FormTemplateSheet: View {
    @Environment(\.locale) private var locale
    private struct Target: Identifiable {
        // Opening the same field twice creates two distinct editing sessions.
        let id = UUID()
        let field: FormField
        let source: [FormField]
        let originalTitle: String?
    }

    @State private var base: FormVersion?
    @State private var profileName: String
    @State private var zone: TimeZone
    @State private var draft: FormDraft
    @State private var target: Target?
    @State private var photoEdits = DraftPhotoSelections()
    @State private var preview = false
    @State private var ordering: EditMode = .inactive
    private let photos: FormPhotoAccess?
    private let save: (@MainActor (FormVersion?, FormDraft) async -> LocalizedStringKey?)?

    /// Use a nil base for a new template. A copy can supply a draft with fresh field IDs.
    init(
        profileName: String, zone: TimeZone, base: FormVersion? = nil, draft: FormDraft? = nil,
        photos: FormPhotoAccess? = nil,
        save: (@MainActor (FormVersion?, FormDraft) async -> LocalizedStringKey?)? = nil
    ) {
        _profileName = State(initialValue: profileName)
        _zone = State(initialValue: zone)
        _base = State(initialValue: base)
        _draft = State(initialValue: draft ?? base?.schema ?? Self.empty)
        self.photos = photos
        self.save = save
    }

    private static var empty: FormDraft { FormDraft(title: "", fields: []) }
    private var changed: Bool { draft != (base?.schema ?? Self.empty) }
    private var nextVersion: Int? {
        guard let base else { return 1 }
        return base.number < Int.max ? base.number + 1 : nil
    }

    var body: some View {
        let valid = (try? draft.validate()) != nil && nextVersion != nil
        let titles = draft.responseTitles(locale: locale)
        MonoEditorSheet("Редактор шаблона", hasChanges: changed, isValid: valid, previewOnly: save == nil,
                        ordering: $ordering, keyboardDone: { workspaceDismissKeyboard() }, save: commit) {
            Section {
                if save == nil {
                    MonoNotice(.info, "Пробный шаблон и введённые значения исчезнут при закрытии редактора.")
                }
                LabeledContent("Профиль") { Text(verbatim: profileName).foregroundStyle(Mono.muted) }
                MonoField("Название шаблона", text: $draft.title,
                          issue: !changed || draft.title.isFormLabel ? nil : FormInputIssue.title.message,
                          inputID: "forms.template.title")
                MonoField("Описание", text: $draft.notes)
                if draft.notes.utf8.contains(0) { MonoWarning("Проверьте текст описания.") }
            }
            Section {
                Button {
                    ordering = .inactive
                    target = Target(field: FormField(label: "", kind: .line), source: draft.fields, originalTitle: nil)
                } label: {
                    Label("Добавить поле", systemImage: "plus")
                        .labelStyle(MonoActionLabelStyle())
                }
                .buttonStyle(MonoPrimaryStyle())
                .accessibilityIdentifier("forms.template.add")
                Button {
                    ordering = .inactive
                    preview = true
                } label: {
                    Label("Предпросмотр заполнения", systemImage: "eye")
                        .labelStyle(MonoActionLabelStyle())
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                .disabled(!valid)
                .accessibilityIdentifier("forms.template.preview")
                if draft.fields.isEmpty {
                    Text("Добавьте хотя бы одно поле.").font(Mono.detail).foregroundStyle(Mono.muted)
                }
            }
            Section {
                if save == nil {
                    if valid { MonoNotice(.success, "Структура проверена. Откройте предпросмотр, чтобы заполнить форму.") }
                } else if let nextVersion {
                    LabeledContent("Версия после сохранения") {
                        Text(changed ? nextVersion : (base?.number ?? 1), format: .number)
                            .foregroundStyle(Mono.muted)
                    }
                    if base != nil && changed {
                        MonoNotice(.info, "Изменения создадут новую версию. Прежние записи сохранят свои поля и значения.")
                    }
                } else {
                    MonoWarning("Невозможно создать следующую версию.")
                }
                if save != nil && valid && changed {
                    MonoNotice(.success, "Структура проверена. Можно сохранить шаблон.")
                } else if !valid && !draft.fields.isEmpty && draft.title.isFormLabel {
                    MonoWarning("Проверьте параметры полей шаблона.")
                }
            }
            if !draft.fields.isEmpty {
                Section {
                    LabeledContent("Количество полей") { Text(draft.fields.count, format: .number).foregroundStyle(Mono.muted) }
                    if draft.fields.count > 1 { FormReorderButton(mode: $ordering) }
                    ForEach(draft.fields) { field in
                        fieldRow(field, title: titles[field.id] ?? field.label)
                    }
                    .onMove { from, to in draft.fields.move(fromOffsets: from, toOffset: to) }
                }
            }
        }
        .sheet(item: $target, onDismiss: {
            let unused = photoEdits.finish(keeping: draft.defaultPhotoIDs)
            photos?.discard?(unused)
        }) { selected in
            FormFieldSheet(field: selected.field, originalTitle: selected.originalTitle, locale: locale, zone: zone,
                           photos: photos?.tracking(photoEdits)) { proposed in
                apply(proposed, to: selected)
            }
        }
        .sheet(isPresented: $preview) {
            FormPreviewSheet(profileName: profileName, zone: zone, schema: draft, locale: locale, photos: photos)
        }
    }

    private func fieldRow(_ field: FormField, title: String) -> some View {
        let type = FormControlKind(field.kind)
        return HStack(alignment: .firstTextBaseline) {
            Button {
                guard let index = draft.fields.firstIndex(of: field) else { return }
                target = Target(field: field, source: draft.fields, originalTitle: "\(index + 1). \(field.label)")
            } label: {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Label { Text(verbatim: title).font(Mono.action) } icon: { Image(systemName: type.symbol) }
                    Text(type.title).font(Mono.detail).foregroundStyle(Mono.muted)
                    if case .number(let rule) = field.kind { FormNumericDetails(rule: rule, compact: true) }
                    if field.required { Text("Обязательное поле").font(Mono.detail.weight(.semibold)) }
                }
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("forms.template.field.\(field.id)")
            if draft.fields.count > 1 && !ordering.isEditing {
                FormMoveMenu(id: field.id, title: title, items: $draft.fields)
                    .accessibilityIdentifier("forms.template.move.\(field.id)")
            }
        }
    }

    private func apply(_ proposed: FormField?, to selected: Target) -> LocalizedStringKey? {
        // A confirmation names a specific field at its original position.
        guard target?.id == selected.id, draft.fields == selected.source else {
            return "Поле изменилось. Черновик остаётся открытым."
        }
        let id = selected.field.id
        if selected.originalTitle == nil, let proposed, proposed.id == id, !draft.fields.contains(where: { $0.id == id }) {
            draft.fields.append(proposed)
        } else if selected.originalTitle != nil, let index = draft.fields.firstIndex(of: selected.field) {
            if let proposed {
                guard proposed.id == id else { return "Поле изменилось. Черновик остаётся открытым." }
                draft.fields[index] = proposed
            } else {
                draft.fields.remove(at: index)
            }
        } else {
            return "Поле изменилось. Черновик остаётся открытым."
        }
        return nil
    }

    private func commit() async -> LocalizedStringKey? {
        guard let save, changed, nextVersion != nil, (try? draft.validate()) != nil else {
            return "Проверьте параметры полей шаблона."
        }
        return await save(base, draft)
    }
}
