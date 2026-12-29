import SwiftUI

struct ProfileEditor: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    let original: WorkProfile
    let revision: Int
    @State private var draft: WorkProfile

    init(profile: WorkProfile, revision: Int) {
        original = profile
        self.revision = revision
        _draft = State(initialValue: profile)
    }

    var body: some View {
        let blank = draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        MonoEditorSheet(original.revision == 0 ? "Новый профиль" : "Изменить профиль",
                        hasChanges: draft != original, isValid: !blank,
                        exitIssue: blank ? "Введите название" : nil,
                        save: { await session.save(.save(draft), revision: revision) }) {
            Section {
                if let title = profileLabels[original.id], title != original.name {
                    LabeledContent("Профиль") { Text(verbatim: title) }
                }
                MonoField("Название", text: $draft.name,
                          issue: blank && draft != original ? "Введите название" : nil)
                MonoField("Описание", text: $draft.notes)
            }
            Section("Оформление") {
                Picker("Значок", selection: $draft.icon) {
                    ForEach(ProfileIcon.allCases, id: \.self) { icon in
                        Label(icon.title, systemImage: icon.rawValue).tag(icon)
                    }
                }
                Picker("Цвет", selection: $draft.color) {
                    ForEach(Accent.allCases, id: \.self) { color in
                        Text(color.title).tag(color)
                    }
                }
                Label {
                    Text(verbatim: draft.name)
                } icon: {
                    Image(systemName: draft.icon.rawValue)
                }
                .foregroundStyle(draft.color.color)
                .accessibilityHidden(true)
            }
            Section {
                Picker("Часовой пояс", selection: $draft.zone) {
                    ForEach(Set(TimeZone.knownTimeZoneIdentifiers + [draft.zone]).sorted(), id: \.self) { zone in
                        Text(verbatim: zone).tag(zone)
                    }
                }.pickerStyle(.navigationLink)
                if session.state.preferences.modules.contains(.earnings) {
                    Picker("Валюта", selection: $draft.currency) {
                        Text("Не выбрана").tag(String?.none)
                        ForEach(Locale.commonISOCurrencyCodes.sorted(), id: \.self) { currency in
                            Text(verbatim: currency).tag(Optional(currency))
                        }
                    }.pickerStyle(.navigationLink)
                }
            } footer: {
                Text("Часовой пояс работы сохраняется при поездках.")
            }
        }
    }
}

extension ProfileIcon {
    var title: LocalizedStringKey {
        switch self {
        case .briefcase: "Портфель"
        case .building: "Здание"
        case .laptop: "Ноутбук"
        case .tools: "Инструменты"
        case .leaf: "Лист"
        }
    }
}

struct ProfilesView: View {
    @Environment(Session.self) private var session
    @State private var pending: WorkProfile?

    var body: some View {
        let titles = session.state.profileTitles
        List {
            Section("Рабочие профили") {
                ForEach(session.state.active) { profile in
                    DisclosureGroup {
                        if profile.id != session.state.selected {
                            Button("Выбрать") { session.send(.select(profile.id)) }
                        }
                        if profile.id != session.state.preferred {
                            Button("Сделать основным") { session.send(.prefer(profile.id)) }
                        } else {
                            Label("Основной профиль", systemImage: "star")
                        }
                        Button("Изменить профиль") { session.editor = profile }
                        NavigationLink("История смен") { WorkHistory(profile: profile) }
                        Button("Архивировать", role: .destructive) { pending = profile }
                    } label: {
                        MonoRow(title: Text(verbatim: titles[profile.id] ?? profile.name), symbol: profile.icon.rawValue,
                                detail: profile.id == session.state.selected ? Text("Выбран") : nil)
                    }
                }
                Button("Новый профиль", systemImage: "plus") { session.editor = WorkProfile() }
            }
            let archived = session.state.profiles.filter(\.archived)
            if !archived.isEmpty {
                Section("Архив профилей") {
                    ForEach(archived) { profile in
                        DisclosureGroup(titles[profile.id] ?? profile.name) {
                            Text(verbatim: profile.notes)
                            Text(verbatim: profile.zone)
                            NavigationLink("История смен") { WorkHistory(profile: profile) }
                            if session.state.preferences.modules.contains(.earnings) {
                                NavigationLink("Заработок") {
                                    let storage = session.modules
                                    PayHome(profile: profile, generation: Int64(session.state.revision),
                                            read: { try await storage.payPage($0, request: $1) },
                                            commit: { _, _ in PayEntryCopy.conflict })
                                        .id(session.storeIdentity)
                                }
                            }
                            if session.state.preferences.modules.contains(.workspace) {
                                NavigationLink("Работа") {
                                    WorkspaceSurface(owner: profile.id, generation: session.state.revision,
                                                     storage: session.modules, showProfiles: false,
                                                     commit: { _, _, _, _ in throw JournalIssue.archived })
                                        .id(session.storeIdentity)
                                }
                                .accessibilityIdentifier("profiles.archive.workspace")
                            }
                            Button("Вернуть в работу") { session.send(.archive(profile.id, false)) }
                        }
                    }
                }
            }
        }
        .navigationTitle("Профили")
        .confirmationDialog("Архивировать профиль?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), titleVisibility: .visible, presenting: pending) { profile in
            Button("Архивировать", role: .destructive) { session.send(.archive(profile.id, true)) }
            Button("Отмена", role: .cancel) {}
        } message: { profile in
            Text("\(Text(verbatim: titles[profile.id] ?? profile.name))\(Text(" · История сохранится"))")
        }
    }
}
