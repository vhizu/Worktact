import SwiftUI

/// A menu can truncate its selected value. Keep the full identity available
/// at every text size, including for a snapshot of an older revision.
struct WorkspaceReferenceDetail: View {
    let item: JournalReference

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(verbatim: item.title)
            if let code = item.assetCode {
                LabeledContent("Инвентарный код") { Text(verbatim: code).foregroundStyle(Mono.muted) }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text("Инвентарный код"))
                    .accessibilityValue(Text(verbatim: code))
                    .accessibilityIdentifier("workspace.reference.code")
            }
            LabeledContent("Идентификатор") {
                Text(verbatim: item.id.uuidString).monospacedDigit()
            }
            .foregroundStyle(Mono.muted)
        }
        .font(Mono.detail)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .textSelection(.enabled)
        .privacySensitive()
    }
}

struct WorkspaceItemSheet: View {
    @Environment(\.profileLabels) private var profileLabels
    let snapshot: WorkspaceSnapshot
    let kind: JournalReference.Kind
    let previous: JournalItem?
    let attachments: WorkspaceAttachments?
    let save: WorkspaceSave
    @State private var id: UUID
    @State private var detail: JournalItem.Detail
    @State private var archived: Bool
    @State private var picking = false
    private enum Field: Hashable { case title, code }
    @FocusState private var focus: Field?

    init(
        snapshot: WorkspaceSnapshot, kind: JournalReference.Kind, previous: JournalItem?,
        attachments: WorkspaceAttachments?, save: @escaping WorkspaceSave
    ) {
        self.snapshot = snapshot
        self.kind = kind
        self.previous = previous
        self.attachments = attachments
        self.save = save
        _id = State(initialValue: previous?.id ?? UUID())
        _detail = State(initialValue: previous?.detail ?? .init(title: ""))
        _archived = State(initialValue: previous?.archived ?? false)
    }

    private var title: LocalizedStringKey { kind == .object ? "Карточка объекта" : "Категория журнала" }
    private var changed: Bool {
        detail != (previous?.detail ?? .init(title: "")) || archived != (previous?.archived ?? false)
    }

    private func change() throws -> WorkspaceChange {
        let item: JournalItem
        if let previous {
            item = try previous.updating(detail, archived: archived, expected: previous.revision)
        } else {
            item = try JournalItem(id: id, profile: snapshot.profile, kind: kind, detail: detail)
        }
        return .catalog(previous: previous, value: item)
    }

    var body: some View {
        ScrollViewReader { reader in
            editor.task(id: focus) { @MainActor in
                guard let active = focus else { return }
                // Once per focus change, after the keyboard and its toolbar settle.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard !Task.isCancelled, focus == active else { return }
                reader.scrollTo(active, anchor: .center)
            }
        }
    }

