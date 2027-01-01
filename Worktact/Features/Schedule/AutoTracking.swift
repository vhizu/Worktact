import SwiftUI

struct AutoTracking: View {
    @Environment(\.profileLabels) private var profileLabels
    @Environment(Session.self) private var session
    let policy: TrackingPolicy
    private enum Start: Hashable { case now, future, history }
    @State private var mode = Start.now
    @State private var start = Date.now.addingTimeInterval(86400)
    @State private var since = Date.now.addingTimeInterval(-86400)
    @State private var preview: HistoryPreview?
    @State private var selected: HistorySelection?
    @State private var adjusting: PlannedPeriod?
    @State private var confirmed = false
    @State private var loading = false
    @State private var overlap = false
    @State private var accepted = false
    @State private var error: LocalizedStringKey?

    private var enabling: Bool { policy.consent == nil }
    private var ready: Bool {
        guard !loading, confirmed, !overlap || accepted else { return false }
        if !enabling { return true }
        switch mode {
        case .now: return true
        case .future: return start > .now
        case .history: return preview != nil && selected != nil && error == nil
        }
    }

    var body: some View {
        MonoEditorSheet("Автоучёт", hasChanges: confirmed || mode != .now || preview != nil,
                        isValid: ready, save: save) {
            Section {
                if let profile = session.state.profiles.first(where: { $0.id == policy.profile }) {
                    Label(profileLabels[profile.id] ?? profile.name, systemImage: profile.icon.rawValue)
                }
                Text(verbatim: policy.zone).font(.footnote)
                Text("Автоучёт создаёт фактические смены по плану, даже если приложение было закрыто. Это не подтверждение присутствия на работе.")
            }
            if enabling {
                Section {
                    Picker("Начало учёта", selection: $mode) {
                        Text("С момента сохранения").tag(Start.now)
                        Text("С будущей даты").tag(Start.future)
                        Text("С проверкой прошлого периода").tag(Start.history)
                    }.pickerStyle(.inline).labelsHidden()
                    if mode == .future {
                        DatePicker("Начать", selection: $start, in: Date.now...)
                    }
                    if mode == .history {
                        DatePicker("Включить начала смен с", selection: $since, in: ...Date.now)
                        if preview == nil {
                            Button("Проверить пропущенные смены") { Task { await load() } }
                                .disabled(loading)
                        }
                        if loading { ProgressView() }
                        if let error { MonoWarning(error) }
                    } else {
                        Text("Смены до выбранного момента не добавятся. Дата привязки цикла на это не влияет.")
                    }
                } header: { Text("Начало учёта") }
                if mode == .history, let preview, let selected { history(preview, selection: selected) }
            } else if let consent = policy.consent {
                Section {
                    RegionalDateText(consent.firstStart, format: .dateTime.year().month().day().hour().minute(),
                                     time: .shortened)
                    Text("Новые смены не будут открываться автоматически. Существующие записи и время окончания активных смен сохранятся.")
                } header: { Text("Начало учёта") }
            }
            Section {
                if overlap {
                    MonoWarning("Есть пересечение с другой сменой. Проверьте границы и подтвердите пересечение.")
                    Toggle("Сохранить с пересечением", isOn: $accepted)
                }
                if !enabling {
                    Toggle("Отключить автоучёт", isOn: $confirmed).accessibilityIdentifier("auto.disable")
                } else if mode == .history {
                    Toggle("Добавить только выбранные смены и начать автоучёт с момента сохранения", isOn: $confirmed)
                        .disabled(preview == nil)
                } else {
                    Toggle("Включить автоучёт", isOn: $confirmed).accessibilityIdentifier("auto.confirm")
                }
            }
        }
        .tint(session.state.preferences.accent.switchTint)
        .environment(\.timeZone, TimeZone(identifier: policy.zone) ?? .gmt)
        .onChange(of: mode) { _, _ in reset() }
        .onChange(of: since) { _, _ in reset() }
        .onChange(of: start) { _, _ in reset() }
        .onChange(of: selected) { _, _ in confirmed = false; accepted = false; overlap = false }
        .sheet(item: $adjusting) { row in
            HistoryAdjustment(period: row, choice: selected?[row.id]) { span in
                if let preview { selected?.set(.adjusted(span), for: row, on: preview) }
            }
        }
    }

    private func reset() {
        preview = nil
        selected = nil
        confirmed = false
        accepted = false
        overlap = false
        error = nil
    }

