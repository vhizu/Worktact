import SwiftUI

struct AboutView: View {
    private let release = AppRelease.current
    @State private var writing = false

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
                NavigationLink("История обновлений") { UpdateHistory() }
                    .accessibilityIdentifier("about.history")
            }
            Section {
                NavigationLink("Короткий отзыв") {
                    FeedbackView(release: release)
                }
                .accessibilityIdentifier("about.feedback")
            } footer: {
                Text("Отзыв содержит только версию и номер сборки, выбранный раздел и тему. Диагностика и записи не прикладываются.")
            }
            Section {
                Button { writing = true } label: {
                    Label("Написать отзыв", systemImage: "text.bubble")
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityIdentifier("about.write")
            } footer: {
                Text("Вы сами выбираете приложение и получателя. Диагностика и файлы не прикладываются.")
            }
        }
        .navigationTitle("О приложении")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $writing) { FeedbackEditor() }
    }

    private func spoken(_ value: String?) -> Text {
        if let value { return Text(verbatim: value) }
        return Text("Нет сведений")
    }

    private func versionText(_ value: String?) -> some View {
        spoken(value).monospacedDigit()
    }
}

/// The development build has no published date or prior release.
private struct UpdateHistory: View {
    var body: some View {
        List {
            Section {
                Label("Рабочие профили с отдельными графиками", systemImage: "briefcase")
                    .accessibilityIdentifier("history.profiles")
                Label("План и факт смен в календаре", systemImage: "calendar")
                Label("Смены, перерывы и учёт отработанного времени.", systemImage: "timer")
                Label("Настраиваемые карточки на экране «Сегодня»", systemImage: "rectangle.stack")
                Label("Расчёт заработка, выплаты и отчёты.", systemImage: "chart.bar")
                Label("Журнал, формы и чек-листы.", systemImage: "checklist")
            } header: {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Text(verbatim: "Worktact 1.0")
                        .font(Mono.action)
                        .accessibilityAddTraits(.isHeader)
                    Text("Пробная сборка").font(Mono.detail)
                }
            }
            .lineLimit(nil)
        }
        .navigationTitle("История обновлений")
        .navigationBarTitleDisplayMode(.inline)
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
        .navigationTitle("Короткий отзыв")
        .navigationBarTitleDisplayMode(.inline)
    }
}
