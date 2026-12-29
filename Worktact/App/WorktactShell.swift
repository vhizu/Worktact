import SwiftUI

private extension View {
    // Keep the native tab strip in the same appearance as the selected
    // tint even when an inverse card scrolls under the glass.
    func tabSurface(_ scheme: ColorScheme) -> some View {
        // Resolve the backing color together with the bar appearance.
        // A dynamic UIKit background can still be using the previous trait
        // collection when the system updates the selected tab foreground.
        toolbarBackground(scheme == .dark ? Color.black : Color.white, for: .tabBar)
            .toolbarBackground(.visible, for: .tabBar)
            .toolbarColorScheme(scheme, for: .tabBar)
    }
}

struct WorktactShell: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(Session.self) private var session
    private enum Page: Hashable { case today, module(Module), more }
    @State private var page = Page.today

    var body: some View {
        let modules = session.state.preferences.modules
        TabView(selection: $page) {
            Tab("Сегодня", systemImage: "clock", value: Page.today) {
                NavigationStack { TodayView() }.id(session.storeIdentity)
                    .tabSurface(scheme)
            }
            ForEach(Module.allCases.filter(modules.contains), id: \.self) { module in
                Tab(value: Page.module(module)) {
                    NavigationStack {
                        if let profile = session.state.current {
                            destination(module, profile: profile).id(profile.id)
                        } else {
                            ModuleSetup(module: module)
                        }
                    }
                    .id(session.storeIdentity)
                    .tabSurface(scheme)
                } label: {
                    Label(module.title, systemImage: module.symbol)
                }
            }
            Tab("Ещё", systemImage: "ellipsis.circle", value: Page.more) {
                NavigationStack { SettingsView() }.tabSurface(scheme)
            }
        }
        .onChange(of: modules) { _, enabled in
            if case let .module(module) = page, !enabled.contains(module) { page = .today }
        }
    }

    @ViewBuilder private func destination(_ module: Module, profile: WorkProfile) -> some View {
        let generation = session.state.revision
        let storage = session.modules
        switch module {
        case .schedule:
            ScheduleHome(profile: profile)
        case .earnings:
            PayHome(profile: profile, generation: Int64(generation),
                    read: { try await storage.payPage($0, request: $1) },
                    commit: session.savePay)
        case .workspace:
            WorkspaceSurface(owner: profile.id, generation: generation, storage: storage,
                             commit: session.saveWorkspace)
                .safeAreaInset(edge: .top) {
                    if session.checklistIssue {
                        Button("Не удалось создать чек-листы. Повторить") { Task { await session.refreshWork() } }
                            .frame(minHeight: Mono.minimumTarget)
                            .background(.bar)
                    } else if session.checklistClockWarning {
                        MonoWarning("При переводе часов пропущенное время не создаёт чек-лист, а повторное создаёт один.")
                    }
                }
        }
    }
}

struct ProfileMenu: View {
    @Environment(Session.self) private var session

    var body: some View {
        let titles = session.state.profileTitles
        Menu {
            ForEach(session.state.active) { profile in
                Button {
                    session.send(.select(profile.id))
                } label: {
                    if session.state.selected == profile.id {
                        Label(titles[profile.id] ?? profile.name, systemImage: "checkmark")
                    } else {
                        Text(verbatim: titles[profile.id] ?? profile.name)
                    }
                }
            }
            Button("Новый профиль", systemImage: "plus") { session.editor = WorkProfile() }
        } label: {
            HStack(spacing: Mono.Space.small) {
                if let profile = session.state.current {
                    Label(titles[profile.id] ?? profile.name, systemImage: profile.icon.rawValue)
                        .foregroundStyle(profile.color.color)
                        .multilineTextAlignment(.leading)
                } else {
                    Label("Рабочие профили", systemImage: "briefcase")
                }
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption.bold())
                    .accessibilityHidden(true)
            }
            .frame(minWidth: 44, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("profiles.menu")
    }
}

#if DEBUG
private struct ShellExample: View {
    let populated: Bool
    @State private var session = Session(repository: LocalRepository(
        root: URL.temporaryDirectory.appending(path: UUID().uuidString)))
    @State private var ready = false

    var body: some View {
        Group {
            if ready { RootView(session: session) } else { ProgressView() }
        }
        .task {
            guard !ready else { return }
            await session.load()
            if populated {
                let sample = WorkProfile(name: "Пример · Длинное название рабочего профиля")
                _ = await session.save(.save(sample), revision: session.state.revision)
                var settings = session.state.preferences
                settings.modules = Set(Module.allCases)
                _ = await session.save(.configure(settings), revision: session.state.revision)
            }
            ready = true
        }
    }
}

#Preview("Все разделы") {
    ShellExample(populated: true)
}

#Preview("Первый запуск") {
    ShellExample(populated: false)
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility2)
}
#endif
