import SwiftUI

/// Host-owned staging. Preview picks must remain transient. No file paths enter this view.
@MainActor
struct FormPhotoAccess {
    enum Purpose { case fieldDefault, entry, preview }
    enum Outcome { case cancelled, selected(UUID), failure(LocalizedStringKey) }

    let choose: @MainActor (Purpose, UUID) async -> Outcome
    var thumbnail: (@MainActor (UUID) -> Image?)? = nil
    var preview: (@MainActor (UUID) -> PhotoThumbnailState)? = nil
    var discard: (@MainActor (Set<UUID>) -> Void)? = nil

    func tracking(_ edits: DraftPhotoSelections) -> Self {
        let interval = edits.interval
        return Self(choose: { purpose, field in
            guard interval == edits.interval else { return .cancelled }
            let result = await choose(purpose, field)
            guard purpose != .preview, case .selected(let id) = result else { return result }
            guard interval == edits.interval, !Task.isCancelled else {
                discard?([id])
                return .cancelled
            }
            discard?(edits.selected(id, field: field))
            return result
        }, thumbnail: thumbnail, preview: preview, discard: discard)
    }
}

enum PhotoThumbnailState {
    case loading
    case ready(Image)
    case unavailable(retry: (@MainActor () -> Void)?)
}

/// Reading a preview never mutates the attachment reference or opens a picker.
/// Older hosts may only have a synchronous thumbnail, with no retry capability.
struct FormPhotoPreview: View {
    let id: UUID
    let preview: (@MainActor (UUID) -> PhotoThumbnailState)?
    let thumbnail: (@MainActor (UUID) -> Image?)?
    let height: CGFloat
    var context: Text? = nil

    private var photoLabel: Text {
        if let context { return Text("Прикреплённая фотография — \(context)") }
        return Text("Прикреплённая фотография")
    }

    private var retryLabel: Text {
        if let context { return Text("Повторить загрузку — \(context)") }
        return Text("Повторить загрузку")
    }

    private var state: PhotoThumbnailState {
        if let preview { return preview(id) }
        if let image = thumbnail?(id) { return .ready(image) }
        return .unavailable(retry: nil)
    }

    var body: some View {
        switch state {
        case .loading:
            MonoLoading(title: "Загрузка фотографии")
                .accessibilityIdentifier("workspace.photo.loading")
        case .ready(let image):
            image.resizable().scaledToFit().frame(maxHeight: height)
                .accessibilityLabel(photoLabel)
                .accessibilityIdentifier("workspace.photo.ready")
                .privacySensitive()
        case .unavailable(let retry):
            MonoWarning("Предпросмотр недоступен. Ссылка на фотографию сохранена.")
                .accessibilityIdentifier("workspace.photo.unavailable")
            if let retry {
                Button("Повторить загрузку", systemImage: "arrow.clockwise") { retry() }
                    .buttonStyle(.borderless)
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityLabel(retryLabel)
                    .accessibilityIdentifier("workspace.photo.retry")
            }
        }
    }
}

extension FormControlKind {
    var title: LocalizedStringKey {
        switch self {
        case .line: "Строка"
        case .paragraph: "Многострочный текст"
        case .number: "Число"
        case .flag: "Флажок"
        case .choice: "Один вариант"
        case .date: "Дата"
        case .time: "Время"
        case .dateTime: "Дата и время"
        case .photo: "Фотография"
        }
    }

    var symbol: String {
        switch self {
        case .line: "textformat"
        case .paragraph: "text.alignleft"
        case .number: "number"
        case .flag: "checkmark.square"
        case .choice: "list.bullet"
        case .date: "calendar"
        case .time: "clock"
        case .dateTime: "calendar.badge.clock"
        case .photo: "photo"
        }
    }
}

extension FormInputIssue {
    var message: LocalizedStringKey {
        switch self {
        case .missing: "Заполните обязательное поле."
        case .mismatch: "Проверьте формат значения и ограничения поля."
        case .syntax: "Введите число без пробелов. Дробную часть отделите запятой или точкой."
        case .sign: "В этом поле знак перед числом не разрешён."
        case .precision: "Слишком много знаков после запятой. Округление не выполняется."
        case .range: "Значение выходит за заданные границы."
        case .clock: "Дата или время недоступны. Показано прежнее значение. Измените его или подтвердите возврат."
        case .title: "Введите название в одну строку."
        case .choices: "Добавьте хотя бы один вариант. Названия должны быть непустыми и разными."
        case .digits: "Укажите целое число знаков больше нуля."
        case .unit: "Введите единицу измерения в одну строку или очистите поле."
        case .lowerBound: "Проверьте знак и точность нижней границы."
        case .upperBound: "Проверьте знак и точность верхней границы."
        case .inverted: "Нижняя граница больше верхней."
        case .hint: "Подсказка содержит недопустимый символ."
        case .initial: "Укажите начальное значение или очистите его."
        }
    }
}

