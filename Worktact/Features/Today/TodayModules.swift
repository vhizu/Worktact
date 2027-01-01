import SwiftUI

/// Only revalue the card. Drafts and keyboard focus in other screens do
/// not observe this clock. An amount always carries its valuation instant.
struct TodayIncome: View {
    @Environment(Session.self) private var session
    @Environment(\.scenePhase) private var scene
    @Environment(\.locale) private var locale
    let profile: WorkProfile
    let shift: UUID?
    let owner: String
    @State private var screen: PayToday?
    @State private var failed = false

    private struct Read: Equatable {
        let owner: UUID
        let generation: Int
        let active: Bool
        let shift: UUID?
    }

    var body: some View {
        let request = Read(owner: profile.id, generation: session.state.revision, active: scene == .active, shift: shift)
        MonoCard {
            if shift != nil {
                Label("Заработок за смену", systemImage: "clock").font(Mono.action)
                    .accessibilityIdentifier("today.income.shift")
            } else { periodTitle }
            Text(verbatim: owner).font(Mono.detail)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today.income.owner")
            if let screen, screen.page.profile == profile, screen.selection == shift,
               screen.page.revision.workRevision == Int64(request.generation) {
                if let estimate = screen.shift {
                    shiftValue(estimate)
                    Divider()
                    periodTitle
                }
                content(screen)
            } else if failed {
                MonoWarning("Не удалось открыть период. Выберите актуальные условия и повторите попытку.")
            } else {
                ProgressView()
            }
        }
        .task(id: request) {
            guard request.active else { screen = nil; return }
            repeat {
                do {
                    let storage = session.modules
                    let page = try await storage.payPage(profile.id, request: PayRequest())
                    let next = try await PayToday.prepare(page, shift: request.shift) { owner, query in
                        try await storage.payPage(owner, request: query)
                    }
                    try Task.checkCancellation()
                    screen = next
                    failed = false
                } catch {
                    guard !Task.isCancelled else { return }
                    screen = nil
                    failed = true
                }
                var delay: TimeInterval = request.shift == nil ? 60 : 15
                if let page = screen?.page, let span = page.window.period?.coverage.spans.first(where: { $0.contains(page.now) }) {
                    delay = min(delay, max(0.1, span.end.timeIntervalSinceNow))
                }
                do { try await Task.sleep(for: .seconds(delay)) }
                catch { return }
            } while !Task.isCancelled
        }
    }

    private var periodTitle: some View {
        Label("Заработок за период", systemImage: "chart.bar").font(Mono.action)
            .accessibilityIdentifier("today.income.title")
    }

    @ViewBuilder private func shiftValue(_ estimate: PayToday.Shift) -> some View {
        switch estimate {
        case .time(let amounts, let other):
            ForEach(amounts, id: \.currency.code) { amount in
                PayOperationAmount(money: amount).font(Mono.display)
                    .accessibilityLabel(Text("\(owner). За смену до удержаний — \(PayEntryDisplay.amount(amount, locale: locale))"))
                    .accessibilityIdentifier("today.income.time." + amount.currency.code)
            }
            Text("Оценка за отработанное оплачиваемое время до удержаний").font(Mono.detail)
            if other {
                Text("Остальные начисления учитываются за период.").font(Mono.detail)
            }
        case .periodOnly:
            Text("Начисления относятся ко всему периоду. Отдельной суммы за смену нет.")
                .font(Mono.detail)
                .accessibilityIdentifier("today.income.periodOnly")
        case .noPaidTime:
            Text("Пока нет оплачиваемого времени.").font(Mono.detail)
        case .unavailable:
            Text("Недостаточно данных для оценки за смену.").font(Mono.detail)
        }
    }

