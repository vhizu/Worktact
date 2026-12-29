import SwiftUI

struct WorkStatistics: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    let profile: WorkProfile
    @State private var first: Date
    @State private var last = Date.now
    @State private var showNight = false
    @State private var lower: Date
    @State private var upper: Date
    @State private var report: PeriodReport?
    @State private var issue: LocalizedStringKey?

    init(profile: WorkProfile) {
        self.profile = profile
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: profile.zone) ?? .gmt
        let now = Date.now
        _first = State(initialValue: calendar.dateInterval(of: .month, for: now)?.start ?? now)
        _lower = State(initialValue: calendar.date(bySettingHour: 22, minute: 0, second: 0, of: now) ?? now)
        _upper = State(initialValue: calendar.date(bySettingHour: 6, minute: 0, second: 0, of: now) ?? now)
    }

    private struct Input: Equatable {
        let first: Date
        let last: Date
        let night: Bool
        let start: Date
        let end: Date
        let revision: Int
    }

    private var query: Input {
        Input(first: first, last: last, night: showNight, start: lower, end: upper, revision: session.state.revision)
    }
    private var planned: Bool { session.state.preferences.modules.contains(.schedule) }

    var body: some View {
        Form {
            Section {
                Label(profileLabels[profile.id] ?? profile.name, systemImage: profile.icon.rawValue)
                Text(verbatim: profile.zone).foregroundStyle(.secondary)
                DatePicker("С даты", selection: $first, displayedComponents: .date)
                DatePicker("По дату включительно", selection: $last, displayedComponents: .date)
                Toggle("Считать ночные часы", isOn: $showNight)
                    .tint(session.state.preferences.accent.switchTint)
                if showNight {
                    DatePicker("Ночь с", selection: $lower, displayedComponents: .hourAndMinute)
                    DatePicker("Ночь до", selection: $upper, displayedComponents: .hourAndMinute)
                    Text("Границы ночи задаются для этого отчёта и не меняют правила оплаты.")
                        .font(.footnote)
                }
            }
            if let report { totals(report) }
            else if let issue { MonoWarning(issue) }
            else { ProgressView() }
        }
        .environment(\.timeZone, TimeZone(identifier: profile.zone) ?? .gmt)
        .navigationTitle("Статистика за период")
        .task(id: query) { await refresh(query) }
    }

    @ViewBuilder private func totals(_ result: PeriodReport) -> some View {
        Section {
            LabeledContent("Начало фактических смен", value: String(result.actualStarts))
            LabeledContent("Пропуски", value: String(result.skipped))
            LabeledContent("Время на смене", value: workDuration(result.elapsed))
            LabeledContent("Перерывы", value: workDuration(result.recordedBreaks))
            LabeledContent("Отработано", value: result.displayedWorkSeconds.map(workDuration) ?? "—")
            if showNight {
                LabeledContent("Ночные часы", value: result.displayedSubset(result.nightWork).map(workDuration) ?? "—")
            }
            if result.worked == nil { MonoWarning("Уточните время перерывов") }
            if result.overlaps { MonoWarning("Пересекающиеся интервалы учитываются один раз.") }
        } header: { Text("Факт") } footer: {
            Text("Смены считаются по дате начала, часы — по попаданию в период. Из отработанного времени вычитаются все перерывы, включая оплачиваемые.")
        }
        if planned {
            Section {
                LabeledContent("Начало смен по плану", value: String(result.plannedStarts))
                LabeledContent("По плану", value: workDuration(result.planned))
                LabeledContent("Дни без плана", value: String(result.daysOff))
                LabeledContent("Работа вне плана", value: result.displayedSubset(result.outsidePlan).map(workDuration) ?? "—")
                if result.hasWarnings {
                    MonoWarning("Есть особенности местного времени или изменения без исходной смены. Проверьте график.")
                }
            } header: { Text("План и факт") } footer: {
                Text("Вне плана показано время работы за пределами плановых интервалов. Это не расчёт сверхурочной оплаты. День без плана не содержит и переходящей смены.")
            }
            if !result.absences.isEmpty {
                Section("Отсутствия по интервалам") {
                    ForEach(result.absences.keys.sorted(), id: \.self) { reason in
                        LabeledContent { Text(verbatim: String(result.absences[reason] ?? 0)) }
                            label: { Text(verbatim: reason) }
                    }
                }
            }
        }
    }

    private func refresh(_ input: Input) async {
        report = nil
        issue = nil
        do {
            try await Task.sleep(for: .milliseconds(160))
            guard let zone = TimeZone(identifier: profile.zone) else { throw PlanError.unknownZone }
            let clock = WorkCalendar(timeZone: zone)
            guard let from = clock.localDay(containing: input.first),
                  let through = clock.localDay(containing: input.last), from <= through else {
                throw PlanError.invalidRange
            }
            var night: NightBand?
            if input.night {
                guard let a = clock.wallTime(at: input.start), let b = clock.wallTime(at: input.end),
                      let start = WallTime(hour: a.hour, minute: a.minute),
                      let end = WallTime(hour: b.hour, minute: b.minute), start != end else {
                    throw PlanError.invalidPeriod
                }
                night = NightBand(start: start, end: end)
            }
            let result = try await session.tracker.statistics(profile: profile.id, first: from, last: through, night: night)
            if !Task.isCancelled, input == query { report = result }
        } catch {
            if !Task.isCancelled { issue = trackingMessage(error) }
        }
    }
}