struct FormNumericDetails: View {
    @Environment(\.locale) private var locale
    let rule: FormNumberRule
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            if !rule.unit.isEmpty { Text(verbatim: rule.unit) }
            if rule.precision == 0 {
                Text("Целое число")
            } else {
                LabeledContent("Знаков после запятой") { Text(rule.precision, format: .number).foregroundStyle(Mono.muted) }
            }
            if !compact && rule.signed { Text("Допустимы знаки плюс и минус.") }
            if !compact, let minimum = rule.minimum {
                LabeledContent("Минимум") { Text(verbatim: minimum.display(in: locale)).foregroundStyle(Mono.muted) }
            }
            if !compact, let maximum = rule.maximum {
                LabeledContent("Максимум") { Text(verbatim: maximum.display(in: locale)).foregroundStyle(Mono.muted) }
            }
        }
        .font(Mono.detail)
        .foregroundStyle(Mono.muted)
    }
}

struct FormClearAction: View {
    @Environment(\.colorScheme) private var scheme
    let fieldName: Text
    let action: () -> Void

    var body: some View {
        Button(role: .destructive, action: action) {
            HStack(alignment: .firstTextBaseline, spacing: Mono.Space.small) {
                Image(systemName: "eraser").accessibilityHidden(true)
                Text("Очистить значение")
                    .lineLimit(nil)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Mono.detail)
            .foregroundStyle(Mono.Status.error.color(in: scheme))
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Очистить значение")
        .accessibilityValue(fieldName)
    }
}

/// Shared across the field editor, preview and actual entry sheet.
struct FormValueControl: View {
    let field: FormField
    @Binding var input: FormInputValue
    let zone: TimeZone
    let purpose: FormPhotoAccess.Purpose
    let photos: FormPhotoAccess?
    @Binding var picking: UUID?
    var issue: FormInputIssue? = nil
    var numberReader: ScrollViewProxy? = nil
    var responseTitle: String? = nil
    @FocusState private var editingNumber: Bool
    @State private var photoFailure: LocalizedStringKey?
    @State private var choosing = false

    private var accessibleLabel: Text {
        if let responseTitle { return Text(verbatim: responseTitle) }
        return field.label.isFormLabel ? Text(verbatim: field.label) : Text("Начальное значение")
    }

    // The field name and the selected value are distinct VoiceOver attributes.
    private var selectedValue: Text {
        switch (field.kind, input.selection) {
        case (.flag, .flag(let enabled)):
            return enabled ? Text("Да") : Text("Нет")
        case (.choice(let choices), .choice(let id)):
            if let option = choices.first(where: { $0.id == id }) {
                return Text(verbatim: option.label)
            }
        default:
            break
        }
        return Text("Не указано")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            control
            if let issue, !isNumber {
                MonoNotice(.error, issue.message)
                    .accessibilityIdentifier("forms.issue.\(field.id)")
            }
            // Response forms place the number's clear action in the following
            // row so it cannot push the active field behind the keyboard.
            if input != .missing && !(isNumber && numberReader != nil) {
                FormClearAction(fieldName: accessibleLabel) {
                    input = .missing
                    photoFailure = nil
                }
            }
        }
    }

