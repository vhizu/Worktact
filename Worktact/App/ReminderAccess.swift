import SwiftUI

struct ReminderDestination: Identifiable {
    let id = UUID()
    let route: ModuleReminderRoute
}

/// A draft already presented elsewhere stays in place until the user is
/// ready. The requested profile never replaces their current selection.
struct ReminderAccess: ViewModifier {
    @Bindable var session: Session
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                if phase == .active, session.loaded, !session.pendingReminders.isEmpty {
                    HStack {
                        Button {
                            Task { await session.followReminder() }
                        } label: {
                            Label("Открыть напоминание", systemImage: "bell")
                                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                        }
                        .accessibilityIdentifier("reminder.open")
                        Button("Скрыть") { session.discardReminder() }
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }
                    .disabled(session.busy)
                    .padding(.horizontal)
                    .background(.bar)
                }
            }
            .sheet(item: $session.reminderDestination) { item in
                NavigationStack {
                    destination(item.route)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Закрыть") { session.reminderDestination = nil }
                            }
                        }
                }
                .environment(session)
            }
    }

    @ViewBuilder private func destination(_ route: ModuleReminderRoute) -> some View {
        let owner = route.profile
        let storage = session.modules
        let generation = session.state.revision
        if let profile = session.state.active.first(where: { $0.id == owner }) {
            switch route {
            case .payment:
                PayHome(profile: profile, generation: Int64(generation),
                        read: { try await storage.payPage($0, request: $1) },
                        commit: { await session.saveLinkedPay($0, $1, owner: owner) },
                        showProfiles: false)
            case .form(_, let template, let shift):
                WorkspaceSurface(owner: owner, generation: generation, storage: storage,
                                 launch: .form(template: template, shift: shift), showProfiles: false,
                                 commit: session.saveWorkspace)
            case .checklist(let key):
                WorkspaceSurface(owner: owner, generation: generation, storage: storage,
                                 launch: .run(key), showProfiles: false, commit: session.saveWorkspace)
            }
        } else {
            MonoWarning("Напоминание больше не актуально.")
        }
    }
}
