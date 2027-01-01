import SwiftUI

struct ShiftLiveCard: View {
    @Environment(\.regionalDisplay) private var region
    let shift: ActualShift
    let owner: String
    let asOf: Date

    var body: some View {
        MonoTicker(start: asOf) { date in
            if let meter = try? ShiftMeter(shift, now: date) {
                switch meter.primary {
                case let .working(elapsed, remaining):
                    MonoStatusCard("Смена идёт", symbol: "clock.fill", profile: Text(verbatim: owner)) {
                        if let remaining {
                            MonoMetric(label: "До окончания", value: Text(verbatim: ShiftDisplay.duration(remaining, countdown: true)))
                            if let progress = meter.progress {
                                ProgressView(value: progress)
                                    .tint(Mono.ink)
                                    .accessibilityLabel(Text("Прогресс смены"))
                            }
                            ShiftLine("Прошло", Text(verbatim: ShiftDisplay.duration(elapsed)))
                        } else {
                            MonoMetric(label: "Прошло", value: Text(verbatim: ShiftDisplay.duration(elapsed)))
                        }
                        bounds
                    }
                case let .resting(elapsed, targetRemaining):
                    MonoStatusCard("Перерыв", symbol: "cup.and.saucer.fill", profile: Text(verbatim: owner)) {
                        if let remaining = targetRemaining {
                            MonoMetric(label: remaining < 0 ? "Сверх цели" : "До цели перерыва",
                                       value: Text(verbatim: ShiftDisplay.duration(abs(remaining), countdown: remaining > 0)))
                            ShiftLine("Прошло", Text(verbatim: ShiftDisplay.duration(elapsed)))
                        } else {
                            MonoMetric(label: "Прошло", value: Text(verbatim: ShiftDisplay.duration(elapsed)))
                        }
                        if let active = meter.rest.active,
                           let kind = shift.rest.policy.kinds.first(where: { $0.id == active.kindID }) {
                            Text(verbatim: kind.name).font(Mono.action)
                            ShiftLine("Начало перерыва", Text(verbatim: region.stamp(active.start, zone: shift.zone)))
                        }
                        if let remaining = meter.rest.remainingSeconds {
                            ShiftLine(remaining < 0 ? "Превышение лимита" : "Остаток отдыха",
                                      Text(verbatim: ShiftDisplay.duration(abs(remaining), countdown: remaining > 0)))
                        }
                        if case .working(_, let deadline) = shift.phase, let deadline {
                            ShiftLine("Окончание смены", Text(verbatim: region.stamp(deadline, zone: shift.zone)))
                        } else {
                            ShiftLine("С начала смены", Text(verbatim: ShiftDisplay.duration(meter.elapsed)))
                        }
                    }
                case .finished:
                    MonoStatusCard("Смена завершена", symbol: "checkmark.circle", profile: Text(verbatim: owner)) {
                        Text("Обновляем итог")
                    }
                }
            } else {
                MonoWarning("Проверьте системное время и обновите данные.")
            }
        }
    }

    @ViewBuilder private var bounds: some View {
        if case let .working(start, deadline) = shift.phase {
            if let plan = shift.planned {
                Text(verbatim: plan.title).font(Mono.action)
                ShiftLine("По плану", Text(verbatim: region.interval(plan.span, zone: shift.zone)))
            }
            ShiftLine("Фактическое начало", Text(verbatim: region.stamp(start, zone: shift.zone)))
            if let deadline, deadline != shift.planned?.span.end {
                ShiftLine("Ожидаемое окончание", Text(verbatim: region.stamp(deadline, zone: shift.zone)))
            }
            Text(shift.source.shiftCaption).font(Mono.detail).foregroundStyle(Mono.muted)
        }
    }
}

struct ShiftRestCard: View {
    let shift: ActualShift
    let asOf: Date
    let primaryHidden: Bool

    var body: some View {
        MonoTicker(start: asOf) { date in
            if let meter = try? ShiftMeter(shift, now: date) {
                MonoCard {
                    if primaryHidden, case let .resting(elapsed, remaining) = meter.primary {
                        if let remaining {
                            MonoMetric(label: remaining < 0 ? "Сверх цели" : "До цели перерыва",
                                       value: Text(verbatim: ShiftDisplay.duration(abs(remaining), countdown: remaining > 0)))
                        } else {
                            MonoMetric(label: "Перерыв", value: Text(verbatim: ShiftDisplay.duration(elapsed)))
                        }
                    }
                    if let remaining = meter.rest.remainingSeconds {
                        if remaining < 0 {
                            MonoWarning("Общий лимит отдыха превышен")
                        }
                        if primaryHidden || meter.rest.active == nil {
                            Text(remaining < 0 ? LocalizedStringKey("Превышение лимита") : LocalizedStringKey("Остаток отдыха"))
                                .font(Mono.detail).foregroundStyle(Mono.muted)
                            Text(verbatim: ShiftDisplay.duration(abs(remaining), countdown: remaining > 0))
                                .font(Mono.figure)
                        }
                        ShiftLine("В общем лимите", Text(verbatim: ShiftDisplay.duration(meter.rest.countedSeconds)))
                    } else {
                        Label("Без общего лимита", systemImage: "cup.and.saucer")
                            .font(Mono.action)
                    }
                    ShiftLine("Перерывы за смену", Text(verbatim: ShiftDisplay.duration(meter.rest.allSeconds)))
                }
            }
        }
    }
}

