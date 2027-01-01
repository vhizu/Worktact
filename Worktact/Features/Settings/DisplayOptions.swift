import SwiftUI
import UIKit

/// Language and accessibility come from iOS. Date, clock and unit choices
/// apply to every profile and are independent of the calendar week.
struct DisplayOptions: View {
    @Environment(Session.self) private var session
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityDifferentiateWithoutColor) private var distinguish
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.openURL) private var openURL
    @State private var failed = false

    private var language: String {
        guard let code = Bundle.main.preferredLocalizations.first else { return "—" }
        return locale.localizedString(forLanguageCode: code) ?? code
    }

    private var measurements: LocalizedStringKey {
        switch locale.measurementSystem {
        case .metric: "Метрическая"
        case .uk: "Британская"
        case .us: "Американская"
        default: "Системная"
        }
    }

    private var weekStart: String {
        SettingsPreview.firstWeekday(calendar: session.state.preferences.displayCalendar(calendar), locale: locale)
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Язык приложения") { Text(verbatim: language) }
                    .accessibilityValue(Text(verbatim: language))
                    .accessibilityIdentifier("display.language")
                LabeledContent("Первый день недели") { Text(verbatim: weekStart) }
                    .accessibilityValue(Text(verbatim: weekStart))
                    .accessibilityIdentifier("display.weekday")
                LabeledContent("Формат даты и времени") {
                    RegionalDateText(Date.now, format: .dateTime.day().month(.wide).year().hour().minute(), time: .shortened)
                        .fixedSize(horizontal: false, vertical: true)
                }
                NavigationLink("Изменить начало недели") { WeekStartSettings() }
                    .accessibilityIdentifier("display.week")
                Button {
                    failed = false
                    guard let url = URL(string: UIApplication.openSettingsURLString) else { failed = true; return }
                    openURL(url) { accepted in failed = !accepted }
                } label: {
                    Label("Открыть настройки Worktact в iOS", systemImage: "arrow.up.forward.app")
                        .frame(minHeight: Mono.minimumTarget, alignment: .leading)
                }
                .accessibilityIdentifier("settings.language.open")
                if failed {
                    Text("Откройте приложение «Настройки» и найдите Worktact.")
                        .font(Mono.detail)
                }
            } header: {
                Text("Язык и регион")
            } footer: {
                Text("Worktact поддерживает русский и английский языки. Если выбор языка недоступен, добавьте второй язык в настройках iOS.")
            }
            Section {
                NavigationLink("Форматы и единицы измерения") { RegionalSettings() }
                    .accessibilityIdentifier("display.formats")
                LabeledContent("Система мер") {
                    Text(measurements)
                }
                Text("Настройки форматов общие для всех профилей. Первый день недели выбирается отдельно.")
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
            }
            Section {
                LabeledContent("Размер текста") {
                    Text(typeSize.isAccessibilitySize ? "Увеличенный" : "Стандартный диапазон")
                }
                state("Уменьшение движения", reduceMotion)
                state("Понижение прозрачности", reduceTransparency)
                state("Различать без цвета", distinguish)
                state("Увеличение контраста", contrast == .increased)
            } header: {
                Text("Универсальный доступ")
            } footer: {
                Text("Здесь показаны действующие параметры iOS. Измените их в разделе «Универсальный доступ» системных настроек.")
            }
        }
        .navigationTitle("Язык и доступность")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func state(_ title: LocalizedStringKey, _ enabled: Bool) -> some View {
        LabeledContent(title) {
            Text(enabled ? "Включено" : "Выключено")
        }
    }
}

/// No sample shifts, amounts or profile labels. Preview links use the
/// current settings and update only after a successful configuration write.
struct CardArrangementPreview: View {
    let preferences: Preferences

    private var visible: [TodayCard] { SettingsPreview(preferences).visible }

    private func symbol(_ card: TodayCard) -> String {
        switch card {
        case .progress: "timer"
        case .rest: "pause.circle"
        case .income: "chart.bar"
        case .upcoming: "calendar"
        case .entries: "square.and.pencil"
        case .mascot: "sun.max"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Mono.Space.row) {
                Text("Здесь показан порядок настраиваемых карточек. Действия смены всегда доступны на экране «Сегодня».")
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if visible.isEmpty {
                    Text("Все доступные карточки скрыты.").font(Mono.detail)
                } else {
                    ForEach(visible, id: \.self) { card in
                        MonoCard {
                            Label {
                                Text(card.title)
                                    .font(Mono.action)
                                    .fixedSize(horizontal: false, vertical: true)
                            } icon: {
                                Image(systemName: symbol(card)).foregroundStyle(preferences.accent.color)
                            }
                            .accessibilityIdentifier("display.card." + card.rawValue)
                        }
                    }
                    Text("На экране «Сегодня» карточка появляется, когда для неё есть данные.")
                        .font(Mono.detail).foregroundStyle(Mono.muted)
                }
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    LabeledContent("Тема") { Text(preferences.theme.title) }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Тема"))
                        .accessibilityValue(Text(preferences.theme.title))
                        .accessibilityIdentifier("display.theme")
                    LabeledContent("Акцент") {
                        Label {
                            Text(preferences.accent.title)
                        } icon: {
                            Image(systemName: "circle.fill").foregroundStyle(preferences.accent.color)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Акцент"))
                    .accessibilityValue(Text(preferences.accent.title))
                    .accessibilityIdentifier("display.accent")
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Mono.Space.inset)
        }
        .background(Mono.background)
        .navigationTitle("Предпросмотр карточек")
        .navigationBarTitleDisplayMode(.inline)
    }
}
