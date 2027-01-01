import SwiftUI

/// DatePicker requires instants. A fixed zone keeps these civil components
/// intact even when the device and the profile observe different DST rules.
enum BuilderCivil {
    static let calendar: Calendar = {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = .gmt
        return value
    }()

    static func date(_ day: LocalDay) -> Date {
        let parts = DateComponents(year: day.year, month: day.month, day: day.day, hour: 12)
        return calendar.date(from: parts) ?? .distantPast
    }

    static func time(_ value: WallTime) -> Date {
        let parts = DateComponents(year: 2001, month: 1, day: 1,
                                   hour: value.hour, minute: value.minute, second: value.second)
        return calendar.date(from: parts) ?? .distantPast
    }
}

struct BuilderDateField: View {
    let title: LocalizedStringKey
    @Binding var day: LocalDay

    var body: some View {
        DatePicker(title, selection: Binding(get: { BuilderCivil.date(day) }, set: { date in
            if let value = WorkCalendar(timeZone: .gmt).localDay(containing: date) {
                day = value
            }
        }), displayedComponents: .date)
        .environment(\.calendar, BuilderCivil.calendar)
        .environment(\.timeZone, .gmt)
        .frame(minHeight: Mono.minimumTarget)
    }
}

struct BuilderTimeField: View {
    let title: LocalizedStringKey
    @Binding var time: WallTime

    var body: some View {
        DatePicker(title, selection: Binding(get: { BuilderCivil.time(time) }, set: { date in
            if let value = WorkCalendar(timeZone: .gmt).wallTime(at: date) { time = value }
        }), displayedComponents: .hourAndMinute)
        .environment(\.calendar, BuilderCivil.calendar)
        .environment(\.timeZone, .gmt)
        .frame(minHeight: Mono.minimumTarget)
    }
}

struct BuilderDateLabel: View {
    let day: LocalDay

    var body: some View {
        RegionalDateText(BuilderCivil.date(day), format: .dateTime.weekday(.abbreviated).day().month(.abbreviated).year(),
                         weekday: true)
            .environment(\.calendar, BuilderCivil.calendar)
            .environment(\.timeZone, .gmt)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct BuilderHours: View {
    let seconds: TimeInterval

    var body: some View {
        Text(Duration.seconds(seconds), format: .units(allowed: [.hours, .minutes], width: .abbreviated))
            .monospacedDigit()
    }
}

struct BuilderBar: View {
    let rgb: UInt32

    static func color(_ rgb: UInt32) -> Color {
        Color(red: Double((rgb >> 16) & 255) / 255,
              green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }

    var body: some View {
        Capsule()
            .fill(Self.color(rgb))
            .frame(width: 6, height: 18)
            .accessibilityHidden(true)
    }
}

struct BuilderPeriodLabel: View {
    let period: WallPeriod

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Mono.Space.tight) { parts }
            VStack(alignment: .leading, spacing: Mono.Space.tight) { parts }
        }
        .monospacedDigit()
        .environment(\.timeZone, .gmt)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var parts: some View {
        Text(BuilderCivil.time(period.start), style: .time)
        Image(systemName: "arrow.right").accessibilityLabel("До")
        Text(BuilderCivil.time(period.end), style: .time)
        if period.endDayOffset > 0 {
            Text(verbatim: "+\(period.endDayOffset)")
                .accessibilityLabel("Дней до окончания")
                .accessibilityValue(Text(period.endDayOffset, format: .number))
        }
    }
}

struct BuilderSample: View {
    let periods: [WallPeriod]
    let day: LocalDay?
    let zone: String

    private var sample: [WorkCalendar.ResolvedInterval]? {
        guard let day, let tz = TimeZone(identifier: zone) else { return nil }
        let calendar = WorkCalendar(timeZone: tz)
        return try? periods.map {
            try calendar.interval(on: day, start: $0.start, end: $0.end, endDayOffset: $0.endDayOffset)
        }
    }

    var body: some View {
        if let day, let sample {
            let spans = sample.map(\.interval)
            let total = IntervalSet(spans).seconds
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                MonoValueLine("Рабочее время") {
                    BuilderHours(seconds: total).font(Mono.figure)
                }
                MonoValueLine("Пример на дату") { BuilderDateLabel(day: day) }
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
                if spans.reduce(0, { $0 + $1.seconds }) > total {
                    MonoWarning("Интервалы пересекаются. Общее время учтено без повторов.")
                }
                if sample.contains(where: { $0.secondStart != nil || $0.secondEnd != nil }) {
                    MonoWarning("При повторе часа используется первое вхождение.")
                }
            }
        } else {
            MonoWarning("Проверьте дату и время. В рабочем часовом поясе такой интервал недоступен.")
        }
    }
}
