import SwiftUI

struct FormTemporalControl: View {
    let field: FormField
    @Binding var input: FormInputValue
    let zone: TimeZone
    let context: Text

    private func spoken(_ label: LocalizedStringKey) -> Text {
        Text("\(Text(label)) — \(context)")
    }

    var body: some View {
        if let value = input.selection, let clock = FormClockInput(value), clock.supportsPicker {
            editor(clock)
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.timeZone, .gmt)
        } else {
            if case .dateTime(let seconds, let identifier) = input.selection {
                LabeledContent("Секунды Unix", value: String(seconds))
                Text(verbatim: identifier)
                MonoWarning("Системный календарь не поддерживает эту дату. Сохранённое значение останется без изменений.")
            }
            if case .date(let year, let month, let day) = input.selection {
                // A date skipped by Foundation's historical calendar still belongs to the record.
                Text(verbatim: String(format: "%04d-%02d-%02d", year, month, day))
                MonoWarning("Системный календарь не поддерживает эту дату. Сохранённое значение останется без изменений.")
            }
            Button {
                accept(FormClockInput.seed(field.kind, now: .now, zone: zone))
            } label: {
                Label(addTitle, systemImage: FormControlKind(field.kind).symbol)
            }
            .accessibilityLabel(spoken(addTitle))
            .buttonStyle(.borderless)
            .frame(minHeight: Mono.minimumTarget)
        }
        if case .invalidClock(let previous) = input {
            Button("Вернуться к прежнему значению") { input.selection = previous }
                .accessibilityLabel(spoken("Вернуться к прежнему значению"))
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
        }
    }

    private var addTitle: LocalizedStringKey {
        switch field.kind {
        case .time: "Указать текущее время"
        case .date: "Указать сегодняшнюю дату"
        default: "Указать текущую дату и время"
        }
    }

    @ViewBuilder private func editor(_ clock: FormClockInput) -> some View {
        if field.kind != .time {
            DatePicker("Дата", selection: Binding(get: { clock.face }, set: {
                accept(clock.replacing(.date, with: $0))
            }), displayedComponents: [.date])
                .datePickerStyle(.compact)
                .accessibilityLabel(spoken("Дата"))
                .accessibilityIdentifier("forms.clock.date.\(field.id)")
        }
        if case .dateTime(_, let identifier) = clock.value {
            let offset = clock.zone.secondsFromGMT(for: clock.instant)
            let sign = offset < 0 ? "−" : "+"
            let minutes = abs(offset) / 60
            let delta = String(format: "%02d:%02d", minutes / 60, minutes % 60)
                + (offset % 60 != 0 ? String(format: ":%02d", abs(offset) % 60) : "")
            Text(verbatim: "\(identifier) · UTC\(sign)\(delta)")
                .font(Mono.detail)
                .foregroundStyle(Mono.muted)
                .accessibilityIdentifier("forms.clock.offset.\(field.id)")
        }
        if field.kind != .date {
            DatePicker("Время", selection: Binding(get: { clock.face }, set: {
                accept(clock.replacing(.time, with: $0))
            }), displayedComponents: [.hourAndMinute])
                .datePickerStyle(.compact)
                .accessibilityLabel(spoken("Время"))
                .accessibilityIdentifier("forms.clock.time.\(field.id)")
            Stepper(value: Binding(
                get: { clock.seconds },
                set: { accept(clock.replacing(.time, with: clock.face, seconds: $0)) }
            ), in: 0...59) {
                LabeledContent("Секунды") { Text(clock.seconds, format: .number).foregroundStyle(Mono.muted) }
            }
            .accessibilityLabel(spoken("Секунды"))
            .accessibilityValue(Text(clock.seconds, format: .number))
            .accessibilityIdentifier("forms.clock.seconds.\(field.id)")
        }
        if case .dateTime = clock.value, let alternate = clock.alternate {
            MonoWarning("Это местное время встречается дважды. Проверьте смещение от UTC.")
            Button("Выбрать другое вхождение") { accept(alternate) }
                .accessibilityLabel(spoken("Выбрать другое вхождение"))
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
        }
    }

    private func accept(_ proposed: FormValue?) {
        guard let proposed, (try? field.validate(proposed)) != nil else {
            input = .invalidClock(previous: input.selection)
            return
        }
        input.selection = proposed
    }
}
