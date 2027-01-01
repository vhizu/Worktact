import SwiftUI

struct SettingsView: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session

    var body: some View {
        List {
            Section("Рабочие профили") {
                NavigationLink {
                    ProfilesView()
                } label: {
                    MonoRow(title: Text("Профили"), symbol: "briefcase",
                            detail: session.state.current.map { Text(verbatim: profileLabels[$0.id] ?? $0.name) })
                }
                .accessibilityIdentifier("settings.profiles")
            }
            Section {
                ForEach(Module.allCases, id: \.self) { module in
                    Toggle(isOn: Binding(
                        get: { session.state.preferences.modules.contains(module) },
                        set: { enabled in
                            session.configure {
                                if enabled { $0.modules.insert(module) } else { $0.modules.remove(module) }
                            }
                        }
                    )) {
                        Label(module.title, systemImage: module.symbol)
                    }
                    .accessibilityIdentifier("module." + module.rawValue)
                    .tint(session.state.preferences.accent.switchTint)
                }
            } header: {
                Text("Модули")
            } footer: {
                Text("При отключении раздела его данные сохраняются.")
            }
            Section("Приложение") {
                NavigationLink("Первый день недели") { WeekStartSettings() }
                    .accessibilityIdentifier("settings.week")
                NavigationLink("Оформление") { AppearanceView() }
                    .accessibilityIdentifier("settings.appearance")
                NavigationLink("Карточки сегодня") { CardSettings() }
                    .accessibilityIdentifier("settings.cards")
                NavigationLink("Язык и доступность") { DisplayOptions() }
                    .accessibilityIdentifier("settings.language")
                if let id = session.state.selected, let policy = session.tracking?.policies[id] {
                    RestSettingsLink(policy: policy)
                }
            }
            Section("Данные и безопасность") {
                if session.state.preferences.modules.contains(.earnings) {
                    Toggle(isOn: session.binding(\.hideTodayEarnings)) {
                        Label("Скрыть заработок на экране «Сегодня»", systemImage: "eye.slash")
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityIdentifier("privacy.today.income")
                    .tint(session.state.preferences.accent.switchTint)
                }
                if session.backupIssue {
                    MonoWarning("Не удалось обновить локальные копии")
                }
                NavigationLink("Резервные копии") { BackupView() }
                    .accessibilityIdentifier("settings.backup")
                NavigationLink("Диагностика") { DiagnosticsView() }
            }
            Section {
                NavigationLink("О приложении") { AboutView() }
                    .accessibilityIdentifier("settings.about")
            }
        }
        .navigationTitle("Ещё")
    }
}

