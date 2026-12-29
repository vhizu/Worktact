import SwiftUI

struct FormFieldSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FormFieldDraft
    @State private var ordering: EditMode = .inactive
    @State private var deleting = false
    @State private var deletingChoice: UUID?
    @State private var choosingPhoto: UUID?
    @State private var failure: LocalizedStringKey?
    @State private var showingInitial: Bool
    @State private var original: FormFieldDraft
    private let originalTitle: String?
    private let zone: TimeZone
    private let photos: FormPhotoAccess?
    private let apply: @MainActor (FormField?) -> LocalizedStringKey?

    init(
        field: FormField, originalTitle: String?, locale: Locale, zone: TimeZone, photos: FormPhotoAccess?,
        apply: @escaping @MainActor (FormField?) -> LocalizedStringKey?
    ) {
        let initial = FormFieldDraft(field: field, locale: locale)
        _original = State(initialValue: initial)
        _draft = State(initialValue: initial)
        _showingInitial = State(initialValue: field.initial != nil)
        self.originalTitle = originalTitle
        self.zone = zone
        self.photos = photos
        self.apply = apply
    }

    private var title: LocalizedStringKey { originalTitle == nil ? "Новое поле" : "Редактор поля" }

    private var removalMessage: String {
        let note = String(localized: "Старые записи сохранят поле. Изменение вступит в силу после сохранения шаблона.")
        return (originalTitle ?? original.label) + "\n" + note
    }

    var body: some View {
        let issue = draft.issue
        MonoEditorSheet(title, hasChanges: original != draft, isValid: issue == nil && choosingPhoto == nil,
                        actionID: "forms.field", ordering: $ordering, keyboardDone: { workspaceDismissKeyboard() }) {
            guard let proposed = try? draft.checkedField() else {
                return draft.issue?.message ?? FormInputIssue.mismatch.message
            }
            return apply(proposed)
        } content: {
            Section {
                if let originalTitle {
                    Text(verbatim: originalTitle).font(Mono.action)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("forms.field.original")
                }
                MonoField("Название поля", text: $draft.label, issue: draft != original && issue == .title ? issue?.message : nil,
                          inputID: "forms.field.name")
                Picker("Тип поля", selection: $draft.control) {
                    ForEach(FormControlKind.allCases, id: \.self) { type in
                        Text(type.title).tag(type)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityValue(Text(draft.control.title))
                .accessibilityIdentifier("forms.field.type")
                .onChange(of: draft.control) { _, _ in ordering = .inactive }
                MonoSwitchRow(title: Text("Обязательное поле"), id: "forms.field.required", isOn: $draft.required)
                if originalTitle != nil && draft.control != original.control {
                    MonoWarning("Тип изменится в новой версии. Прежние записи сохранят исходный тип.")
                }
            }
            if draft.control == .number { numericOptions(issue) }
            if draft.control == .choice { choiceOptions(issue) }
            Section {
                MonoField("Подсказка", text: $draft.hint, issue: issue == .hint ? issue?.message : nil)
                if let kind = try? draft.kind() {
                    DisclosureGroup("Начальное значение", isExpanded: $showingInitial) {
                        let field = FormField(id: draft.id, label: draft.label, kind: kind, required: draft.required)
                        FormValueControl(field: field, input: $draft.initial, zone: zone, purpose: .fieldDefault,
                                         photos: photos, picking: $choosingPhoto)
                    }
                    if let issue, ![.title, .hint].contains(issue) { MonoNotice(.error, issue.message) }
                }
            }
            if let originalTitle {
                Section {
                    Button("Удалить поле", role: .destructive) { deleting = true }
                        .frame(minHeight: Mono.minimumTarget)
                        .accessibilityValue(Text(verbatim: originalTitle))
                    if let failure { MonoNotice(.error, failure) }
                }
            }
        }
        .disabled(choosingPhoto != nil)
        .interactiveDismissDisabled(choosingPhoto != nil || draft != original)
        .alert("Удалить поле из черновика?", isPresented: $deleting) {
            Button("Удалить из черновика", role: .destructive) {
                failure = apply(nil)
                if failure == nil { dismiss() }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(verbatim: removalMessage)
        }
        .confirmationDialog(choiceRemovalTitle, isPresented: Binding(
            get: { deletingChoice != nil }, set: { if !$0 { deletingChoice = nil } }
        ), titleVisibility: .visible, presenting: deletingChoice) { id in
            Button("Удалить вариант", role: .destructive) { draft.removeChoice(id: id) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Если вариант был начальным значением, оно будет очищено только в черновике.")
        }
    }

    private var choiceRemovalTitle: LocalizedStringKey {
        guard let deletingChoice, let position = draft.choices.firstIndex(where: { $0.id == deletingChoice }) else {
            return "Удалить вариант?"
        }
        return "Удалить вариант \(position + 1) — \(draft.choices[position].label)?"
    }

    private func numericOptions(_ issue: FormInputIssue?) -> some View {
        Section("Параметры числа") {
            Picker("Вид числа", selection: $draft.fractional) {
                Text("Целое").tag(false)
                Text("Дробное").tag(true)
            }
            .pickerStyle(.menu)
            if draft.fractional {
                MonoField("Знаков после запятой", text: $draft.digits, issue: issue == .digits ? issue?.message : nil)
                    .keyboardType(.numberPad)
            }
            Toggle("Разрешить плюс и минус", isOn: $draft.signed)
            MonoField("Единица измерения", text: $draft.unit, issue: issue == .unit ? issue?.message : nil)
            DisclosureGroup("Допустимые границы") {
                MonoField("Минимум", text: $draft.minimum, issue: issue == .lowerBound ? issue?.message : nil)
                    .keyboardType(.numbersAndPunctuation)
                MonoField("Максимум", text: $draft.maximum, issue: issue == .upperBound ? issue?.message : nil)
                    .keyboardType(.numbersAndPunctuation)
            }
            if let issue, [.lowerBound, .upperBound, .inverted].contains(issue) {
                MonoNotice(.error, issue.message)
            }
        }
    }

    private func choiceOptions(_ issue: FormInputIssue?) -> some View {
        Section("Варианты ответа") {
            if draft.choices.count > 1 { FormReorderButton(mode: $ordering) }
            ForEach($draft.choices) { $option in
                HStack {
                    TextField("Название варианта", text: $option.label)
                        .textFieldStyle(.roundedBorder)
                        .overlay { MonoFieldBorder() }
                        .frame(minHeight: Mono.minimumTarget)
                        .accessibilityIdentifier("forms.choice.name.\(option.id)")
                    if !ordering.isEditing {
                        FormMoveMenu(id: option.id, title: option.label, items: $draft.choices) {
                            deletingChoice = option.id
                        }
                        .accessibilityIdentifier("forms.choice.move.\(option.id)")
                    }
                }
            }
            .onMove { from, to in draft.choices.move(fromOffsets: from, toOffset: to) }
            Button("Добавить вариант", systemImage: "plus") {
                ordering = .inactive
                draft.choices.append(FormChoice(label: ""))
            }
            .frame(minHeight: Mono.minimumTarget)
            if issue == .choices { MonoWarning(FormInputIssue.choices.message) }
        }
    }
}
