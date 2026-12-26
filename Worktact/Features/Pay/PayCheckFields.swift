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
    @Binding var sample: PayCheckSample
    let keys: [PayCheckField]

    var body: some View {
        DisclosureGroup("Работа и перерывы") {
            PayWindowFields(window: $sample.work)
            ForEach($sample.breaks) { $rest in
                let id = rest.id
                Label("Перерыв", systemImage: "pause.circle").font(Mono.action)
                PayWindowFields(window: $rest.window)
                Picker("Оплата перерыва", selection: $rest.paid) {
                    Text("Выберите").tag(Bool?.none)
                    Text("Оплачивается").tag(Optional(true))
                    Text("Не оплачивается").tag(Optional(false))
                }
                Button("Удалить перерыв", role: .destructive) { sample.breaks.removeAll { $0.id == id } }
                    .buttonStyle(.borderless)
            }
            Button("Добавить перерыв", systemImage: "plus") {
                let offset = ((sample.work.interval?.seconds ?? 0) / 120).rounded(.down) * 60
                let start = sample.work.start.addingTimeInterval(offset)
                sample.breaks.append(.init(window: .init(start: start, end: min(sample.work.end, start.addingTimeInterval(1800)))))
            }.buttonStyle(.borderless).disabled(sample.work.interval == nil)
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
                MonoField("Число разных оплачиваемых единиц", text: $value.first).keyboardType(.numberPad)
            case .quantity(let name):
                Text(verbatim: name).font(Mono.action)
                MonoField("Выработка", text: $value.first).keyboardType(.decimalPad)
            case .share(let measure):
                Text(PayDraftBasis(.proportion(measure)).editorTitle).font(Mono.action)
                if case let .custom(name) = measure { Text(verbatim: name) }
                MonoField(key.isHours ? "Часть периода в часах" : "Часть периода", text: $value.first)
                    .keyboardType(.decimalPad)
                MonoField(key.isHours ? "Норма часов" : "Норма за период", text: $value.second)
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
