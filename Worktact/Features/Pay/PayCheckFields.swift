import SwiftUI

private struct PayWindowFields: View {
    @Binding var window: PayCheckWindow

    var body: some View {
        DatePicker("Начало", selection: $window.start)
        DatePicker("Окончание", selection: $window.end)
        if window.interval == nil { MonoWarning("Окончание должно быть позже начала.") }
    }
}

struct PayCheckFields: View {
    @Environment(\.timeZone) private var zone
    @Binding var sample: PayCheckSample
    let keys: [PayCheckField]
    @State private var expanded = false

    private var overnight: PayCheckWindow? {
        let clock = WorkCalendar(timeZone: zone)
        guard let today = clock.localDay(containing: sample.work.start),
              let tomorrow = today.adding(days: 1), let evening = WallTime(hour: 20),
              let morning = WallTime(hour: 8),
              let start = try? clock.resolve(evening, on: today),
              let end = try? clock.resolve(morning, on: tomorrow),
              start.date < end.date else { return nil }
        return PayCheckWindow(start: start.date, end: end.date)
    }

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack {
                Text("Работа и перерывы")
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                    .accessibilityHidden(true)
            }
            .frame(minHeight: Mono.minimumTarget)
            .contentShape(Rectangle())
        }
        .accessibilityValue(expanded ? Text("Развёрнуто") : Text("Свёрнуто"))
        .accessibilityIdentifier("pay.sample.work")
        // Keep each inserted break and its picker in the form's own row list.
        if expanded {
            if let overnight {
                Button {
                    sample.work = overnight
                    if !sample.customPeriod { sample.period = overnight }
                } label: {
                    HStack {
                        Text("Пример с 20:00 до 08:00")
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: Mono.Space.tight)
                        if sample.work == overnight {
                            Image(systemName: "checkmark").accessibilityHidden(true)
                        }
                    }
                    .frame(minHeight: Mono.minimumTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityAddTraits(sample.work == overnight ? .isSelected : [])
                .accessibilityIdentifier("pay.sample.overnight")
                if !sample.breaks.isEmpty || sample.customPeriod {
                    Text("Пример заменяет только время работы. Проверьте границы периода и перерывы.")
                        .font(Mono.detail)
                }
            }
            PayWindowFields(window: $sample.work)
            ForEach($sample.breaks) { $rest in
                let id = rest.id
                Label("Перерыв", systemImage: "pause.circle").font(Mono.action)
                PayWindowFields(window: $rest.window)
                PayChoiceMenu(title: "Оплата перерыва", selection: $rest.paid, choices: [true, false]) {
                    $0 ? Text("Оплачивается") : Text("Не оплачивается")
                }
                .accessibilityIdentifier("pay.sample.breakPaid")
                .id(id)
                Button(role: .destructive) {
                    sample.breaks.removeAll { $0.id == id }
                } label: {
                    Text("Удалить перерыв").lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: Mono.minimumTarget)
                }
                .buttonStyle(.borderless)
            }
            Button {
                let offset = ((sample.work.interval?.seconds ?? 0) / 120).rounded(.down) * 60
                let start = sample.work.start.addingTimeInterval(offset)
                sample.breaks.append(.init(window: .init(start: start, end: min(sample.work.end, start.addingTimeInterval(1800)))))
            } label: {
                Text("Добавить перерыв").lineLimit(nil)
            }
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .disabled(sample.work.interval == nil)
            .accessibilityIdentifier("pay.sample.addBreak")
        }
        DisclosureGroup("Расчётный период примера") {
            Toggle("Задать границы отдельно", isOn: $sample.customPeriod)
            if sample.customPeriod {
                PayWindowFields(window: $sample.period)
                Text("Учитывается только время внутри периода. Укажите выработку и единицы именно за этот период.")
                    .font(Mono.detail)
            } else {
                Text("Период примера совпадает с интервалом работы.").font(Mono.detail)
            }
        }
        ForEach(keys, id: \.self) { key in
            PayCheckValueFields(key: key, value: Binding(
                get: { sample.values[key] ?? PayCheckValue(window: sample.work) },
                set: { sample.values[key] = $0 }
            ))
        }
    }
}

private struct PayCheckValueFields: View {
    let key: PayCheckField
    @Binding var value: PayCheckValue

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            switch key {
            case .units(let name):
                Text(verbatim: name).font(Mono.action)
                PayEditorField("Число разных оплачиваемых единиц", text: $value.first).keyboardType(.numberPad)
            case .quantity(let name):
                Text(verbatim: name).font(Mono.action)
                PayEditorField("Выработка", text: $value.first).keyboardType(.decimalPad)
            case .share(let measure):
                Text(PayDraftBasis(.proportion(measure)).editorTitle).font(Mono.action)
                if case let .custom(name) = measure { Text(verbatim: name) }
                PayEditorField(key.isHours ? "Часть периода в часах" : "Часть периода", text: $value.first)
                    .keyboardType(.decimalPad)
                PayEditorField(key.isHours ? "Норма часов" : "Норма за период", text: $value.second)
                    .keyboardType(.decimalPad)
            case .eligibility(let mark):
                if case let .custom(code) = mark { Text(verbatim: code).font(Mono.action) }
                if mark == .overtime { Text("Сверхурочные").font(Mono.action) }
                Picker("Подходящее время", selection: $value.extent) {
                    Text("Выберите").tag(PayCheckValue.Extent?.none)
                    Text("Нет таких часов").tag(Optional(PayCheckValue.Extent.excluded))
                    Text("Весь интервал").tag(Optional(PayCheckValue.Extent.entire))
                    Text("Часть интервала").tag(Optional(PayCheckValue.Extent.part))
                }
                if value.extent == .part { PayWindowFields(window: $value.window) }
            }
        }
    }
}
