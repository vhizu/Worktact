import SwiftUI
import UIKit

struct PayRulesEditor: View {
    let profileName: String
    let source: PayTimeline.Version?
    private let liveZone: String
    private let liveCurrency: String?
    private let future: PayFutureContext?
    @State private var verification = PayFutureCheck()
    private let addition: PayAdditionContext?
    @State private var comparisonSource: PayPage?
    @State private var comparison: PayFutureReview.Addition?
    @State private var comparisonIssue: LocalizedStringKey?
    @State private var forecastConflicts: [PayProjection.Conflict] = []
    @State private var retry = UUID()

    private struct ComparisonID: Equatable {
        let version: PayTimeline.Version?
        let retry: UUID
    }
    @State private var initial: PayVersionDraft
    @State private var initialSource: PayTimeline.Version?
    @State private var initialCurrency: String?
    @State private var initialName: String
    @State private var draft: PayVersionDraft
    @State private var sample: PayCheckSample
    @State private var outcome: PayCheckOutcome?
    @State private var pending: PayDraftKind?
    @State private var confirmSwitch = false
    @State private var roundingExpanded = false
    @State private var specialDate: Date

    init(profileName: String, zone: String, currencyCode: String?, source: PayTimeline.Version?,
         future: PayFutureContext? = nil,
         addition: PayAdditionContext? = nil) {
        self.profileName = profileName
        self.source = source
        liveZone = zone
        liveCurrency = currencyCode
        self.addition = addition
        self.future = future
        let value = PayVersionDraft(zone: zone, currencyCode: currencyCode, source: source, now: .now,
                                    replacingFuture: future != nil)
        _initial = State(initialValue: value)
        _initialSource = State(initialValue: source)
        _initialCurrency = State(initialValue: currencyCode)
        _initialName = State(initialValue: profileName)
        _draft = State(initialValue: value)
        _sample = State(initialValue: PayCheckSample(start: value.effective))
        _specialDate = State(initialValue: value.effective)
    }

