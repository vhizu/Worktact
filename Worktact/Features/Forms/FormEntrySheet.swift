import SwiftUI

struct FormEntrySheet: View {
    @State private var source: FormEntrySource
    private let sourceTitle: String
    @State private var profileName: String
    @State private var zone: TimeZone
    @State private var draft: FormInputDraft?
    private let locale: Locale
    @State private var picking: UUID?
    @State private var review = ResponseReview()
    private let photos: FormPhotoAccess?
    private let save: @MainActor (FormEntrySource, [FormAnswer]) async -> LocalizedStringKey?

    init(
        profileName: String, zone: TimeZone, source: FormEntrySource, sourceTitle: String, locale: Locale = .current,
        photos: FormPhotoAccess? = nil,
        save: @escaping @MainActor (FormEntrySource, [FormAnswer]) async -> LocalizedStringKey?
    ) {
        _profileName = State(initialValue: profileName)
        _zone = State(initialValue: zone)
        _source = State(initialValue: source)
        self.sourceTitle = sourceTitle
        self.locale = locale
        self.photos = photos
        self.save = save
    }

    private var creating: Bool {
        if case .new = source { return true }
        return false
    }

    private var title: LocalizedStringKey { creating ? "Заполнить форму" : "Изменить запись" }

    var body: some View {
        if let input = Binding($draft) {
            ScrollViewReader { reader in
                MonoEditorSheet(
                    title, hasChanges: creating || input.wrappedValue.modified,
                    isValid: input.wrappedValue.issues.isEmpty && picking == nil,
                    actionID: "forms.entry", keyboardDone: { workspaceDismissKeyboard() }, save: commit
                ) {
                    FormResponseRows(
                        profileName: profileName, zone: zone, title: sourceTitle, version: source.version.number,
                        editing: !creating, photos: photos, draft: input, picking: $picking,
                        review: $review, reader: reader
                    )
                }
                .disabled(picking != nil)
                .interactiveDismissDisabled(picking != nil || creating || input.wrappedValue.modified)
            }
        } else {
            // Do not rebuild a long form in init when an unrelated parent refreshes.
            MonoLoading(title: "Открываем форму").task {
                guard draft == nil else { return }
                draft = FormInputDraft(source, locale: locale)
            }
        }
    }

    private func commit() async -> LocalizedStringKey? {
        guard let draft, picking == nil, draft.schema == source.version.schema,
              let answers = try? draft.checkedAnswers() else { return "Проверьте значения формы." }
        return await save(source, answers)
    }
}

/// This sheet has no persistence callback and can only inspect a validated schema.
struct FormPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FormInputDraft
    @State private var picking: UUID?
    @State private var review = ResponseReview()
    @State private var confirming = false
    private let profileName: String
    private let zone: TimeZone
    private let photos: FormPhotoAccess?

    init(profileName: String, zone: TimeZone, schema: FormDraft, locale: Locale = .current, photos: FormPhotoAccess?) {
        self.profileName = profileName
        self.zone = zone
        self.photos = photos
        _draft = State(initialValue: FormInputDraft(preview: schema, locale: locale))
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { reader in
                Form {
                    FormResponseRows(
                        profileName: profileName, zone: zone, title: draft.schema.title, version: nil,
                        editing: false, photos: photos, draft: $draft, picking: $picking,
                        review: $review, reader: reader
                    )
                }
                .scrollDismissesKeyboard(.interactively)
                .modifier(EditorKeyboardBar(done: { workspaceDismissKeyboard() }))
            }
            .navigationTitle("Предпросмотр")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        if draft.modified { confirming = true } else { dismiss() }
                    } label: {
                        Label("Закрыть предпросмотр", systemImage: "xmark")
                            .labelStyle(.iconOnly)
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }
                    .accessibilityIdentifier("forms.preview.close")
                }
            }
        }
        .disabled(picking != nil)
        .interactiveDismissDisabled(picking != nil || draft.modified)
        .confirmationDialog("Завершить пробное заполнение?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Закрыть без записи", role: .destructive) { dismiss() }
            Button("Продолжить заполнение", role: .cancel) {}
        } message: {
            Text("Пробные значения исчезнут. Черновик шаблона останется.")
        }
    }
}

// Validation belongs to the whole sheet. Scrolling a check button offscreen
// must not hide errors in rows that the form has yet to materialize.
private struct ResponseReview {
    var reviewed = false
    var checked = false
}

private struct FormResponseRows: View {
    let profileName: String
    let zone: TimeZone
    let title: String
    let version: Int?
    let editing: Bool
    let photos: FormPhotoAccess?
    @Binding var draft: FormInputDraft
    @Binding var picking: UUID?
    @Binding var review: ResponseReview
    let reader: ScrollViewProxy

    var body: some View {
        Section {
            Text(verbatim: title).font(Mono.heading).accessibilityAddTraits(.isHeader)
            LabeledContent("Профиль") { Text(verbatim: profileName).foregroundStyle(Mono.muted) }
            if let version {
                LabeledContent("Версия формы") { Text(version, format: .number).foregroundStyle(Mono.muted) }
                if editing { MonoNotice(.info, "Запись редактируется по исходной версии шаблона.") }
            } else {
                MonoNotice(.info, "Это пробное заполнение. Запись в журнале не создаётся.")
            }
            if !draft.schema.notes.isEmpty { Text(verbatim: draft.schema.notes).font(Mono.detail) }
            reviewButton
        }
        ForEach(draft.schema.fields) { field in
            let title = draft.responseTitles[field.id] ?? field.label
            Section {
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    Text(verbatim: title).font(Mono.action).accessibilityAddTraits(.isHeader)
                    if field.required {
                        Text("Обязательное поле").font(Mono.detail.weight(.semibold))
                    }
                    if !field.hint.isEmpty {
                        Text(verbatim: field.hint).font(Mono.detail).foregroundStyle(Mono.muted)
                    }
                    FormValueControl(
                        field: field, input: input(field.id), zone: zone,
                        purpose: version == nil ? .preview : .entry, photos: photos, picking: $picking,
                        issue: review.reviewed || draft[field.id] != .missing ? draft.issues[field.id] : nil,
                        numberReader: reader, responseTitle: title
                    )
                }
                .id(field.id)
                if case .number = field.kind, draft[field.id] != .missing {
                    FormClearAction(fieldName: Text(verbatim: title)) {
                        input(field.id).wrappedValue = .missing
                    }
                }
            }
        }
        if draft.schema.fields.count > 3 { Section { reviewButton } }
    }

    private var reviewButton: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            Button("Проверить заполнение") {
                review = ResponseReview(reviewed: true, checked: (try? draft.checkedAnswers()) != nil)
                if let first = draft.schema.fields.first(where: { draft.issues[$0.id] != nil }) {
                    reader.scrollTo(first.id, anchor: .center)
                }
            }
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .accessibilityIdentifier("forms.check")
            if !draft.issues.isEmpty {
                LabeledContent("Полей для проверки") { Text(draft.issues.count, format: .number).foregroundStyle(Mono.muted) }
            } else if review.checked {
                MonoNotice(.success, "Значения прошли проверку.")
            }
        }
    }

    private func input(_ id: UUID) -> Binding<FormInputValue> {
        Binding(get: { draft[id] }, set: { value in
            draft[id] = value
            review.checked = false
        })
    }
}
