import SwiftUI

private enum RegionalDisplayKey: EnvironmentKey {
    static let defaultValue = RegionalDisplay()
}

extension EnvironmentValues {
    var regionalDisplay: RegionalDisplay {
        get { self[RegionalDisplayKey.self] }
        set { self[RegionalDisplayKey.self] = newValue }
    }
}

struct RegionalEnvironment: ViewModifier {
    let choices: RegionalPreferences
    @Environment(\.locale) private var system
    @Environment(\.calendar) private var calendar

    func body(content: Content) -> some View {
        let display = RegionalDisplay(choices, system: system)
        content
            .environment(\.regionalDisplay, display)
            .environment(\.locale, display.locale)
            .environment(\.calendar, calendar)
    }
}

/// Keep native text in system mode. Explicit dates use a numeric order
/// independent of the translation language and retain the local clock.
struct RegionalDateText: View {
    @Environment(\.regionalDisplay) private var display
    @Environment(\.timeZone) private var zone
    @Environment(\.calendar) private var calendar
    private let date: Date
    private let original: Date.FormatStyle?
    private let time: Date.FormatStyle.TimeStyle
    private let offset: Bool
    private let weekday: Bool

    init(_ date: Date, format: Date.FormatStyle? = nil, time: Date.FormatStyle.TimeStyle = .omitted,
         offset: Bool = false, weekday: Bool = false) {
        self.date = date
        original = format
        self.time = time
        self.offset = offset
        self.weekday = weekday
    }

    var body: some View {
        if display.choices.order == .system {
            if let original { Text(date, format: original) }
            else { Text(date, style: .date) }
        } else {
            let full = display.date(date, zone: zone, time: time, offset: offset, calendar: calendar)
            if weekday {
                let day = date.formatted(Date.FormatStyle(locale: display.locale, calendar: calendar, timeZone: zone).weekday(.wide))
                Text(verbatim: day + " · " + full)
            } else {
                Text(verbatim: full)
            }
        }
    }
}
