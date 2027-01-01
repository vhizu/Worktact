import SwiftUI

struct PayShiftSourceScreen: View {
    @Environment(\.profileLabels) private var profileLabels
    let page: PayPage
    let projection: PayProjection
    let selection: PayShiftSources.Selection
    @State private var sources: PayShiftSources?
    @State private var failed = false
    @State private var retry = UUID()

    private struct Request: Equatable {
        let read: UUID
        let selection: PayShiftSources.Selection
        let retry: UUID
    }

    var body: some View {
        let request = Request(read: page.readID, selection: selection, retry: retry)
        List {
            if let sources, sources.selection == selection {
                if sources.entries.count == 1, let entry = sources.entries.first {
                    PayShiftDetail(page: page, sources: sources, entry: entry)
                } else {
                    Section {
                        Text(verbatim: profileLabels[page.profile.id] ?? page.profile.name).font(Mono.heading)
                        if case .interval(_, _, let span) = selection {
                            PayReviewLine("Оплачиваемый интервал") { PaySourceTime(span: span, zone: sources.zone) }
                        }
                        Text(verbatim: sources.zone).font(Mono.detail).foregroundStyle(Mono.muted)
                    }
                    Section("Связанные смены") {
                        ForEach(sources.entries) { entry in
                            NavigationLink {
                                List { PayShiftDetail(page: page, sources: sources, entry: entry) }
                                    .navigationTitle("Источник расчёта")
                            } label: {
                                VStack(alignment: .leading, spacing: Mono.Space.small) {
                                    Text(entry.kind.title).font(Mono.action)
                                    if !entry.name.isEmpty { Text(verbatim: entry.name) }
                                    ForEach(entry.selected, id: \.self) { span in
                                        PaySourceTime(span: span, zone: sources.zone)
                                    }
                                }
                            }
                            .accessibilityIdentifier("pay.source.row")
                        }
                    }
                }
            } else if failed {
                MonoWarning("Не удалось сверить время смены с расчётом. Обновите данные заработка.")
                Button("Повторить") { retry = UUID() }
            } else { ProgressView("Сверяем время смен") }
        }
        .navigationTitle("Источник расчёта")
        .task(id: request) {
            sources = nil
            failed = false
            do {
                let result = try await PayShiftSources.load(page: page, projection: projection, selection: selection)
                try Task.checkCancellation()
                sources = result
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}

private extension PayShiftSources.Entry.Kind {
    var title: LocalizedStringKey {
        switch self {
        case .closed: "Завершённая смена"
        case .ongoing: "Текущая смена, отработано"
        case .remainder: "Прогноз по текущей смене"
        case .plan: "Плановая смена"
        }
    }
}

private struct PaySourceTime: View {
    @Environment(\.regionalDisplay) private var region
    let span: WorkInterval
    let zone: String

    var body: some View {
        Text(verbatim: region.interval(span, zone: zone, exact: true, fractions: true))
            .font(Mono.detail).monospacedDigit().fixedSize(horizontal: false, vertical: true)
    }
}

private struct PayShiftDetail: View {
    @Environment(\.profileLabels) private var profileLabels
    let page: PayPage
    let sources: PayShiftSources
    let entry: PayShiftSources.Entry

    private var stage: LocalizedStringKey {
        if case .interval(_, .combined, _) = sources.selection { return "Прогноз с учётом факта" }
        return "Фактические начисления"
    }

    var body: some View {
        Section {
            Text(verbatim: profileLabels[page.profile.id] ?? page.profile.name).font(Mono.heading)
            Text(entry.kind.title).font(Mono.action)
            if entry.name.isEmpty { Text("Без типа смены") }
            else { Text(verbatim: entry.name) }
            Text(verbatim: sources.zone).font(Mono.detail).foregroundStyle(Mono.muted)
            if entry.kind == .remainder, let start = entry.actualStart, let zone = TimeZone(identifier: sources.zone) {
                PayReviewLine("Начало смены") { PayEventText(instant: start, zone: zone) }
            }
            ForEach(entry.source, id: \.self) { span in PaySourceTime(span: span, zone: sources.zone) }
            DisclosureGroup("Идентификатор источника") {
                switch entry.id.origin {
                case .fact(let id): Text(verbatim: id.uuidString)
                case .plan(let key): Text(verbatim: key)
                }
            }
            .font(Mono.detail).textSelection(.enabled)
            .accessibilityIdentifier("pay.source.identity")
            if page.profile.archived { Text("Архивный профиль доступен для просмотра.") }
            if page.archiveHistoryIncomplete {
                MonoWarning("Дата архивирования неизвестна. В этом периоде план и начисления за полный период могут быть неполными. Проверьте записи и выплаты.")
            }
        }
        Section("Учтено в выбранной строке") {
            if case .statistic(let row) = sources.selection { PayDateText(day: row.day) }
            ForEach(entry.selected, id: \.self) { span in PaySourceTime(span: span, zone: sources.zone) }
            PayReviewLine("Оплачиваемое время") {
                Text(Duration.milliseconds(entry.milliseconds),
                     format: .units(allowed: [.hours, .minutes, .seconds, .milliseconds], width: .abbreviated))
            }
            if case .statistic(let row) = sources.selection {
                PayAmountRow("Начислено за время", row.timedGross)
            }
        }
        Section("В границах периода и версии") {
            ForEach(entry.context, id: \.self) { span in PaySourceTime(span: span, zone: sources.zone) }
            ForEach(entry.breaks, id: \.interval) { pause in
                let label: LocalizedStringKey = pause.paid ? "Оплачиваемый перерыв" : "Неоплачиваемый перерыв"
                PayReviewLine(label) { PaySourceTime(span: pause.interval, zone: sources.zone) }
            }
            if !entry.breaks.isEmpty {
                Text("Оплачиваемые перерывы входят в расчёт времени. Неоплачиваемые уже исключены.").font(Mono.detail)
            }
        }
        if case .interval = sources.selection, case .fact(let id) = entry.id.origin, entry.kind != .remainder {
            Section("Начислено за время смены") {
                if let rows = sources.timedByShift[id] {
                    Text("Суммы за все оплачиваемые интервалы этой смены по выбранной версии, по дням расчётного периода.")
                        .font(Mono.detail)
                    ForEach(rows, id: \.day) { row in
                        PayDateText(day: row.day)
                        PayAmountRow("Начислено за время", row.timedGross)
                    }
                } else { MonoWarning("Не удалось сверить разбивку с итогом периода.") }
            }
        }
        calculation
    }

    private var calculation: some View {
        let component = sources.component
        let version = component.version
        return Section("Расчёт версии за период") {
            Text(stage).font(Mono.action)
            if let period = page.window.period {
                PayReviewLine("Расчётный период") {
                    PayDateText(day: period.first)
                    PayDateText(day: period.last)
                }
            }
            Text(verbatim: version.zone + " · " + version.rules.currency.code)
                .font(Mono.detail).foregroundStyle(Mono.muted)
            if let zone = TimeZone(identifier: version.zone) {
                PayReviewLine("Начало действия") { PayEventText(instant: version.effective, zone: zone) }
                PayReviewLine("Расчёт на момент") { PayEventText(instant: page.now, zone: zone) }
            }
            Text("Здесь показаны суммы по всем сменам этой версии за период. Оклад и другие суммы за период не распределяются по сменам.")
                .font(Mono.detail)
            DisclosureGroup("Состав начислений") {
                let labels = version.componentLabels
                ForEach(component.estimate.lines, id: \.id) { line in
                    PayLineDetail(version: version, line: line, labels: labels)
                }
            }
            PayAmountRow("Начислено до удержаний", component.estimate.gross)
            PayAmountRow("Удержано", component.estimate.deducted)
            PayAmountRow("Ожидается на руки", component.estimate.net)
        }
    }
}
