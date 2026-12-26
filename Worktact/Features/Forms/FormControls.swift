import SwiftUI

/// Host-owned staging. Preview picks must remain transient. No file paths enter this view.
@MainActor
struct FormPhotoAccess {
    enum Purpose { case fieldDefault, entry, preview }
    enum Outcome { case cancelled, selected(UUID), failure(LocalizedStringKey) }

    let choose: @MainActor (Purpose, UUID) async -> Outcome
    var thumbnail: (@MainActor (UUID) -> Image?)? = nil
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
                LabeledContent("Знаков после запятой") { Text(rule.precision, format: .number) }
            }
            if !compact && rule.signed { Text("Допустимы знаки плюс и минус.") }
            if !compact, let minimum = rule.minimum {
                LabeledContent("Минимум") { Text(verbatim: minimum.display(in: locale)) }
            }
            if !compact, let maximum = rule.maximum {
                LabeledContent("Максимум") { Text(verbatim: maximum.display(in: locale)) }
            }
        }
        .font(Mono.detail)
        .foregroundStyle(Mono.muted)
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
    @State private var photoFailure: LocalizedStringKey?

    private var accessibleLabel: Text {
        field.label.isFormLabel ? Text(verbatim: field.label) : Text("Начальное значение")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            control
            if input != .missing {
                Button("Очистить значение", role: .destructive) {
                    input = .missing
                    photoFailure = nil
                }
                .font(Mono.detail)
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
            }
        }
    }

    @ViewBuilder private var control: some View {
        switch field.kind {
        case .line:
            TextField("Введите текст", text: $input.text)
                .textFieldStyle(.roundedBorder)
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(accessibleLabel)
        case .paragraph:
            TextField("Введите текст", text: $input.text, axis: .vertical)
                .lineLimit(3...12)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(accessibleLabel)
        case .number(let rule):
            FormNumericDetails(rule: rule)
            TextField("Введите число", text: $input.text)
                .keyboardType(.numbersAndPunctuation)
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityLabel(accessibleLabel)
        case .flag:
            Picker("Значение", selection: flag) {
                Text("Не указано").tag(nil as Bool?)
                Text("Да").tag(Optional(true))
                Text("Нет").tag(Optional(false))
            }
            .pickerStyle(.menu)
            .frame(minHeight: Mono.minimumTarget)
            .accessibilityLabel(accessibleLabel)
        case .choice(let choices):
            Picker("Выберите вариант", selection: selection) {
                Text("Не указано").tag(nil as UUID?)
                ForEach(choices) { option in
                    Text(verbatim: option.label).tag(Optional(option.id))
                }
            }
            .pickerStyle(.menu)
            .frame(minHeight: Mono.minimumTarget)
            .accessibilityLabel(accessibleLabel)
        case .date, .time, .dateTime:
            FormTemporalControl(field: field, input: $input, zone: zone)
        case .photo:
            photoControl
        }
    }

    private var flag: Binding<Bool?> {
        Binding(get: {
            if case .flag(let checked) = input.selection { return checked }
            return nil
        }, set: { input.selection = $0.map(FormValue.flag) })
    }

    private var selection: Binding<UUID?> {
        Binding(get: {
            if case .choice(let id) = input.selection { return id }
            return nil
        }, set: { input.selection = $0.map(FormValue.choice) })
    }

    @ViewBuilder private var photoControl: some View {
        if case .photo(let id) = input.selection {
            if let preview = photos?.thumbnail?(id) {
                preview.resizable().scaledToFit().frame(maxHeight: 200)
                    .accessibilityLabel("Прикреплённая фотография")
            } else {
                Label("Фотография прикреплена", systemImage: "photo")
            }
        }
        if let photos {
            if picking == field.id {
                ProgressView("Выбор фотографии")
            } else {
                Button {
                    pick(photos)
                } label: {
                    Label("Выбрать фотографию", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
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
