import SwiftUI

struct WorkHistory: View {
    @Environment(\.regionalDisplay) private var region
    @Environment(Session.self) private var session
    @State private var chosen: UUID
    @State private var month = Date.now
    @State private var page: TrackingPage?
    @State private var coverage = IntervalSet([])
    @State private var failure: LocalizedStringKey?
    @State private var detail: ActualShift?

    init(profile: WorkProfile) {
        _chosen = State(initialValue: profile.id)
    }

    private struct Request: Equatable {
        let id: UUID
        let revision: Int
        let month: Date
    }

    private var profile: WorkProfile? { session.state.profiles.first { $0.id == chosen } }

    var body: some View {
        let titles = session.state.profileTitles
        List {
            Section {
                Picker("Профиль", selection: $chosen) {
                    ForEach(session.state.profiles) { owner in
                        Label(titles[owner.id] ?? owner.name, systemImage: owner.archived ? "archivebox" : owner.icon.rawValue)
                            .tag(owner.id)
                    }
                }
                if let profile {
                    if profile.archived { Text("Архивный профиль доступен для просмотра.") }
                    Text(verbatim: profile.zone).font(.footnote).foregroundStyle(.secondary)
                    NavigationLink("Статистика за период") { WorkStatistics(profile: profile) }
                }
            }
            if let profile {
                Section {
                    HStack {
                        Button { move(-1, profile) } label: {
                            Image(systemName: "chevron.backward").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Предыдущий месяц")
                        Spacer()
                        Text(month, format: .dateTime.year().month(.wide)).font(.headline)
                        Spacer()
                        Button { move(1, profile) } label: {
                            Image(systemName: "chevron.forward").frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("Следующий месяц")
                    }.buttonStyle(.plain)
                    DatePicker("Перейти к дате", selection: $month, displayedComponents: [.date])
                }
                Section("Фактические смены") {
                    if let failure {
                        MonoWarning(failure)
                        Button("Повторить") { Task { await reload() } }
                    } else if let page {
                        let rows = page.actuals(in: coverage)
                        if rows.isEmpty { Text("За этот месяц нет записей.") }
                        ForEach(rows.reversed()) { item in
                            Button { detail = item } label: { row(item, page: page) }
                                .accessibilityIdentifier("history.shift")
                        }
                    } else { ProgressView() }
                }
            }
        }
        .navigationTitle("История смен")
        .environment(\.timeZone, TimeZone(identifier: profile?.zone ?? "UTC") ?? .gmt)
        .task(id: Request(id: chosen, revision: session.state.revision, month: month)) { await reload() }
        .sheet(item: $detail) { item in
            if let policy = session.tracking?.policies[item.profile] {
                ShiftDetails(shift: item, policy: policy)
            } else {
                ShiftDetails(shift: item, policy: TrackingPolicy(profile: item.profile, zone: item.zone, breaks: item.rest.policy))
            }
        }
    }

    private func move(_ step: Int, _ profile: WorkProfile) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: profile.zone) ?? .gmt
        if let date = calendar.date(byAdding: .month, value: step, to: month) { month = date }
    }

    private func reload() async {
        failure = nil
        page = nil
        guard let profile else { return }
        do {
            let included = try CalendarSlice.monthCoverage(of: month, in: profile.zone)
            guard let span = included.envelope else { throw PlanError.invalidRange }
            let result = try await session.tracker.page(for: [profile.id], range: span)
            if !Task.isCancelled, profile.id == chosen {
                coverage = included
                page = result
            }
        } catch { if !Task.isCancelled { failure = trackingMessage(error) } }
    }

    private func row(_ item: ActualShift, page: TrackingPage) -> some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            if let plan = item.planned { Text(verbatim: plan.title).font(.headline) }
            Text(item.source.shiftCaption).font(.subheadline)
            switch item.phase {
            case .working(let start, _):
                Text("Смена идёт").bold()
                Text(verbatim: region.stamp(start, zone: item.zone))
            case .finished(let span):
                Text(verbatim: region.interval(span, zone: item.zone, exact: true, fractions: span.seconds < 1))
                if let value = try? ShiftMeter(item, now: page.asOf), let worked = value.displayedWorkSeconds {
                    ShiftLine("Отработано", Text(verbatim: workDuration(worked)))
                } else { MonoWarning("Уточните время перерывов") }
            case .skipped:
                Text("Пропуск")
                if let plan = item.planned { Text(verbatim: region.interval(plan.span, zone: item.zone)) }
            }
            if page.factConflicts.contains(item.id) { MonoWarning("Пересечение") }
        }
        .frame(minHeight: 44)
        .multilineTextAlignment(.leading)
    }
}