    private var isNumber: Bool {
        if case .number = field.kind { return true }
        return false
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .line:
            TextField("Введите текст", text: $input.text, prompt: Text("Введите текст").foregroundStyle(Mono.muted))
                .textFieldStyle(.roundedBorder)
                .overlay { MonoFieldBorder() }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(accessibleLabel)
                .accessibilityIdentifier("forms.input.\(field.id)")
        case .paragraph:
            TextField("Введите текст", text: $input.text,
                      prompt: Text("Введите текст").foregroundStyle(Mono.muted), axis: .vertical)
                .lineLimit(3...12)
                .textFieldStyle(.roundedBorder)
                .overlay { MonoFieldBorder() }
                .accessibilityLabel(accessibleLabel)
                .accessibilityIdentifier("forms.input.\(field.id)")
        case .number(let rule):
            FormNumericDetails(rule: rule)
            // Keep the reason beside the focused value, above the keyboard.
            // The clear action must never separate the input and its error.
            if let issue { MonoNotice(.error, issue.message) }
            TextField("Введите число", text: $input.text, prompt: Text("Введите число").foregroundStyle(Mono.muted))
                .keyboardType(.numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
                .overlay { MonoFieldBorder() }
                .autocorrectionDisabled()
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(accessibleLabel)
                .accessibilityIdentifier("forms.input.\(field.id)")
                .focused($editingNumber)
                .task(id: NumberLayout(focused: editingNumber, issue: issue)) { @MainActor in
                    guard editingNumber, let numberReader else { return }
                    // Wait for the keyboard and the Form cell to lay out. The
                    // trigger excludes the clock, typed digits and other rows.
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard editingNumber, !Task.isCancelled else { return }
                    numberReader.scrollTo(field.id, anchor: .bottom)
                }
        case .flag, .choice:
            Button { choosing = true } label: {
                HStack(alignment: .firstTextBaseline, spacing: Mono.Space.small) {
                    VStack(alignment: .leading, spacing: Mono.Space.tight) {
                        if case .flag = field.kind { Text("Значение").font(Mono.detail) }
                        else if input.selection != nil { Text("Выбрано").font(Mono.detail) }
                        else { Text("Выберите вариант").font(Mono.detail) }
                        selectedValue.font(Mono.action)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(Mono.detail).accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .lineLimit(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibleLabel)
            .accessibilityValue(selectedValue)
            .accessibilityAddTraits(input.selection == nil ? [] : .isSelected)
            .accessibilityIdentifier("forms.selection.\(field.id)")
            .sheet(isPresented: $choosing) {
                FormSelectionSheet(field: field, title: accessibleLabel, value: $input.selection)
            }
        case .date, .time, .dateTime:
            FormTemporalControl(field: field, input: $input, zone: zone, context: accessibleLabel)
        case .photo:
            photoControl
        }
    }

    private struct NumberLayout: Equatable {
        let focused: Bool
        let issue: FormInputIssue?
    }

    private var photoAction: Text {
        if case .photo = input.selection { return Text("Заменить фотографию — \(accessibleLabel)") }
        return Text("Выбрать фотографию — \(accessibleLabel)")
    }

    @ViewBuilder private var photoControl: some View {
        if case .photo(let id) = input.selection {
            FormPhotoPreview(id: id, preview: photos?.preview, thumbnail: photos?.thumbnail,
                             height: 200, context: accessibleLabel)
        }
        if let photos {
            if picking == field.id {
                ProgressView("Выбор фотографии")
            } else {
                Button {
                    pick(photos)
                } label: {
                    Group {
                        if case .photo = input.selection {
                            Label("Заменить фотографию", systemImage: "photo.on.rectangle")
                        } else {
                            Label("Выбрать фотографию", systemImage: "photo.on.rectangle")
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(photoAction)
                .accessibilityIdentifier("forms.photo.choose.\(field.id)")
            }
        } else {
            MonoWarning("Выбор фотографий недоступен.")
        }
        if let photoFailure { MonoNotice(.error, photoFailure) }
    }

    private func pick(_ access: FormPhotoAccess) {
        guard picking == nil else { return }
        picking = field.id
        photoFailure = nil
        // A full-screen picker can temporarily hide or recycle this row. The owning
        // sheet keeps the draft and the pending ID stable until the host responds.
        Task { @MainActor in
            let result = await access.choose(purpose, field.id)
            guard picking == field.id else { return }
            picking = nil
            switch result {
            case .cancelled: break
            case .selected(let id): input.selection = .photo(id)
            case .failure(let message): photoFailure = message
            }
        }
    }
}

/// Keep the field and the selected value separate for VoiceOver. A sheet
/// has room for a full choice label even at accessibility text sizes.
private struct FormSelectionSheet: View {
    let field: FormField
    let title: Text
    @Binding var value: FormValue?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                title.font(Mono.heading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Section {
                    switch field.kind {
                    case .flag:
                        option(.flag(true), label: Text("Да"), key: "yes")
                        option(.flag(false), label: Text("Нет"), key: "no")
                    case .choice(let choices):
                        ForEach(choices) { choice in
                            option(.choice(choice.id), label: Text(verbatim: choice.label), key: choice.id.uuidString)
                        }
                    default:
                        EmptyView()
                    }
                }
                // An arbitrary user label can match the localized placeholder.
                // Clearing is a separate action and cannot select a choice.
                if value != nil {
                    Section {
                        FormClearAction(fieldName: title) {
                            value = nil
                            dismiss()
                        }
                        .accessibilityIdentifier("forms.clear.\(field.id)")
                    }
                }
            }
            .navigationTitle("Значение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                        .accessibilityIdentifier("forms.selection.cancel.\(field.id)")
                }
            }
        }
    }

    private func option(_ next: FormValue, label: Text, key: String) -> some View {
        Button {
            value = next
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Mono.Space.small) {
                label.foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(nil)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if value == next {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
        .accessibilityAddTraits(value == next ? .isSelected : [])
        .accessibilityIdentifier("forms.option.\(field.id).\(key)")
    }
}
