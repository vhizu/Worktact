import SwiftUI

struct TodayView: View {
    @Environment(Session.self) private var session
    @Environment(\.dynamicTypeSize) private var typeSize

    private var compactWelcome: Bool {
        typeSize.isAccessibilitySize && session.state.current == nil
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Mono.Space.inset) {
                if !compactWelcome {
                    RegionalDateText(Date.now, format: .dateTime.weekday(.wide).day().month(.wide),
                                     weekday: true)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if let profile = session.state.current {
                    ProfileMenu()
                    if let snapshot = session.tracking {
                        ShiftDashboard(profile: profile, snapshot: snapshot)
                    } else {
                        MonoWarning("Не удалось проверить состояние смен. Обновите данные.")
                        Button("Обновить") { Task { await session.refreshWork() } }
                            .buttonStyle(MonoPrimaryStyle())
                    }
                    NavigationLink {
                        WorkHistory(profile: profile)
                    } label: {
                        MonoRow(title: Text("История смен"), symbol: "clock.arrow.circlepath")
                    }.accessibilityIdentifier("work.history")
                    Button("Изменить профиль") { session.editor = profile }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                    NavigationLink { CardSettings() } label: {
                        HStack {
                            Label("Карточки сегодня", systemImage: "rectangle.grid.1x2")
                            Spacer()
                            Image(systemName: "chevron.forward").font(.caption.bold()).accessibilityHidden(true)
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                } else {
                    if !compactWelcome { welcome }
                    Button("Создать профиль") { session.editor = WorkProfile() }
                        .buttonStyle(MonoPrimaryStyle())
                        .accessibilityIdentifier("create.profile")
                    if !session.state.profiles.isEmpty {
                        NavigationLink { ProfilesView() } label: {
                            Text("Архив профилей").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }
                    }
                    Button("Восстановить копию") { session.importing = true }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                        .accessibilityIdentifier("restore.backup")
                    if compactWelcome { welcome }
                }
            }.padding(Mono.Space.inset)
        }
        .scrollEdgeEffectStyle(.hard, for: .bottom)
        .background(Mono.background)
        .toolbarBackground(Mono.background, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationTitle("Сегодня")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var welcome: some View {
        MonoCard(inverted: true) {
            if !compactWelcome {
                Image(systemName: "briefcase").font(.largeTitle).accessibilityHidden(true)
                Text("Worktact").font(.largeTitle.bold())
            }
            Text("Создайте рабочий профиль. Данные хранятся на этом iPhone.")
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
