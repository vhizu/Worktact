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

extension Accent {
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
