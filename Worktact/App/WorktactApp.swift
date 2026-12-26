import SwiftUI

@main
struct WorktactApp: App {
    @State private var session: Session

    init() {
        var root = URL.applicationSupportDirectory.appending(path: "Worktact")
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SyntheticUITest"),
           let raw = UserDefaults.standard.string(forKey: "SyntheticScenario"),
           let scenario = UUID(uuidString: raw) {
            root = root.appending(path: "SyntheticUITests").appending(path: scenario.uuidString)
        }
        #endif
        _session = State(initialValue: Session(repository: LocalRepository(root: root)))
    }

    var body: some Scene {
        WindowGroup {
            RootView(session: session)
        }
    }
}

struct RootView: View {
    @Bindable var session: Session
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if session.loaded {
                WorktactShell()
            } else if session.failure == nil {
                ProgressView("Открываем данные")
            } else {
                VStack(spacing: 20) {
                    MonoWarning("Не удалось открыть данные. Хранилище сохранено.")
                    Button("Повторить") { Task { await session.load() } }
                        .buttonStyle(MonoPrimaryStyle())
                }.padding()
            }
        }
        .disabled(session.busy)
        .sheet(item: $session.editor) { profile in
            ProfileEditor(profile: profile, revision: session.state.revision)
        }
        .modifier(BackupActions(session: session))
        .alert("Ошибка", isPresented: Binding(get: { session.loaded && session.failure != nil },
                                              set: { if !$0 { session.failure = nil } })) {
            Button("Закрыть", role: .cancel) { session.failure = nil }
        } message: {
            if let message = session.failure { Text(message) }
        }
        .environment(session)
        .preferredColorScheme(session.state.preferences.theme.scheme)
        .tint(session.state.preferences.accent.color)
        .sensoryFeedback(.success, trigger: session.successfulWrites) { _, _ in
            session.state.preferences.haptics
        }
        .onChange(of: phase) { _, phase in
            if phase == .active { Task { await session.refreshCopies() } }
        }
        .task { await session.load() }
    }
}