    @ViewBuilder private func history(_ review: HistoryPreview, selection: HistorySelection) -> some View {
        Section {
            if selection.range != review.starts {
                RegionalDateText(selection.range.start, format: .dateTime.year().month().day().hour().minute(),
                                 time: .shortened)
                RegionalDateText(selection.range.end, format: .dateTime.year().month().day().hour().minute(),
                                 time: .shortened)
                Text("Период разделён на части. Выбор сохраняется при переходе между ними.")
                pages(review, selection: selection)
                Text("Текущая часть").font(.headline)
            }
            RegionalDateText(review.starts.start, format: .dateTime.year().month().day().hour().minute(),
                             time: .shortened)
            RegionalDateText(review.starts.end, format: .dateTime.year().month().day().hour().minute(),
                             time: .shortened)
            MonoValueLine("Пропущено", value: String(review.candidates.count))
            MonoValueLine("По плану", value: workDuration(review.candidates.reduce(0) { $0 + $1.span.seconds }))
            if !review.warnings.isEmpty {
                MonoWarning("Есть особенности местного времени или изменения без исходной смены. Проверьте график.")
            }
            if session.state.preferences.modules.contains(.earnings) {
                MonoWarning("Денежный прогноз пока недоступен.")
            }
            Text("Существующие записи сохранятся. Отметьте только отработанные смены. Текущую смену можно оставить открытой по плану.")
        } header: { Text("Период проверки") }
        ForEach(review.candidates) { row in
            Section {
                Toggle(isOn: Binding(get: { selected?[row.id] != nil }, set: { value in
                    selected?.set(value ? .asPlanned : nil, for: row, on: review)
                })) { Text(verbatim: row.title) }
                let span = interval(row)
                RegionalDateText(span.start, format: .dateTime.year().month().day().hour().minute(),
                                 time: .shortened)
                RegionalDateText(span.end, format: .dateTime.year().month().day().hour().minute(),
                                 time: .shortened)
                Text(verbatim: workDuration(span.seconds)).font(.subheadline)
                if case .adjusted = selected?[row.id] {
                    Button("Вернуть время по плану") { selected?.set(.asPlanned, for: row, on: review) }
                }
                Button("Уточнить факт") { adjusting = row }
            }
        }
        Section {
            if selection.range != review.starts {
                pages(review, selection: selection)
                Text("Итого за все части").font(.headline)
            }
            MonoValueLine("Выбрано", value: String(selection.count))
            MonoValueLine("Сумма интервалов", value: workDuration(selection.seconds))
        }
    }

    @ViewBuilder private func pages(_ page: HistoryPreview, selection: HistorySelection) -> some View {
        if let previous = selection.previous(before: page.starts.start) {
            Button("Предыдущая часть") { Task { await load(previous) } }.disabled(loading)
        }
        if let next = selection.page(from: page.starts.end) {
            Button("Следующая часть") { Task { await load(next) } }.disabled(loading)
        }
    }

    private func interval(_ row: PlannedPeriod) -> WorkInterval {
        if case .adjusted(let span) = selected?[row.id] { return span }
        return row.span
    }

    private func load(_ page: WorkInterval? = nil) async {
        guard !loading else { return }
        if page == nil {
            reset()
            guard let range = WorkInterval(start: since, end: .now) else {
                error = "Проверьте время"
                return
            }
            selected = HistorySelection(range: range)
        }
        guard let period = selected?.range, let range = page ?? selected?.page(from: since) else { return }
        confirmed = false
        error = nil
        loading = true
        defer { loading = false }
        do {
            let review = try await session.tracker.history(for: policy.profile, range: range)
            if mode == .history, period == selected?.range { preview = review }
        } catch {
            if period == selected?.range { self.error = trackingMessage(error) }
        }
    }

    private func save() async -> LocalizedStringKey? {
        guard ready else { return "Проверьте параметры автоучёта." }
        let operation: TrackingOperation = enabling
            ? .enable(firstStart: mode == .future ? start : nil, history: mode == .history ? selected : nil)
            : .disable
        do {
            try await session.submit(operation, policy: policy, acceptingConflicts: accepted)
            return nil
        } catch TrackingIssue.conflict {
            overlap = true
            return "Есть пересечение с другой сменой. Проверьте границы и подтвердите пересечение."
        } catch { return trackingMessage(error) }
    }
}

private struct HistoryAdjustment: View {
    @State private var start: Date
    @State private var end: Date
    let apply: (WorkInterval) -> Void

    init(period: PlannedPeriod, choice: HistoryPreview.Choice?, apply: @escaping (WorkInterval) -> Void) {
        let span: WorkInterval
        if case .adjusted(let value) = choice { span = value } else { span = period.span }
        _start = State(initialValue: span.start)
        _end = State(initialValue: min(span.end, .now))
        self.apply = apply
    }

    var body: some View {
        MonoEditorSheet("Уточнить факт", hasChanges: true, isValid: start < end && end <= .now) {
            guard let span = WorkInterval(start: start, end: end), end <= .now else { return "Проверьте время" }
            apply(span)
            return nil
        } content: {
            DatePicker("Начало", selection: $start, in: ...Date.now)
            DatePicker("Окончание", selection: $end, in: ...Date.now)
            Text("После сохранения эта смена будет выбрана для добавления.")
            if start >= end { MonoWarning("Проверьте время") }
        }
    }
}

func workDuration(_ seconds: TimeInterval) -> String {
    ShiftDisplay.duration(seconds)
}