    @ViewBuilder private func content(_ screen: PayToday) -> some View {
        if !screen.page.window.isCurrent(at: screen.page.now) || !screen.page.window.isCurrent(at: Date.now) {
            Text("Выберите расчётный период")
        } else if !screen.page.work.pendingBreaks.isEmpty {
            MonoWarning("Уточните окончание перерыва в истории смен, чтобы рассчитать заработок.")
        } else if screen.page.book.timeline.active.isEmpty {
            Text("Настройте оплату")
        } else if let value = screen.value, let total = value.actual.settlement.gross {
            if let period = screen.page.window.period {
                PayReviewLine("Расчётный период") {
                    PayDateText(day: period.first)
                    PayDateText(day: period.last)
                }
            }
            if !value.actual.uncovered.spans.isEmpty {
                MonoWarning("Для части отработанного времени нет правил оплаты.")
            }
            PayOperationAmount(money: total).font(Mono.display)
                .accessibilityLabel(Text("\(owner). За период до удержаний — \(PayEntryDisplay.amount(total, locale: locale))"))
                .accessibilityIdentifier("today.income.gross")
            Text("Оценка до удержаний").font(Mono.detail)
            if let net = value.actual.settlement.net {
                PayReviewLine("Ожидается на руки") { PayOperationAmount(money: net) }
                    .accessibilityLabel(Text("\(owner). За период на руки — \(PayEntryDisplay.amount(net, locale: locale))"))
                    .accessibilityIdentifier("today.income.net")
            } else {
                Text("Недостаточно данных")
            }
            RegionalDateText(screen.page.now, format: .dateTime.day().month().hour().minute(.twoDigits).second(.twoDigits).timeZone(),
                             time: .standard, offset: true)
                .font(Mono.detail).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today.income.valuedAt")
        } else {
            MonoWarning("Недостаточно данных")
        }
    }
}

struct TodayEntries: View {
    @Environment(Session.self) private var session
    let profile: WorkProfile
    let shift: UUID?
    let owner: String
    private struct Choice: Identifiable {
        let id: UUID
        let title: String
    }
    @State private var forms: [Choice] = []
    @State private var selection: UUID?
    @State private var failed = false

    var body: some View {
        let revision = session.state.revision
        MonoCard {
            Label("Быстрые записи", systemImage: "square.and.pencil").font(Mono.action)
            Text(verbatim: owner).font(Mono.detail)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("today.entry.owner")
            NavigationLink {
                destination(.note(shift: shift))
            } label: {
                Label("Новая запись", systemImage: "plus")
            }
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .accessibilityValue(Text(verbatim: owner))
            .accessibilityIdentifier("today.entry.new")
            if !forms.isEmpty {
                Menu {
                    ForEach(forms) { template in
                        Button {
                            selection = template.id
                        } label: {
                            Text(verbatim: template.title)
                        }
                        .accessibilityValue(Text(verbatim: owner))
                    }
                } label: {
                    Label("Заполнить шаблон", systemImage: "list.bullet.rectangle")
                        .labelStyle(MonoActionLabelStyle())
                        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget)
                }
                .accessibilityValue(Text(verbatim: owner))
                .accessibilityIdentifier("today.entry.template")
            }
            if failed { MonoWarning("Не удалось загрузить рабочие записи.") }
        }
        .navigationDestination(item: $selection) { id in
            destination(.form(template: id, shift: shift))
        }
        .task(id: revision) {
            do {
                let snapshot = try await session.modules.workspace(profile.id)
                try Task.checkCancellation()
                forms = snapshot.forms.compactMap { template in
                    guard !template.archived else { return nil }
                    return Choice(id: template.id, title: snapshot.templateTitles.title(template.current))
                }
                failed = false
            } catch {
                guard !Task.isCancelled else { return }
                forms = []
                failed = true
            }
        }
    }

    @ViewBuilder private func destination(_ launch: WorkspaceLaunch) -> some View {
        if session.state.preferences.modules.contains(.workspace) {
            WorkspaceSurface(owner: profile.id, generation: session.state.revision, storage: session.modules,
                             launch: launch, showProfiles: false, commit: session.saveWorkspace)
        }
    }
}
