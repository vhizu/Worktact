import SwiftUI

struct RegionalSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.regionalDisplay) private var display

    private var choices: RegionalPreferences { session.state.preferences.formats }

    var body: some View {
        List {
            Section {
                // A stable, non-profile example makes every option comparable.
                let sample = Date(timeIntervalSince1970: 1_756_507_945)
                Text(verbatim: display.date(sample, zone: .gmt, time: .shortened))
                    .font(Mono.action)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("formats.sample")
                let distance = Measurement<UnitLength>(value: 10, unit: .kilometers)
                let temperature = Measurement<UnitTemperature>(value: 20, unit: .celsius)
                let roadLength = distance.converted(to: display.locale.measurementSystem == .metric ? .kilometers : .miles)
                let degree = temperature.converted(to: display.locale.measurementSystem == .us ? .fahrenheit : .celsius)
                let road = roadLength.formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(display.locale))
                let air = degree.formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(display.locale))
                Text(verbatim: road + " · " + air)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("formats.measures")
            } header: {
                Text("Пример отображения")
            } footer: {
                Text("Worktact сохраняет форматы в резервных копиях. Язык, часовые пояса, валюты и единицы в формах не меняются.")
            }
            Section {
                choice("Как в iOS", \.order, .system, "date")
                    .accessibilityLabel(Text("\(Text("Порядок даты")) — \(Text("Как в iOS"))"))
                choice("День, месяц, год", \.order, .dayFirst, "date")
                choice("Месяц, день, год", \.order, .monthFirst, "date")
                choice("Год, месяц, день", \.order, .yearFirst, "date")
            } header: {
                Text("Порядок даты")
            } footer: {
                Text("Порядок применяется к полным датам в тексте. Системные элементы выбора даты используют настройки iOS.")
            }
            Section("Формат времени") {
                choice("Как в iOS", \.clock, .system, "clock")
                    .accessibilityLabel(Text("\(Text("Формат времени")) — \(Text("Как в iOS"))"))
                choice("12 часов", \.clock, .twelve, "clock")
                choice("24 часа", \.clock, .twentyFour, "clock")
            }
            Section("Система мер") {
                choice("Как в iOS", \.units, .system, "units")
                    .accessibilityLabel(Text("\(Text("Система мер")) — \(Text("Как в iOS"))"))
                choice("Метрическая", \.units, .metric, "units")
                choice("Британская", \.units, .british, "units")
                choice("Американская", \.units, .american, "units")
            }
            Section {
                Button("Вернуть форматы iOS") { session.configure { $0.formats = RegionalPreferences() } }
                    .disabled(choices == RegionalPreferences())
                    .accessibilityIdentifier("formats.reset")
            }
        }
        .navigationTitle("Форматы и единицы измерения")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func choice<T: RawRepresentable & Equatable>(_ title: LocalizedStringKey,
        _ path: WritableKeyPath<RegionalPreferences, T>, _ value: T, _ group: String) -> some View where T.RawValue == String {
        let selected = choices[keyPath: path] == value
        return Button {
            if !selected { session.configure { $0.formats[keyPath: path] = value } }
        } label: {
            HStack {
                Text(title).foregroundStyle(.primary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Mono.Space.small)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("formats." + group + "." + value.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