struct ShiftCompletedCard: View {
    @Environment(\.regionalDisplay) private var region
    let shift: ActualShift
    let owner: String
    let asOf: Date

    var body: some View {
        MonoStatusCard("Смена завершена", symbol: "checkmark.circle.fill", profile: Text(verbatim: owner)) {
            if let meter = try? ShiftMeter(shift, now: asOf) {
                if let work = meter.displayedWorkSeconds {
                    MonoMetric(label: "Чистое время работы", value: Text(verbatim: ShiftDisplay.duration(work)))
                } else {
                    MonoWarning("Уточните окончание перерыва для расчёта рабочих часов.")
                }
                ShiftLine("Длительность", Text(verbatim: ShiftDisplay.duration(meter.elapsed)))
                ShiftLine("Учтённые перерывы", Text(verbatim: ShiftDisplay.duration(meter.rest.allSeconds)))
            }
            if case .finished(let span) = shift.phase {
                ShiftLine("Фактическое время", Text(verbatim: region.interval(
                    span, zone: shift.zone, exact: true, fractions: span.seconds < 1
                )))
            }
            Text(shift.source.shiftCaption).font(Mono.detail).foregroundStyle(Mono.muted)
        }
    }
}

struct ShiftIdleCard: View {
    @Environment(\.regionalDisplay) private var region
    let owner: String
    let zone: String
    let asOf: Date
    let next: PlannedPeriod?
    let hasCurrentPlan: Bool

    var body: some View {
        MonoStatusCard("Вне смены", symbol: "clock", profile: Text(verbatim: owner)) {
            if hasCurrentPlan {
                Text("По графику сейчас рабочее время").font(Mono.heading)
            } else if let next {
                MonoTicker(start: asOf) { date in
                    let remaining = next.span.start.timeIntervalSince(date)
                    if remaining > 0 {
                        MonoMetric(label: "До начала", value: Text(verbatim: ShiftDisplay.duration(remaining, countdown: true)))
                    } else {
                        Text("Пора начинать смену").font(Mono.heading)
                    }
                }
                Text(verbatim: next.title).font(Mono.action)
                Text(verbatim: region.stamp(next.span.start, zone: next.zone))
                if let offDays = ShiftDisplay.offDays(before: next, from: asOf), offDays > 0 {
                    ShiftLine("Полных дней до смены", Text(offDays, format: .number))
                }
            } else {
                Text(verbatim: zone).font(Mono.detail)
            }
        }
    }
}

struct ShiftUpcomingCard: View {
    @Environment(\.regionalDisplay) private var region
    let next: PlannedPeriod
    let snapshot: TrackingSnapshot

    private var sameDay: [PlannedPeriod] {
        guard let zone = TimeZone(identifier: next.zone) else { return [next] }
        let calendar = WorkCalendar(timeZone: zone)
        let day = calendar.localDay(containing: next.span.start)
        let linked = Set(snapshot.shifts.compactMap { $0.planned?.id })
        return snapshot.periods.filter {
            $0.id.profile == next.id.profile && !linked.contains($0.id) &&
            $0.span.start >= next.span.start && calendar.localDay(containing: $0.span.start) == day
        }.sorted {
            $0.span.start == $1.span.start ? $0.id.storageKey < $1.id.storageKey : $0.span.start < $1.span.start
        }
    }

    var body: some View {
        MonoCard {
            Text("Следующая смена").font(Mono.detail).foregroundStyle(Mono.muted)
            ForEach(sameDay) { plan in
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Text(verbatim: plan.title).font(Mono.action)
                    Text(verbatim: region.interval(plan.span, zone: plan.zone)).font(Mono.detail)
                    ShiftLine("Длительность", Text(verbatim: ShiftDisplay.duration(plan.span.seconds)))
                    if snapshot.conflicts.contains(plan.id) {
                        MonoWarning("Пересечение с другой сменой")
                    }
                }.accessibilityElement(children: .combine)
                    .accessibilityIdentifier("shift.upcoming.part")
            }
        }
    }
}
