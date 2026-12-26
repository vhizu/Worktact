import SwiftUI

struct WorktactShell: View {
    @Environment(Session.self) private var session
    private enum Page: Hashable { case today, module(Module), more }
    @State private var page = Page.today

    var body: some View {
        let modules = session.state.preferences.modules
        TabView(selection: $page) {
            Tab("Сегодня", systemImage: "clock", value: Page.today) {
                NavigationStack { TodayView() }
            }
            ForEach(Module.allCases.filter(modules.contains), id: \.self) { module in
                Tab(value: Page.module(module)) {
                    NavigationStack { ModuleSetup(module: module) }
                } label: {
                    Label(module.title, systemImage: module.symbol)
                }
            }
            Tab("Ещё", systemImage: "ellipsis.circle", value: Page.more) {
                NavigationStack { SettingsView() }
            }
        }
        .onChange(of: modules) { _, enabled in
            if case let .module(module) = page, !enabled.contains(module) { page = .today }
        }
    }
}

struct ProfileMenu: View {
    @Environment(Session.self) private var session

    var body: some View {
        Menu {
            ForEach(session.state.active) { profile in
                Button {
                    session.send(.select(profile.id))
                } label: {
                    if session.state.selected == profile.id {
                        Label(profile.name, systemImage: "checkmark")
                    } else {
                        Text(profile.name)
                    }
                }
            }
            Button("Новый профиль", systemImage: "plus") { session.editor = WorkProfile() }
        } label: {
            if let profile = session.state.current {
                Label(profile.name, systemImage: profile.icon.rawValue)
                    .foregroundStyle(profile.color.color)
                    .multilineTextAlignment(.leading)
            } else {
                Label("Рабочие профили", systemImage: "briefcase")
            }
        }
        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        .accessibilityIdentifier("profiles.menu")
    }
}

#if DEBUG
#Preview("Все разделы") {
    let repo = LocalRepository(root: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let sample: FoundationState = {
        var state = FoundationState()
        try? state.apply(.save(WorkProfile(name: "Пример · Длинное название рабочего профиля")))
        state.preferences.modules = Set(Module.allCases)
        return state
    }()
    RootView(session: Session(repository: repo, initial: sample))
}

#Preview("Первый запуск") {
    RootView(session: Session(repository: LocalRepository(root: URL.temporaryDirectory.appending(path: UUID().uuidString)),
                              initial: FoundationState()))
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility2)
}
#endif
