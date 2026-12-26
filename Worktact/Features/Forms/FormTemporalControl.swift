import SwiftUI

struct FormTemporalControl: View {
    let field: FormField
    @Binding var input: FormInputValue
    let zone: TimeZone
    @State private var invalid = false

    var body: some View {
        if let value = input.selection, let clock = FormClockInput(value) {
            editor(clock)
                .environment(\.calendar, Calendar(identifier: .gregorian))
                .environment(\.timeZone, clock.zone)
        } else {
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
            .buttonStyle(.borderless)
            .frame(minHeight: Mono.minimumTarget)
        }
        if invalid { MonoNotice(.error, FormInputIssue.mismatch.message) }
    }

    private var addTitle: LocalizedStringKey {
        switch field.kind {
        case .time: "Указать текущее время"
        case .date: "Указать сегодняшнюю дату"
        default: "Указать текущую дату и время"
        }
    }

    @ViewBuilder private func editor(_ clock: FormClockInput) -> some View {
        let date = Binding(get: { clock.instant }, set: { accept(clock.updating($0)) })
        if field.kind != .time {
            DatePicker("Дата", selection: date, displayedComponents: [.date])
                .datePickerStyle(.compact)
        }
        if field.kind != .date {
            DatePicker("Время", selection: date, displayedComponents: [.hourAndMinute])
                .datePickerStyle(.compact)
            Stepper(value: Binding(
                get: { clock.seconds },
                set: { accept(clock.updating(clock.instant, seconds: $0)) }
            ), in: 0...59) {
                LabeledContent("Секунды") { Text(clock.seconds, format: .number) }
            }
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
            if let alternate = clock.alternate {
                MonoWarning("Это местное время встречается дважды. Проверьте смещение от UTC.")
                Button("Выбрать другое вхождение") { accept(alternate) }
                    .buttonStyle(.borderless)
                    .frame(minHeight: Mono.minimumTarget)
            }
        }
    }

    private func accept(_ proposed: FormValue?) {
        guard let proposed, (try? field.validate(proposed)) != nil else {
            invalid = true
            return
        }
        invalid = false
        input.selection = proposed
    }
}