struct AppearanceView: View {
    @Environment(Session.self) private var session
    var body: some View {
        Form {
            Section("Тема") {
                ForEach(Theme.allCases, id: \.self) { theme in
                    let selected = theme == session.state.preferences.theme
                    Button {
                        if !selected { session.configure { $0.theme = theme } }
                    } label: {
                        HStack {
                            Text(theme.title).foregroundStyle(.primary)
                            Spacer()
                            if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                        }
                        .frame(minHeight: Mono.minimumTarget)
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("theme." + theme.rawValue)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Picker("Акцент", selection: session.binding(\.accent)) {
                ForEach(Accent.allCases, id: \.self) { accent in
                    Label { Text(accent.title) } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(accent.color)
                    }.tag(accent)
                }
            }.pickerStyle(.inline)
            Toggle("Тактильный отклик", isOn: session.binding(\.haptics))
                .tint(session.state.preferences.accent.switchTint)
            NavigationLink("Предпросмотр карточек") {
                CardArrangementPreview(preferences: session.state.preferences)
            }
            .accessibilityIdentifier("appearance.preview")
            Button("Сбросить оформление") {
                session.configure { $0.resetAppearance() }
            }
        }.navigationTitle("Оформление")
    }
}

struct CardSettings: View {
    @Environment(Session.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize

    private var controls: AnyLayout {
        if typeSize.isAccessibilitySize {
            AnyLayout(VStackLayout(alignment: .leading, spacing: Mono.Space.tight))
        } else {
            AnyLayout(HStackLayout(spacing: Mono.Space.small))
        }
    }

    var body: some View {
        let available = session.state.preferences.availableCards
        List {
            Section {
                ForEach(available) { card in
                    VStack(alignment: .leading) {
                        Toggle(isOn: Binding(get: { card.visible }, set: { value in
                            session.configure { prefs in
                                if let index = prefs.cards.firstIndex(where: { $0.id == card.id }) {
                                    prefs.cards[index].visible = value
                                }
                            }
                        })) {
                            Text(card.id.title)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .tint(session.state.preferences.accent.switchTint)
                        if let index = available.firstIndex(of: card) {
                            controls {
                                Button { move(from: IndexSet(integer: index), to: index - 1) } label: {
                                    moveLabel("Выше", symbol: "arrow.up")
                                }
                                    .disabled(index == 0)
                                    .opacity(index == 0 ? 0.38 : 1)
                                    .accessibilityLabel(Text("Выше — \(Text(card.id.title))"))
                                    .accessibilityIdentifier("move.up." + card.id.rawValue)
                                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                                Button { move(from: IndexSet(integer: index), to: index + 2) } label: {
                                    moveLabel("Ниже", symbol: "arrow.down")
                                }
                                    .disabled(index + 1 == available.count)
                                    .opacity(index + 1 == available.count ? 0.38 : 1)
                                    .accessibilityLabel(Text("Ниже — \(Text(card.id.title))"))
                                    .accessibilityIdentifier("move.down." + card.id.rawValue)
                            }.buttonStyle(.borderless).frame(minHeight: 44)
                        }
                    }
                }.onMove(perform: move)
            } footer: {
                Text("Карточки появляются, когда для них есть данные. Скрытие не выключает модуль.")
            }
            NavigationLink("Предпросмотр карточек") {
                CardArrangementPreview(preferences: session.state.preferences)
            }
            .accessibilityIdentifier("cards.preview")
            Button("Сбросить расположение") { session.configure { $0.resetCardOrder() } }
                .accessibilityIdentifier("cards.reset")
        }
        .navigationTitle("Карточки сегодня")
        .toolbar { EditButton() }
    }

    private func moveLabel(_ title: LocalizedStringKey, symbol: String) -> some View {
        HStack(spacing: Mono.Space.small) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(title).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .frame(minWidth: 44, maxWidth: typeSize.isAccessibilitySize ? .infinity : nil,
               minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func move(from source: IndexSet, to destination: Int) {
        session.configure { prefs in
            var cards = prefs.availableCards
            let ids = Set(cards.map(\.id))
            cards.move(fromOffsets: source, toOffset: destination)
            var order = cards.makeIterator()
            prefs.cards = prefs.cards.map { ids.contains($0.id) ? order.next() ?? $0 : $0 }
        }
    }
}

struct ModuleSetup: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    @State private var preview: WorkProfile?
    let module: Module
    var body: some View {
        List {
            ProfileMenu()
            if let profile = session.state.current {
                if module != .schedule {
                    Section {
                        Button { preview = profile } label: {
                            if module == .earnings {
                                MonoRow(title: Text("Проверить расчёт"), symbol: "function",
                                        detail: Text("Ставки, надбавки, перерывы и удержания"))
                            } else {
                                MonoRow(title: Text("Собрать пробную форму"), symbol: "list.bullet.rectangle",
                                        detail: Text("Настройка полей и пробное заполнение"))
                            }
                        }
                        .accessibilityIdentifier("preview." + module.rawValue)
                    } footer: {
                        Text("Пробный режим. Данные не сохраняются.")
                            .font(.footnote).foregroundStyle(Mono.ink)
                    }
                }
                Section {
                    switch module {
                    case .schedule:
                        LabeledContent("Часовой пояс", value: profile.zone)
                    case .earnings:
                        if let currency = profile.currency {
                            LabeledContent("Валюта", value: currency)
                        } else {
                            Text("Валюта не выбрана")
                        }
                    case .workspace:
                        if !profile.notes.isEmpty { Text(verbatim: profile.notes) }
                        else { Text("Добавьте описание работы в профиль.") }
                    }
                    Button("Изменить профиль") { session.editor = profile }
                }
            } else {
                Button("Создать профиль") { session.editor = WorkProfile() }
            }
        }
        .navigationTitle(module.title)
        .sheet(item: $preview) { profile in
            if module == .earnings {
                PayRulesEditor(profileName: profileLabels[profile.id] ?? profile.name, zone: profile.zone, currencyCode: profile.currency, source: nil)
            } else if module == .workspace, let zone = TimeZone(identifier: profile.zone) {
                FormTemplateSheet(profileName: profileLabels[profile.id] ?? profile.name, zone: zone)
            }
        }
    }
}