    private var editor: some View {
        MonoEditorSheet(title, hasChanges: changed, isValid: !picking && (try? change()) != nil,
                        keyboardDone: { workspaceDismissKeyboard() }) {
            do { return await save(try change()) }
            catch { return WorkspaceProblem.explain(error).message }
        } content: {
            Section {
                LabeledContent("Профиль") { Text(verbatim: profileLabels[snapshot.profile] ?? snapshot.profileName).foregroundStyle(Mono.muted) }
                MonoField("Название", text: $detail.title,
                          issue: !changed || detail.title.isFormLabel ? nil : FormInputIssue.title.message,
                          inputID: "workspace.item.title")
                    .focused($focus, equals: .title)
                    .id(Field.title)
                if kind == .object {
                    MonoField("Инвентарный код", text: Binding(
                        get: { detail.assetCode ?? "" }, set: { detail.assetCode = $0.isEmpty ? nil : $0 }
                    ), issue: detail.assetCode?.isFormLabel == false ? FormInputIssue.title.message : nil,
                       inputID: "workspace.item.code")
                    .focused($focus, equals: .code)
                    .id(Field.code)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Text("Необязательно. Прежние записи сохранят код, который был указан при выборе объекта.")
                        .font(Mono.detail).foregroundStyle(Mono.muted)
                    MonoField("Группа объекта", text: Binding(
                        get: { detail.group ?? "" }, set: { detail.group = $0.isEmpty ? nil : $0 }
                    ), issue: detail.group?.isFormLabel == false ? FormInputIssue.title.message : nil)
                }
                MonoField("Описание", text: $detail.notes)
                if detail.notes.utf8.contains(0) { MonoWarning("Проверьте текст описания.") }
            }
            .disabled(previous?.archived == true)
            if kind == .object {
                WorkspaceAttachmentPicker(owner: .object(id), adapter: attachments, files: $detail.files, picking: $picking)
                    .disabled(previous?.archived == true)
            }
            if let previous {
                Section {
                    LabeledContent("Идентификатор") {
                        Text(verbatim: previous.id.uuidString).font(Mono.detail).textSelection(.enabled)
                    }
                    Toggle("В архиве", isOn: $archived)
                    if previous.archived {
                        MonoNotice(.info, "Сначала верните карточку из архива и сохраните её. Затем можно изменить данные.")
                    } else if archived {
                        MonoWarning("Карточка исчезнет из списка для новых записей. История сохранится.")
                    } else {
                        Text("После переименования прежние записи сохранят старое название.")
                            .font(Mono.detail).foregroundStyle(Mono.muted)
                    }
                    LabeledContent("Версия") { Text(previous.revision, format: .number).foregroundStyle(Mono.muted) }
                }
            }
        }
        .disabled(picking)
        .interactiveDismissDisabled(changed || picking)
    }
}

struct WorkspaceAttachmentPicker: View {
    let owner: WorkspaceAttachments.Owner
    let adapter: WorkspaceAttachments?
    @Binding var files: [UUID]
    @Binding var picking: Bool
    @State private var remove: UUID?
    @State private var failure: LocalizedStringKey?

    private var removalTitle: LocalizedStringKey {
        guard let remove, let index = files.firstIndex(of: remove) else {
            return "Убрать фотографию из черновика?"
        }
        return "Убрать фотографию \(index + 1) из \(files.count)?"
    }

    var body: some View {
        Section("Фотографии") {
            ForEach(Array(files.enumerated()), id: \.element) { index, id in
                let position = index + 1
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    FormPhotoPreview(id: id, preview: adapter?.preview, thumbnail: adapter?.thumbnail,
                                     height: 240, context: Text("Фотография \(position) из \(files.count)"))
                    Button("Убрать фотографию \(position) из \(files.count)", systemImage: "minus.circle", role: .destructive) {
                        remove = id
                    }
                    .buttonStyle(.borderless)
                    .frame(minHeight: Mono.minimumTarget)
                }
            }
            if let adapter {
                if picking { MonoLoading(title: "Выбор фотографии") }
                else {
                    Button("Добавить фотографию", systemImage: "photo.badge.plus") { choose(adapter) }
                }
            } else {
                Text("Выбор фотографий недоступен.").font(Mono.detail).foregroundStyle(Mono.muted)
            }
            if let failure { MonoNotice(.error, failure) }
        }
        .confirmationDialog(removalTitle, isPresented: Binding(
            get: { remove != nil }, set: { if !$0 { remove = nil } }
        ), titleVisibility: .visible, presenting: remove) { id in
            if let index = files.firstIndex(of: id) {
                Button("Убрать фотографию \(index + 1) из \(files.count)", role: .destructive) {
                    files.removeAll { $0 == id }
                    adapter?.discard?([id])
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Файл в прежних версиях останется без изменений.")
        }
    }

    private func choose(_ adapter: WorkspaceAttachments) {
        guard !picking else { return }
        picking = true
        failure = nil
        Task { @MainActor in
            defer { picking = false }
            switch await adapter.choose(owner) {
            case .cancelled: break
            case .selected(let id):
                if files.contains(id) { failure = "Фотография уже добавлена." }
                else { files.append(id) }
            case .failure(let message): failure = message
            }
        }
    }
}
