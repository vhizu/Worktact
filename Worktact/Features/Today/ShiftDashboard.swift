import SwiftUI

private struct ShiftRoute: Identifiable {
    let shift: ActualShift
    let policy: TrackingPolicy
    var id: UUID { shift.id }
}

struct ShiftDashboard: View {
    @Environment(\.regionalDisplay) private var region
    let profile: WorkProfile
    let snapshot: TrackingSnapshot
    @Environment(Session.self) private var session
    @Environment(\.profileLabels) private var titles
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var selectedID: UUID?
    @State private var actions = ShiftActions()
    @State private var details: ShiftRoute?
    @State private var draft: ShiftDraft?

    private var cards: [CardPlacement] {
        session.state.preferences.availableCards.filter(\.visible)
    }

    private var upcomingVisible: Bool { cards.contains { $0.id == .upcoming } }
    private var progressVisible: Bool { cards.contains { $0.id == .progress } }

    private var names: [UUID: String] {
        Dictionary(uniqueKeysWithValues: session.state.active.map { ($0.id, $0.name) })
    }

    private var activeIDs: Set<UUID> {
        Set(snapshot.shifts.compactMap { item in
            if case .working = item.phase { return item.id }
            return nil
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.inset) {
            if let overview = try? snapshot.overview(profile: profile.id, selectedID: selectedID),
               let actual = session.state.active.first(where: { $0.id == overview.profile }),
               let policy = snapshot.policies[actual.id] {
                if overview.active.count > 1 {
                    selector(overview)
                }
                if !overview.needsSelection {
                    dashboard(overview, actual: actual, policy: policy)
                }
            } else {
                MonoNotice(.error, "Не удалось проверить состояние смен. Обновите данные.")
                retry
            }
        }
        .onChange(of: profile.id) { _,_ in selectedID = nil }
        .onChange(of: activeIDs) { _, _ in selectedID = nil }
        .sheet(item: $details) { route in ShiftDetails(shift: route.shift, policy: route.policy) }
        .sheet(item: $draft) { value in ShiftDraftSheet(value) }
        .modifier(ShiftFeedback(actions: actions))
    }

    private var retry: some View {
        Button("Обновить") { Task { await session.refreshWork() } }
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .accessibilityIdentifier("shift.refresh")
    }

    @ViewBuilder private func selector(_ overview: ShiftOverview) -> some View {
        MonoCard {
            if let selected = overview.selected,
               let caption = overview.actionOwner(for: selected.id, names: names, titles: titles) {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: Mono.Space.tight) {
                        Text("Действия для смены")
                        Text(verbatim: caption)
                    }
                    .font(Mono.action)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                } else {
                    LabeledContent("Действия для смены", value: caption)
                        .font(Mono.action)
                }
            } else {
                MonoWarning("Активны несколько смен. Выберите смену для действий.")
            }
            ForEach(overview.active) { item in
                if let owner = session.state.active.first(where: { $0.id == item.profile }),
                   let start = item.phase.start {
                    let selected = item.id == overview.selected?.id
                    let caption = overview.actionOwner(for: item.id, names: names, titles: titles) ?? owner.name
                    let date = region.stamp(start, zone: item.zone, exact: true)
                    let kindID = item.rest.sessions.first { $0.end == nil }?.kindID
                    let kind = item.rest.policy.kinds.first { $0.id == kindID }
                    let qualifier = distinction(for: item, in: overview, owner: owner.name, stamp: date)
                    let description = [item.planned?.title, date, qualifier, kind?.name].compactMap { $0 }.joined(separator: " · ")
                    Button {
                        selectedID = item.id
                    } label: {
                        HStack(spacing: Mono.Space.small) {
                            MonoRow(title: Text(verbatim: caption), symbol: owner.icon.rawValue,
                                    detail: Text(verbatim: description), symbolColor: owner.color.color)
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .accessibilityHidden(true)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(Text(verbatim: caption))
                    .accessibilityValue(Text(verbatim: description))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("shift.select")
                }
            }
        }
    }

    private func distinction(for item: ActualShift, in overview: ShiftOverview, owner: String, stamp: String) -> String? {
        let matches = overview.active.filter { other in
            guard let start = other.phase.start,
                  session.state.active.first(where: { $0.id == other.profile })?.name == owner else { return false }
            return region.stamp(start, zone: other.zone, exact: true) == stamp
        }
        guard matches.count > 1, case .working(_, let deadline?) = item.phase else { return nil }
        return "→ " + region.stamp(deadline, zone: item.zone, exact: true)
    }

    private func showLast(_ item: ActualShift) -> Bool {
        guard case .finished(let span) = item.phase, let zone = TimeZone(identifier: item.zone) else { return false }
        if item.rest.sessions.contains(where: { $0.end == nil }) { return true }
        let calendar = WorkCalendar(timeZone: zone)
        return calendar.localDay(containing: span.end) == calendar.localDay(containing: snapshot.asOf)
    }

    @ViewBuilder private func dashboard(_ info: ShiftOverview, actual: WorkProfile, policy: TrackingPolicy) -> some View {
        let caption = info.selected.flatMap { info.actionOwner(for: $0.id, names: names, titles: titles) }
        let owner = caption ?? titles[actual.id] ?? actual.name
        let layout = cards
        let split = layout.firstIndex { $0.id == .upcoming || $0.id == .mascot || $0.id == .entries } ?? layout.endIndex
        if let shift = info.selected, !progressVisible {
            MonoRow(title: Text(verbatim: owner), symbol: actual.icon.rawValue,
                    detail: shift.rest.sessions.contains { $0.end == nil } ? Text("Перерыв") : Text("Смена идёт"))
        }
        if !info.clockIssues.isEmpty {
            MonoWarning("Проверьте системное время и обновите данные.")
            retry
        }
        ForEach(layout.prefix(split)) { item in
            card(item.id, info: info, actual: actual, owner: owner)
        }
        if let shift = info.selected {
            let caption = info.active.count > 1 || actual.id != profile.id || owner != actual.name ? owner : nil
            if info.target != nil {
                breakControls(shift, policy: policy, caption: caption)
            }
            Button {
                details = ShiftRoute(shift: shift, policy: policy)
            } label: {
                actionLabel("Смена", caption)
            }
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .accessibilityIdentifier("shift.details")
            if info.target != nil {
                Button(role: .destructive) {
                    actions.finish(shift, policy: policy, in: session, region: region)
                } label: {
                    actionLabel("Завершить смену", caption)
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                .accessibilityIdentifier("shift.finish")
            }
            if let requested = snapshot.policies[profile.id] {
                DisclosureGroup("Ещё одна смена") {
                    VStack(alignment: .leading, spacing: Mono.Space.small) {
                        Text(verbatim: titles[profile.id] ?? profile.name).font(Mono.action)
                        plannedStarts(for: profile, policy: requested)
                        manual(requested, secondary: true)
                    }.padding(.top, Mono.Space.small)
                }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityIdentifier("shift.additional")
            }
        } else {
            if let last = info.last, showLast(last) {
                summary(last, policy: policy)
            }
            plannedStarts(for: actual, policy: policy)
            manual(policy, secondary: !info.currentPlan.isEmpty)
            if let last = info.last, !showLast(last) {
                summary(last, policy: policy)
            }
        }
        ForEach(layout.dropFirst(split)) { item in
            card(item.id, info: info, actual: actual, owner: owner)
        }
    }

    @ViewBuilder private func card(_ id: TodayCard, info: ShiftOverview, actual: WorkProfile, owner: String) -> some View {
        switch id {
        case .progress:
            if let selected = info.selected {
                ShiftLiveCard(shift: selected, owner: owner, asOf: snapshot.asOf)
            } else if let last = info.last, showLast(last) {
                ShiftCompletedCard(shift: last, owner: owner, asOf: snapshot.asOf)
            } else {
                ShiftIdleCard(owner: owner, zone: actual.zone, asOf: snapshot.asOf,
                              next: upcomingVisible ? info.upcoming : nil, hasCurrentPlan: !info.currentPlan.isEmpty)
            }
        case .rest:
            if let selected = info.selected {
                ShiftRestCard(shift: selected, asOf: snapshot.asOf, primaryHidden: !progressVisible)
            }
        case .upcoming:
            if let next = info.upcoming { ShiftUpcomingCard(next: next, snapshot: snapshot) }
        case .mascot:
            MonoCard { Label("Спокойного дня", systemImage: "sun.max") }
        case .income:
            TodayIncome(profile: actual, shift: info.selected?.id, owner: owner).id(actual.id)
        case .entries:
            TodayEntries(profile: actual, shift: info.selected?.id, owner: owner).id(actual.id)
        }
    }

    private func summary(_ item: ActualShift, policy: TrackingPolicy) -> some View {
        Button {
            details = ShiftRoute(shift: item, policy: policy)
        } label: {
            if item.rest.sessions.contains(where: { $0.end == nil }) {
                Label("Уточнить перерыв", systemImage: "exclamationmark.triangle")
            } else {
                Label("Итог последней смены", systemImage: "clock.arrow.circlepath")
            }
        }
        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
        .accessibilityIdentifier("shift.summary")
    }

    @ViewBuilder private func plannedStarts(for owner: WorkProfile, policy: TrackingPolicy) -> some View {
        let linked = Set(snapshot.shifts.compactMap { $0.planned?.id })
        let current = snapshot.periods.filter {
            $0.id.profile == owner.id && $0.span.contains(snapshot.asOf) && !linked.contains($0.id)
        }
        ForEach(current) { item in
            MonoCard {
                Text(verbatim: item.title).font(Mono.heading)
                Text(verbatim: region.interval(item.span, zone: item.zone))
                if snapshot.conflicts.contains(item.id) { MonoWarning("Пересечение с другой сменой") }
                Button("Начать по графику сейчас") {
                    actions.request(.start(plan: item, at: nil, until: nil), policy: policy, in: session,
                                    context: region.interval(item.span, zone: item.zone))
                }
                .buttonStyle(MonoPrimaryStyle())
                .accessibilityIdentifier("shift.plan.start")
                Button("Отметить пропуск", role: .destructive) {
                    actions.request(.skip(item), policy: policy, in: session, prompt: .skip,
                                    context: region.interval(item.span, zone: item.zone))
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                .accessibilityIdentifier("shift.plan.skip")
            }
        }
    }

    @ViewBuilder private func manual(_ policy: TrackingPolicy, secondary: Bool) -> some View {
        Button(secondary ? LocalizedStringKey("Начать внеплановую смену") : LocalizedStringKey("Начать смену")) {
            actions.request(.start(plan: nil, at: nil, until: nil), policy: policy, in: session,
                            context: region.stamp(.now, zone: policy.zone, exact: true))
        }
        .buttonStyle(MonoPrimaryStyle(emphasis: secondary ? .secondary : .primary))
        .accessibilityIdentifier("shift.start")
        Button("Начать с указанного времени") {
            draft = ShiftDraft(.start, policy: policy)
        }
        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
        .accessibilityIdentifier("shift.start.custom")
        Button("Добавить прошедшую смену") {
            draft = ShiftDraft(.add, policy: policy)
        }
        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
        .accessibilityIdentifier("shift.add")
    }

    private func actionLabel(_ title: LocalizedStringKey, _ caption: String?, kind: String? = nil) -> some View {
        VStack(spacing: Mono.Space.tight) {
            Text(title)
            if let kind { Text(verbatim: kind).font(Mono.detail) }
            if let caption { Text(verbatim: caption).font(Mono.detail.weight(.semibold)) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func breakControls(_ shift: ActualShift, policy: TrackingPolicy, caption: String?) -> some View {
        let rules = shift.rest.policy
        if let ongoing = shift.rest.sessions.first(where: { $0.end == nil }) {
            Button {
                actions.request(.edit(ShiftTarget(shift), .finishBreak(ongoing.id)), policy: policy, in: session)
            } label: {
                actionLabel("Закончить перерыв", caption)
            }
            .buttonStyle(MonoPrimaryStyle())
            .accessibilityIdentifier("shift.break.end")
        } else {
            let preferred = rules.kinds.count == 1 ? rules.kinds.first : rules.kinds.first { $0.id == rules.defaultKind }
            if let preferred {
                Button {
                    actions.request(.edit(ShiftTarget(shift), .startBreak(preferred.id)), policy: policy, in: session)
                } label: {
                    actionLabel("Начать перерыв", caption, kind: rules.kinds.count > 1 ? preferred.name : nil)
                }
                .buttonStyle(MonoPrimaryStyle())
                .accessibilityIdentifier("shift.break.start")
            }
            if rules.kinds.count > 1 {
                Menu {
                    ForEach(rules.kinds) { kind in
                        Button {
                            actions.request(.edit(ShiftTarget(shift), .startBreak(kind.id)), policy: policy, in: session)
                        } label: { Text(verbatim: kind.name) }
                    }
                } label: {
                    HStack {
                        actionLabel(preferred == nil ? "Начать перерыв" : "Другой вид перерыва", caption)
                        Image(systemName: "chevron.down").accessibilityHidden(true)
                    }
                    .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(MonoPrimaryStyle(emphasis: preferred == nil ? .primary : .secondary))
                .accessibilityIdentifier(preferred == nil ? "shift.break.start" : "shift.break.choose")
            } else if rules.kinds.isEmpty {
                MonoNotice(.info, "Для этой смены виды перерывов не заданы.")
            }
        }
    }
}
