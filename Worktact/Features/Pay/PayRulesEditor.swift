import SwiftUI
import UIKit

struct PayRulesEditor: View {
    @Environment(\.regionalDisplay) private var region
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
    @AccessibilityFocusState(for: .voiceOver) private var dateFocused: Bool
    @State private var dateFocusRequested = false
    @State private var pending: PayDraftKind?
    @State private var confirmSwitch = false
    @State private var newBaseID: UUID?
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
        let labels = draft.componentLabels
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
            mainPay(scroll, labels: labels)
            if draft.combined || !draft.bases.isEmpty {
                PayRoundingSection(scroll: scroll, mode: $draft.rounding, scale: $draft.scale)
                Section("Надбавки") {
                    PayComponentList(rows: $draft.additions, group: .addition,
                                     currency: draft.currency, hours: draft.hours, labels: labels, scroll: scroll)
                }
                if draft.premiums.count > 1 { PayOverlapFields(draft: $draft, labels: labels) }
                conditions
                Section("Удержания") {
                    PayComponentList(rows: $draft.deductions, group: .deduction,
                                     currency: draft.currency, hours: draft.hours, labels: labels, scroll: scroll)
                }
                Section {
                    Text("К сумме основных начислений добавляются надбавки сверху вниз.")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Затем по порядку вычитаются удержания.")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Расчётный период и даты выплат задаются отдельно. Оплата перерыва берётся из его записи.")
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }.font(Mono.detail)
                if let version {
                    PayCheckView(version: version, source: initialSource, sample: $sample, outcome: outcome)
                } else {
                    Section("Проверочный расчёт") {
                        MonoWarning(validationMessage)
                    }
                }
                if !previewOnly { applicability(version, scroll: scroll) }
                if let future, let version {
                    PayFutureVerification(context: future, change: future.change(version), ready: ready, check: $verification)
                }
            }
        }
        .environment(\.timeZone, zone)
        .environment(\.calendar, calendar)
        .onChange(of: newBaseID) { _, added in
            // Only an explicit choice or confirmed replacement requests a scroll.
            // Keep focus and position unchanged while editing or updating totals.
            if let added, !draft.combined, draft.bases.first?.id == added {
                scroll.scrollTo(PayComponentFields.nameAnchor(added), anchor: .center)
            }
        }
        .onChange(of: sample.breaks.map(\.id)) { old, new in
            // Date edits and deletion must leave the user's scroll position alone.
            if new.count > old.count, let added = new.last, !old.contains(added) {
                scroll.scrollTo(added, anchor: .center)
            }
        }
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

    private func mainPay(_ scroll: ScrollViewProxy, labels: PayComponentLabels) -> some View {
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
                            .foregroundStyle(Mono.ink)
                            .lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                    }
                }
                .frame(minHeight: Mono.minimumTarget)
            }
            .accessibilityLabel(Text("Система оплаты"))
            .accessibilityValue(Text(systemTitle))
            .accessibilityIdentifier("pay.system")
            .alert("Заменить основную оплату в черновике?", isPresented: $confirmSwitch,
                   presenting: pending) { requested in
                Button("Заменить", role: .destructive) {
                    installBase(requested)
                    pending = nil
                }
                Button("Отмена", role: .cancel) { pending = nil }
            } message: { _ in
                Text("Введённые основные суммы будут удалены из черновика. Проверьте связанные надбавки.")
            }
            PayCurrencyLink(currency: $draft.currency)
            .onChange(of: draft.currency) { draft.currencyConfirmed = false }
            if draft.currencyChanged {
                MonoWarning("Суммы не конвертируются. Проверьте ставки в новой валюте.")
                Toggle("Подтверждаю суммы в новой валюте", isOn: $draft.currencyConfirmed)
            }
            if draft.combined {
                PayComponentList(rows: $draft.bases, group: .base, currency: draft.currency,
                                 hours: draft.hours, labels: labels, scroll: scroll)
                if draft.bases.count < 2 { MonoWarning(PayDraftIssue.combined.message) }
            } else {
                ForEach($draft.bases) { $row in
                    PayComponentFields(row: $row, group: .base, currency: draft.currency,
                                       hours: draft.hours, labels: labels, scroll: scroll)
                }
            }
        }
    }

    private func installBase(_ kind: PayDraftKind) {
        let row = PayComponentDraft(kind)
        draft.combined = false
        draft.bases = [row]
        newBaseID = row.id
    }

    private func choose(_ kind: PayDraftKind) {
        if draft.bases.isEmpty {
            installBase(kind)
        } else if draft.bases.count == 1, draft.bases.first?.kind == kind {
            draft.combined = false
        } else {
            pending = kind
            confirmSwitch = true
        }
    }

    @ViewBuilder private var conditions: some View {
        if draft.requiresNight {
            Section("Границы ночи") {
                PayEditorField("Начало ночи", text: $draft.nightStart)
                    .keyboardType(.numbersAndPunctuation)
                PayEditorField("Конец ночи", text: $draft.nightEnd)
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
                        RegionalDateText(span.start)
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

    private enum Anchor: Hashable { case effective }

    @ViewBuilder private func applicability(_ version: PayTimeline.Version?, scroll: ScrollViewProxy) -> some View {
        Section("Новая версия") {
            if let source = initialSource {
                LabeledContent("Исходная версия") {
                    RegionalDateText(source.effective, format: .dateTime.day().month().year().hour().minute(),
                                     time: .shortened)
                        .foregroundStyle(Mono.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            DatePicker("Начало действия", selection: $draft.effective)
                .accessibilityIdentifier("pay.effective")
                .id(Anchor.effective)
                .accessibilityFocused($dateFocused)
                .task(id: dateFocusRequested) {
                    guard dateFocusRequested else { return }
                    // Wait for the anchor to mount even in a lazy Form.
                    await Task.yield()
                    guard !Task.isCancelled, dateFocusRequested else { return }
                    dateFocusRequested = false
                    if UIAccessibility.isVoiceOverRunning { dateFocused = true }
                }
            Text("Прошлые начисления сохранятся. Для их пересмотра нужна отдельная историческая корректировка.")
            Text("При смене правил внутри интервала время разделяется в момент начала действия. Проверьте распределение фиксированных сумм и единиц за период.")
            if !draft.isFuture(.now) { MonoWarning(PayDraftIssue.effective.message) }
        }
        if addition != nil, let version {
            Section("Сравнение прогнозов") {
                if let comparison, comparison.version == version {
                    PayAdditionReport(comparison: comparison, zone: zone)
                } else if let comparisonIssue {
                    if !forecastConflicts.contains(where: \.negativeBasis) {
                        MonoWarning(comparisonIssue)
                    }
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
            // The comparison can span several screens. Keep the exact
            // instant beside the decision and let the user revisit the picker.
            let stamp = PayEntryDisplay.instant(draft.effective, zone: zone, locale: region.locale, formats: region.choices)
            Button {
                dismissKeyboard()
                dateFocusRequested = UIAccessibility.isVoiceOverRunning
                scroll.scrollTo(Anchor.effective, anchor: .center)
            } label: {
                VStack(alignment: .leading, spacing: Mono.Space.tight) {
                    Label("Изменить начало действия", systemImage: "calendar")
                    Text(verbatim: stamp)
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Изменить начало действия")
            .accessibilityValue(Text(verbatim: stamp))
            .accessibilityIdentifier("pay.reviewEffective")
            Toggle("Подтверждаю начало действия", isOn: $draft.confirmed)
                .accessibilityIdentifier("pay.confirmEffective")
                .disabled(addition != nil && (comparison == nil || comparison?.version != version))
        }
    }
}
