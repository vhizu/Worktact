import SwiftUI

struct AboutView: View {
    private let release = AppRelease.current

    var body: some View {
        List {
            Section("Worktact") {
                LabeledContent("Версия") {
                    versionText(release.version)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Версия"))
                .accessibilityValue(spoken(release.version))
                .accessibilityIdentifier("about.version")
                LabeledContent("Номер сборки") {
                    versionText(release.build)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text("Номер сборки"))
                .accessibilityValue(spoken(release.build))
                .accessibilityIdentifier("about.build")
            }
            Section {
                NavigationLink("Обратная связь") {
                    FeedbackView(release: release)
                }
                .accessibilityIdentifier("about.feedback")
            } footer: {
                Text("Отзыв содержит только версию и номер сборки, выбранный раздел и тему. Диагностика и записи не прикладываются.")
            }
            Section("История обновлений") {
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    Text(verbatim: "1.0")
                        .font(Mono.action)
                        .accessibilityAddTraits(.isHeader)
                    Text("Пробная сборка").font(Mono.detail)
                    Text("Смены, перерывы и учёт отработанного времени.")
                    Text("Расчёт заработка, выплаты и отчёты.")
                    Text("Журнал, формы и чек-листы.")
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, Mono.Space.tight)
            }
        }
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func spoken(_ value: String?) -> Text {
        if let value { return Text(verbatim: value) }
        return Text("Нет сведений")
    }

    private func versionText(_ value: String?) -> some View {
        spoken(value).monospacedDigit()
    }
}

// The only variable inputs are explicit choices and the two checked bundle
// numbers. No Session, work records, recipient, attachments or diagnostic log.
private struct FeedbackView: View {
    let release: AppRelease
    @Environment(\.locale) private var locale
    @State private var area: Area?
    @State private var topic: Topic?

    private enum Area: String, CaseIterable {
        case time, pay, journal, interface, storage

        func title(_ locale: Locale) -> String {
            switch self {
            case .time: String(localized: "График и время", locale: locale)
            case .pay: String(localized: "Расчёт и выплаты", locale: locale)
            case .journal: String(localized: "Журнал и формы", locale: locale)
            case .interface: String(localized: "Интерфейс и доступность", locale: locale)
            case .storage: String(localized: "Данные и копии", locale: locale)
            }
        }
    }

    private enum Topic: String, CaseIterable {
        case action, result, reading, suggestion

        func title(_ locale: Locale) -> String {
            switch self {
            case .action: String(localized: "Действие не выполняется", locale: locale)
            case .result: String(localized: "Результат отличается от ожидаемого", locale: locale)
            case .reading: String(localized: "Текст трудно прочитать", locale: locale)
            case .suggestion: String(localized: "Хочу предложить улучшение", locale: locale)
            }
        }
    }

    private func preview(_ area: Area, _ topic: Topic) -> String {
        let unavailable = String(localized: "Нет сведений", locale: locale)
        let build = String(localized: "Сборка", locale: locale)
        return [
            "Worktact " + (release.version ?? unavailable),
            build + " " + (release.build ?? unavailable),
            area.title(locale),
            topic.title(locale)
        ].joined(separator: "\n")
    }

    var body: some View {
        List {
            Section {
                Picker("Раздел", selection: $area) {
                    Text("Не выбрано").tag(Area?.none)
                    ForEach(Area.allCases, id: \.self) { choice in
                        Text(verbatim: choice.title(locale)).tag(Optional(choice))
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("feedback.area")
                Picker("Тема отзыва", selection: $topic) {
                    Text("Не выбрано").tag(Topic?.none)
                    ForEach(Topic.allCases, id: \.self) { choice in
                        Text(verbatim: choice.title(locale)).tag(Optional(choice))
                    }
                }
                .pickerStyle(.navigationLink)
                .accessibilityIdentifier("feedback.topic")
            }
            if let area, let topic {
                let message = preview(area, topic)
                Section {
                    Text(verbatim: message)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel(Text(verbatim: message))
                        .accessibilityIdentifier("feedback.preview")
                    ShareLink(item: message) {
                        Label("Поделиться отзывом", systemImage: "square.and.arrow.up")
                            .frame(minHeight: Mono.minimumTarget)
                    }
                    .accessibilityIdentifier("feedback.share")
                } header: {
                    Text("Текст отзыва")
                } footer: {
                    Text("Вы сами выбираете получателя. Подробности можно добавить в приложении для отправки. Не указывайте личные и рабочие данные.")
                }
            }
        }
        .navigationTitle("Обратная связь")
        .navigationBarTitleDisplayMode(.inline)
    }
}
