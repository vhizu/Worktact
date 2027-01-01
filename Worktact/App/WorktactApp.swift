import SwiftUI
import Combine
import UIKit
import UserNotifications

@main
struct WorktactApp: App {
    @State private var session: Session
    private let notificationDelegate: ModuleReminderDelegate

    init() {
        var root = URL.applicationSupportDirectory.appending(path: "Worktact")
        #if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-SyntheticUITest"),
           let raw = UserDefaults.standard.string(forKey: "SyntheticScenario"),
           let scenario = UUID(uuidString: raw) {
            root = root.appending(path: "SyntheticUITests").appending(path: scenario.uuidString)
        }
        #endif
        let model = Session(repository: LocalRepository(root: root))
        _session = State(initialValue: model)
        let delegate = ModuleReminderDelegate { [weak model] tap in model?.receive(tap) }
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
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
        .modifier(ReminderAccess(session: session))
        .disabled(session.busy)
        .sheet(item: $session.editor) { profile in
            ProfileEditor(profile: profile, revision: session.state.revision)
        }
        .modifier(BackupActions(session: session))
        .alert("Смена началась", isPresented: $session.startReminderNotice) {
            Button("Закрыть", role: .cancel) {}
        } message: {
            Text("Некоторые напоминания о начале смены могли не сработать. Пропущенные напоминания не будут отправлены позже.")
        }
        .alert("Ошибка", isPresented: Binding(get: { session.loaded && session.failure != nil },
                                              set: { if !$0 { session.failure = nil } })) {
            Button("Закрыть", role: .cancel) { session.failure = nil }
        } message: {
            if let message = session.failure { Text(message) }
        }
        .environment(session)
        .environment(\.profileLabels, session.state.profileTitles)
        .modifier(RegionalEnvironment(choices: session.state.preferences.formats))
        .preferredColorScheme(session.state.preferences.theme.scheme)
        .tint(session.state.preferences.accent.color)
        .toggleStyle(SwitchToggleStyle(tint: session.state.preferences.accent.switchTint))
        .sensoryFeedback(.success, trigger: session.successfulWrites) { _, _ in
            session.state.preferences.haptics
        }
        .onChange(of: phase) { _, phase in
            if phase == .active {
                Task {
                    await session.refreshWork()
                    await session.refreshCopies()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await session.refreshWork() }
        }
        .task(id: phase == .active ? session.refreshAt : nil) {
            guard phase == .active, let deadline = session.refreshAt else { return }
            do {
                try await Task.sleep(for: .seconds(max(0.1, deadline.timeIntervalSinceNow)))
                while session.busy { try await Task.sleep(for: .milliseconds(200)) }
                try Task.checkCancellation()
                await session.refreshWork()
            } catch { return }
        }
        .task { await session.load() }
    }
}
