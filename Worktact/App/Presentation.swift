import SwiftUI

extension Theme {
    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .system: "Системная"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }
}

extension FoundationState {
    var profileTitles: [UUID: String] { profileCaptions(prefix: String(localized: "Профиль")) }
}

extension EnvironmentValues {
    @Entry var profileLabels: [UUID: String] = [:]
}

extension Session {
    func shiftTitle(profile: UUID, shift: UUID?) -> String? {
        let titles = state.profileTitles
        guard let shift, let tracking,
              let overview = try? tracking.overview(profile: profile, selectedID: shift),
              overview.selected?.profile == profile, overview.selected?.id == shift
        else { return titles[profile] }
        let names = Dictionary(uniqueKeysWithValues: state.active.map { ($0.id, $0.name) })
        return overview.actionOwner(for: shift, names: names, titles: titles) ?? titles[profile]
    }
}

extension Accent {
    /// A white thumb needs a distinct track in both appearances.
    var switchTint: Color {
        switch self {
        case .mono:
            Color(uiColor: UIColor { traits in
                traits.userInterfaceStyle == .dark ? UIColor(white: 0.53, alpha: 1) : .black
            })
        case .indigo: .indigo
        case .teal: Color(red: 0, green: 0.44, blue: 0.47)
        case .orange: Color(red: 0.74, green: 0.31, blue: 0)
        }
    }

    var color: Color {
        switch self {
        case .mono: .primary
        case .indigo: .indigo
        case .teal: Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemTeal : UIColor(red: 0, green: 0.37, blue: 0.43, alpha: 1) })
        case .orange: Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? .systemOrange : UIColor(red: 0.66, green: 0.25, blue: 0, alpha: 1) })
        }
    }
    var title: LocalizedStringKey {
        switch self {
        case .mono: "Монохром"
        case .indigo: "Индиго"
        case .teal: "Бирюзовый"
        case .orange: "Оранжевый"
        }
    }
}

extension Module {
    var title: LocalizedStringKey {
        switch self {
        case .schedule: "График"
        case .earnings: "Заработок"
        case .workspace: "Работа"
        }
    }
    var symbol: String {
        switch self {
        case .schedule: "calendar"
        case .earnings: "chart.bar"
        case .workspace: "tray.full"
        }
    }
}

extension TodayCard {
    var title: LocalizedStringKey {
        switch self {
        case .progress: "Прогресс смены"
        case .rest: "Перерывы"
        case .income: "Заработок"
        case .upcoming: "Следующая смена"
        case .entries: "Быстрые записи"
        case .mascot: "Маскот"
        }
    }
}