    private var zone: TimeZone { TimeZone(identifier: draft.zone) ?? .gmt }

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar
    }

    private var changedExternally: Bool {
        liveZone != initial.zone || liveCurrency != initialCurrency || source != initialSource || profileName != initialName
    }

    private var conflictMessage: LocalizedStringKey {
        "Исходные правила или профиль изменились. Черновик остался на экране. Сверьте правки перед повторным открытием."
    }

    var body: some View {
        ScrollViewReader { scroll in editor(scroll) }
    }

    private func editor(_ scroll: ScrollViewProxy) -> some View {
        let version = try? draft.version()
        let request = version.map { PayCheckRequest(version: $0, sample: sample) }
        let ready = !changedExternally && request != nil && outcome?.request == request && outcome?.blocksSave == false
            && draft.confirmed && draft.isFuture(.now)
            && (!draft.currencyChanged || draft.currencyConfirmed)
            && (!draft.zoneChanged || draft.zoneConfirmed)
        let edited = draft != initial || sample != PayCheckSample(start: initial.effective)
        let previewOnly = addition == nil && future == nil
        let valid = ready && (future.map { verification.permits($0.change(version)) } ?? true)
            && (addition == nil || (comparison != nil && comparison?.version == version))
        return MonoEditorSheet("Правила оплаты", hasChanges: edited, isValid: valid, previewOnly: previewOnly,
                               keyboardDone: dismissKeyboard, save: commit) {
            Section {
                if previewOnly {
                    MonoNotice(.info, "Пробный расчёт не меняет начисления. Правила и пример исчезнут при закрытии.")
                }
                MonoRow(title: Text(verbatim: initialName), symbol: "briefcase",
                        detail: Text(verbatim: draft.zone))
                if changedExternally { MonoWarning(conflictMessage) }
                if draft.zoneChanged {
                    MonoWarning("Часы ночи и особые дни будут определяться в новом часовом поясе.")
                    Toggle("Подтверждаю часовой пояс", isOn: $draft.zoneConfirmed)
                }
            }
            if let future {
                Section("Изменение запланированной версии") {
                    PayFutureSummary(version: future.target)
                    Text("Выберите время в будущем между соседними версиями. Остальные версии сохранят даты начала и условия.")
                    let versions = future.page.book.timeline.active
                    if let previous = versions.last(where: { $0.effective < future.target.effective }) {
                        PayReviewLine("Начало предыдущей версии") { PayEventText(instant: previous.effective, zone: zone) }
                    }
                    if let next = versions.first(where: { $0.effective > future.target.effective }) {
                        PayReviewLine("Начало следующей версии") { PayEventText(instant: next.effective, zone: zone) }
                    }
                }
            }
            mainPay(scroll)
            if draft.combined || !draft.bases.isEmpty {
                rounding(scroll)
                Section("Надбавки") {
                    PayComponentList(rows: $draft.additions, group: .addition,
                                     currency: draft.currency, hours: draft.hours, scroll: scroll)
                }
                if draft.premiums.count > 1 { PayOverlapFields(draft: $draft) }
                conditions
                Section("Удержания") {
                    PayComponentList(rows: $draft.deductions, group: .deduction,
                                     currency: draft.currency, hours: draft.hours, scroll: scroll)
                }
                Section {
                    Text("Сначала складываются основные суммы, затем надбавки сверху вниз. После них применяются удержания в указанном порядке.")
                    Text("Расчётный период и даты выплат задаются отдельно. Оплата перерыва берётся из его записи.")
                }.font(Mono.detail)
                if let version {
                    PayCheckView(version: version, source: initialSource, sample: $sample, outcome: outcome)
                } else {
                    Section("Проверочный расчёт") {
                        MonoWarning(validationMessage)
                    }
                }
                if !previewOnly { applicability(version) }
                if let future, let version {
                    PayFutureVerification(context: future, change: future.change(version), ready: ready, check: $verification)
                }
            }
        }
        .environment(\.timeZone, zone)
        .environment(\.calendar, calendar)
        .onChange(of: draft) {
            if future != nil { verification = PayFutureCheck() }
        }
        .onChange(of: version) {
            if addition != nil { draft.confirmed = false }
        }
        .task(id: ComparisonID(version: version, retry: retry)) {
            guard let addition else { return }
            // Returning from a nested editor may restart this task even
            // when the proposed rule itself has not changed.
            draft.confirmed = false
            comparison = nil
            comparisonSource = nil
            comparisonIssue = nil
            forecastConflicts = []
            guard let version else { return }
            do {
                try await Task.sleep(for: .milliseconds(250))
                let source = try await PayEditorRetry(original: addition.page).forReview(read: addition.read)
                let review = try await PayFutureReview.adding(version, to: source, read: addition.read)
                try Task.checkCancellation()
                comparisonSource = source
                comparison = review
            } catch {
                if !Task.isCancelled {
                    comparisonIssue = PayFutureContext.message(error)
                    forecastConflicts = (error as? PayFutureReview.PremiumConflict)?.issues ?? []
                }
            }
        }
        .task(id: request) {
            guard let request else { return }
            let updated = await PayCheckOutcome.calculate(request)
            if !Task.isCancelled { outcome = updated }
        }
    }

    private var validationMessage: LocalizedStringKey {
        do { _ = try draft.version() } catch { return PayEditorCopy.issue(error) }
        return "Проверьте состав правил."
    }

    private func commit() async -> LocalizedStringKey? {
        guard !changedExternally else { return conflictMessage }
        do {
            let version = try draft.version(forSaveAt: .now)
            guard outcome?.request == PayCheckRequest(version: version, sample: sample),
                  outcome?.blocksSave == false else { return "Проверьте расчёт перед сохранением." }
            if let future {
                let result = await future.submit(future.change(version), check: verification)
                if result != nil { verification = PayFutureCheck() }
                return result
            }
            guard let addition, let comparison, let comparisonSource else { return conflictMessage }
            do {
                let event = try await comparison.checkedEvent(page: comparisonSource, current: version, read: addition.read)
                try Task.checkCancellation()
                guard version.effective > .now else { return PayDraftIssue.effective.message }
                let failure = await addition.save(event, comparison.revision)
                if failure != nil {
                    draft.confirmed = false
                    retry = UUID()
                }
                return failure
            } catch {
                draft.confirmed = false
                retry = UUID()
                return PayFutureContext.message(error)
            }
        } catch {
            return PayEditorCopy.issue(error)
        }
    }

    private var systemTitle: LocalizedStringKey {
        if draft.combined { return "Комбинированная" }
        return draft.bases.first?.kind.editorTitle ?? "Выберите"
    }

    private func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func mainPay(_ scroll: ScrollViewProxy) -> some View {
        Section("Основная оплата") {
            Menu {
                ForEach(PayDraftKind.bases, id: \.self) { kind in
                    Button(kind.editorTitle) { choose(kind) }
                }
                Button("Комбинированная") { draft.combined = true }
            } label: {
                LabeledContent("Система оплаты") {
                    HStack {
                        Text(systemTitle)
                        Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                    }
                }
                .frame(minHeight: Mono.minimumTarget)
            }
            .accessibilityIdentifier("pay.system")
            .confirmationDialog("Заменить основную оплату в черновике?", isPresented: $confirmSwitch,
                                titleVisibility: .visible) {
                Button("Заменить", role: .destructive) {
                    if let pending {
                        draft.combined = false
                        draft.bases = [PayComponentDraft(pending)]
                    }
                }
                Button("Отмена", role: .cancel) { pending = nil }
            } message: {
                Text("Введённые основные суммы будут удалены из черновика. Проверьте связанные надбавки.")
            }
            Picker("Валюта", selection: $draft.currency) {
                Text("Не выбрана").tag("")
                ForEach(Set(Locale.commonISOCurrencyCodes + [draft.currency]).filter { !$0.isEmpty }.sorted(),
                        id: \.self) { code in Text(verbatim: code).tag(code) }
            }
            .pickerStyle(.navigationLink)
            .onChange(of: draft.currency) { draft.currencyConfirmed = false }
            if draft.currencyChanged {
                MonoWarning("Суммы не конвертируются. Проверьте ставки в новой валюте.")
                Toggle("Подтверждаю суммы в новой валюте", isOn: $draft.currencyConfirmed)
            }
            if draft.combined {
                PayComponentList(rows: $draft.bases, group: .base, currency: draft.currency, hours: draft.hours, scroll: scroll)
                if draft.bases.count < 2 { MonoWarning(PayDraftIssue.combined.message) }
            } else {
                ForEach($draft.bases) { $row in
                    PayComponentFields(row: $row, group: .base, currency: draft.currency, hours: draft.hours, scroll: scroll)
                }
            }
        }
    }

    private func choose(_ kind: PayDraftKind) {
        if draft.bases.isEmpty {
            draft.combined = false
            draft.bases = [PayComponentDraft(kind)]
        } else if draft.bases.count == 1, draft.bases.first?.kind == kind {
            draft.combined = false
        } else {
            pending = kind
            confirmSwitch = true
        }
    }

    private func rounding(_ scroll: ScrollViewProxy) -> some View {
        Section {
            Button {
                dismissKeyboard()
                roundingExpanded.toggle()
            } label: {
                HStack {
                    Text("Округление").multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: roundingExpanded ? "chevron.down" : "chevron.forward")
                        .accessibilityHidden(true)
                }
                .frame(minHeight: Mono.minimumTarget)
                .contentShape(Rectangle())
            }
            .accessibilityValue(roundingExpanded ? Text("Развёрнуто") : Text("Свёрнуто"))
            .accessibilityIdentifier("pay.rounding.expand")
            .id("pay.rounding.header")
            .onChange(of: roundingExpanded) { _, open in
                if open { scroll.scrollTo("pay.rounding.header", anchor: .top) }
            }
            // Sibling form rows have independent accessibility elements at
            // all text sizes, including when the form reuses its cells.
            if roundingExpanded {
                Picker("Способ", selection: $draft.rounding) {
                    Text("Выберите").tag(PayRounding.Mode?.none)
                    Text("Ближайшее, половины вверх").tag(Optional(PayRounding.Mode.nearestAway))
                    Text("Ближайшее, половины к чётному").tag(Optional(PayRounding.Mode.nearestEven))
                    Text("Вниз").tag(Optional(PayRounding.Mode.down))
                    Text("Вверх").tag(Optional(PayRounding.Mode.up))
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pay.rounding.mode")
                Picker("Знаков после запятой", selection: $draft.scale) {
                    Text("Выберите").tag(Int?.none)
                    ForEach(0...8, id: \.self) { n in Text(verbatim: String(n)).tag(Optional(n)) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pay.rounding.scale")
                Text("Каждая строка округляется один раз после суммирования её часов или единиц. Итог складывается из округлённых строк.")
                    .font(Mono.detail)
            }
            if draft.rounding == nil || draft.scale == nil { MonoWarning(PayDraftIssue.rounding.message) }
        }
    }

    @ViewBuilder private var conditions: some View {
        if draft.requiresNight {
            Section("Границы ночи") {
                MonoField("Начало ночи", text: $draft.nightStart)
                    .keyboardType(.numbersAndPunctuation)
                MonoField("Конец ночи", text: $draft.nightEnd)
                    .keyboardType(.numbersAndPunctuation)
                if let start = PayVersionDraft.wall(draft.nightStart),
                   let end = PayVersionDraft.wall(draft.nightEnd), start != end {
                    let note: LocalizedStringKey = PayVersionDraft.text(start) > PayVersionDraft.text(end)
                        ? "Ночь заканчивается на следующий день." : "Обе границы в пределах одного дня."
                    Text(note).font(Mono.detail)
                } else {
                    MonoWarning(PayDraftIssue.night.message)
                }
            }
        }
        if draft.requiresSpecialDays || !draft.specialDays.isEmpty {
            specialCalendar
        }
    }

    private var specialCalendar: some View {
        let clock = WorkCalendar(timeZone: zone)
        let selected = clock.localDay(containing: specialDate)
        return Section("Особые дни") {
            DatePicker("Дата", selection: $specialDate, displayedComponents: .date)
            Button("Добавить дату", systemImage: "plus") {
                if let selected { draft.specialDays.insert(selected) }
            }.disabled(selected.map { draft.specialDays.contains($0) } ?? true)
            ForEach(draft.specialDays.sorted(), id: \.self) { day in
                HStack {
                    if let span = try? clock.dayInterval(on: day) {
                        Text(span.start, style: .date)
                    } else {
                        Text(verbatim: String(format: "%04d-%02d-%02d", day.year, day.month, day.day))
                    }
                    Spacer()
                    Button(role: .destructive) { draft.specialDays.remove(day) } label: {
                        Label("Удалить дату", systemImage: "minus.circle").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.borderless)
                }
            }
            if draft.specialDays.isEmpty { MonoWarning("Пока дат нет, надбавка за особые дни не начисляется.") }
        }
    }

    @ViewBuilder private func applicability(_ version: PayTimeline.Version?) -> some View {
        Section("Новая версия") {
            if let source = initialSource {
                LabeledContent("Исходная версия") {
                    Text(source.effective, format: .dateTime.day().month().year().hour().minute())
                }
            }
            DatePicker("Начало действия", selection: $draft.effective)
                .accessibilityIdentifier("pay.effective")
                .onChange(of: draft.effective) { draft.confirmed = false }
            Text("Прошлые начисления сохранятся. Для их пересмотра нужна отдельная историческая корректировка.")
            Text("При смене правил внутри интервала время разделяется в момент начала действия. Проверьте распределение фиксированных сумм и единиц за период.")
            if !draft.isFuture(.now) { MonoWarning(PayDraftIssue.effective.message) }
        }
        if addition != nil, let version {
            Section("Сравнение прогнозов") {
                if let comparison, comparison.version == version {
                    PayAdditionReport(comparison: comparison, zone: zone)
                } else if let comparisonIssue {
                    MonoWarning(comparisonIssue)
                    ForEach(Array(forecastConflicts.enumerated()), id: \.offset) { _, conflict in
                        PayOverlapNotice(conflict: conflict)
                    }
                    Button("Повторить") { retry = UUID() }
                } else {
                    ProgressView("Сверяем периоды и начисления")
                }
            }
        }
        Section {
            Toggle("Подтверждаю начало действия", isOn: $draft.confirmed)
                .accessibilityIdentifier("pay.confirmEffective")
                .disabled(addition != nil && (comparison == nil || comparison?.version != version))
        }
    }
}
