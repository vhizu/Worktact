import SwiftUI

private enum PayPeriodFocus: Hashable {
    case length, name(UUID), days(UUID), months(UUID)
}

struct PayPeriodSheet: View {
    let profileName: String
    let zone: String
    let source: PayPeriodCalendar?
    let credit: PayCredit?
    let isCurrent: Bool
    let save: @MainActor (PayPeriodCalendar, PayCredit) async -> LocalizedStringKey?

    @State private var initialName: String
    @State private var initialProfileZone: String
    @State private var initialSource: PayPeriodCalendar?
    @State private var initial: PayCalendarDraft
    @State private var draft: PayCalendarDraft
    @State private var sampleDay: LocalDay?
    @State private var preview: PayCalendarSample.Preview?
    @State private var failure: LocalizedStringKey?
    @State private var approved: PayCalendarSample?
    @State private var removing: UUID?
    @FocusState private var focus: PayPeriodFocus?

    init(profileName: String, zone: String, source: PayPeriodCalendar?, credit: PayCredit?, isCurrent: Bool = true,
         save: @escaping @MainActor (PayPeriodCalendar, PayCredit) async -> LocalizedStringKey?) {
        self.profileName = profileName
        self.zone = zone
        self.source = source
        self.credit = credit
        self.isCurrent = isCurrent
        self.save = save
        _initialName = State(initialValue: profileName)
        _initialProfileZone = State(initialValue: zone)
        _initialSource = State(initialValue: source)
        let value = PayCalendarDraft(zone: source?.zone ?? zone, source: source, credit: credit)
        _initial = State(initialValue: value)
        _draft = State(initialValue: value)
        _sampleDay = State(initialValue: try? PayPostingTime.clock(value.zone).localDay(containing: .now))
    }

    private var conflict: Bool {
        profileName != initialName || zone != initialProfileZone || source != initialSource || credit != initial.credit
    }

    var body: some View {
        ScrollViewReader { scroll in
            editor
                .task(id: focus) { @MainActor in
                    guard let target = focus else { return }
                    do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                    guard target == focus, !Task.isCancelled else { return }
                    scroll.scrollTo(target, anchor: .center)
                }
        }
    }

    private var editor: some View {
        let request = Result { try PayCalendarSample(calendar: draft.calendar(), day: sampleDay, credit: draft.credit) }
        let sample = try? request.get()
        let valid = !conflict && sample != nil && preview?.sample == sample && approved == sample
            && sample?.hasSameTerms(as: initialSource, credit: initial.credit) == false
        let changed = draft != initial
        return MonoEditorSheet("Расчётный период", hasChanges: changed, isValid: valid,
                               keyboardDone: { focus = nil }, save: commit) {
            Section {
                MonoRow(title: Text(verbatim: initialName), symbol: "briefcase", detail: Text(verbatim: draft.zone))
                if conflict { MonoWarning(PayEntryCopy.conflict) }
                if !TimeZone.supportsWorkIdentifier(draft.zone) { MonoWarning(PayPostingIssue.zone.message) }
                if let old = initialSource, old.zone != initialProfileZone {
                    MonoWarning("Часовой пояс работы изменился. Проверьте новые даты и время напоминаний.")
                    LabeledContent("Предыдущий часовой пояс", value: old.zone)
                    LabeledContent("Часовой пояс профиля", value: initialProfileZone)
                    Toggle("Создать новую версию в часовом поясе профиля", isOn: Binding(
                        get: { draft.zone == initialProfileZone },
                        set: { draft.zone = $0 ? initialProfileZone : old.zone }
                    )).accessibilityIdentifier("pay.period.useProfileZone")
                }
            }
            period
            fullPeriodCredit
            ForEach($draft.payments) { $row in
                let id = row.id
                PayDueFields(row: $row, zone: draft.zone, focus: $focus, remove: { removing = id })
            }
            Section {
                Button("Добавить дату выплаты", systemImage: "plus") {
                    draft.payments.append(PayDueDraft())
                }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityIdentifier("pay.period.addDue")
            } footer: {
                Text("Добавьте даты аванса и зарплаты, если они известны. Напоминание не создаёт выплату.")
            }
            Section("Предпросмотр периода") {
                if draft.kind != nil && draft.kind != .custom {
                    PayDayField(title: "Период на дату", day: $sampleDay, zone: draft.zone)
                    Text("Смена этой даты влияет только на предпросмотр.").font(Mono.detail)
                }
                switch request {
                case .failure(let issue):
                    MonoNotice(.info, PayEntryCopy.message(issue))
                case .success(let sample):
                    if let preview, preview.sample == sample {
                        PayCalendarPreview(value: preview)
                        if sample.hasSameTerms(as: initialSource, credit: initial.credit) {
                            Text("Условия периода не изменились.")
                        } else {
                            if let initialSource { impact(sample, source: initialSource) }
                            Toggle("Подтверждаю условия периода", isOn: Binding(
                                get: { approved == sample }, set: { approved = $0 ? sample : nil }
                            )).accessibilityIdentifier("pay.period.confirm")
                        }
                    } else if let failure {
                        MonoWarning(failure)
                    } else {
                        ProgressView("Проверяем даты")
                    }
                }
            }
        }
        .task(id: sample) { @MainActor in
            preview = nil
            failure = nil
            approved = nil
            guard let sample else { return }
            do {
                let value = try await sample.preview()
                if !Task.isCancelled { preview = value }
            } catch {
                if !Task.isCancelled { failure = PayEntryCopy.message(error) }
            }
        }
        .onChange(of: conflict) { approved = nil }
        .confirmationDialog("Убрать дату выплаты из черновика?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), titleVisibility: .visible, presenting: removing) { id in
            Button("Убрать", role: .destructive) { draft.payments.removeAll { $0.id == id } }
            Button("Отмена", role: .cancel) {}
        }
    }

    @ViewBuilder private func impact(_ sample: PayCalendarSample, source: PayPeriodCalendar) -> some View {
        if sample.calendar.sharesPeriod(with: source, credit: sample.credit, original: initial.credit) {
            Text("Изменится только расписание выплат. Начисления, выплаты, корректировки и введённые данные останутся в тех же периодах.")
                .accessibilityIdentifier("pay.period.scheduleOnly")
            if isCurrent {
                Text("Расписание напоминаний обновится после сохранения.")
            } else {
                MonoWarning("Выбрана предыдущая версия периода. Её расписание изменится без изменения текущих напоминаний.")
            }
        } else {
            Text("Будет сохранена новая версия периода. Ранее записанные выплаты сохранят свои связи.")
        }
    }

    private var period: some View {
        Section("Границы периода") {
            Picker("Повторение", selection: $draft.kind) {
                Text("Выберите").tag(PayCalendarDraft.Kind?.none)
                Text("Каждый месяц").tag(Optional(PayCalendarDraft.Kind.monthly))
                Text("Через заданное число дней").tag(Optional(PayCalendarDraft.Kind.repeatingDays))
                Text("Разовый период").tag(Optional(PayCalendarDraft.Kind.custom))
            }
            .pickerStyle(.navigationLink)
            .accessibilityIdentifier("pay.period.kind")
            switch draft.kind {
            case .monthly:
                PayMonthDayPicker(title: "День начала", value: $draft.startDay)
            case .repeatingDays:
                PayDayField(title: "Первый день периода", day: $draft.anchor, zone: draft.zone)
                    .accessibilityIdentifier("pay.period.anchor")
                MonoField("Длительность в днях", text: $draft.length)
                    .keyboardType(.numberPad)
                    .focused($focus, equals: .length)
                    .id(PayPeriodFocus.length)
                Text("Периоды повторяются в обе стороны от этой даты.").font(Mono.detail)
            case .custom:
                PayDayField(title: "Первый день периода", day: $draft.first, zone: draft.zone)
                PayDayField(title: "Последний день периода", day: $draft.last, zone: draft.zone)
                Text("Включены обе даты.").font(Mono.detail)
            case nil: EmptyView()
            }
            if draft.kind != nil, let issue = schemeIssue { MonoNotice(.info, issue) }
        }
    }

    private var schemeIssue: LocalizedStringKey? {
        do {
            _ = try draft.scheme()
            return nil
        } catch { return PayEntryCopy.message(error) }
    }

    private var fullPeriodCredit: some View {
        Section("Полная сумма за период") {
            Picker("Момент начисления", selection: $draft.credit) {
                Text("Выберите").tag(PayCredit?.none)
                Text("В начале периода").tag(Optional(PayCredit.beginning))
                Text("При завершении периода").tag(Optional(PayCredit.end))
            }
            .pickerStyle(.inline)
            .accessibilityIdentifier("pay.period.credit")
            Text("Полный оклад и фиксированные суммы за весь период учитываются один раз в выбранный момент.")
                .font(Mono.detail)
            switch draft.credit {
            case .beginning:
                Text("Применяется версия правил, действующая в момент начала периода.").font(Mono.detail)
            case .end:
                Text("Применяется версия правил, действующая непосредственно перед завершением периода.").font(Mono.detail)
            case nil:
                MonoNotice(.info, PayCalendarIssue.credit.message)
            }
        }
    }

    private func commit() async -> LocalizedStringKey? {
        guard !conflict else { return PayEntryCopy.conflict }
        do {
            let sample = try PayCalendarSample(calendar: draft.calendar(), day: sampleDay, credit: draft.credit)
            guard approved == sample, preview?.sample == sample,
                  !sample.hasSameTerms(as: initialSource, credit: initial.credit)
            else { return "Проверьте даты и подтвердите условия периода." }
            return await save(sample.calendar, sample.credit)
        } catch { return PayEntryCopy.message(error) }
    }
}

/// Each entry is a full snapshot, including labels and local reminder times.
/// Show the rule itself even if an occurrence falls into a clock gap.
struct PayScheduleHistory: View {
    let page: PayPage

    var body: some View {
        if let selected = page.window.calendar, let zone = TimeZone(identifier: selected.zone) {
            let decisions = page.book.history.reversed().filter { event in
                if case .calendar(let value, _) = event.entry { return value.id == selected.id }
                return false
            }
            if decisions.count > 1 {
                Section {
                    DisclosureGroup("История расписания выплат") {
                        ForEach(decisions) { event in
                            if case .calendar(let value, _) = event.entry {
                                VStack(alignment: .leading, spacing: Mono.Space.small) {
                                    PayReviewLine("Дата решения") { PayEventText(instant: event.recorded, zone: zone) }
                                    Text(verbatim: value.zone).foregroundStyle(Mono.muted)
                                    if value.payments.isEmpty { Text("Даты выплат не заданы.") }
                                    ForEach(value.payments) { rule in
                                        Text(verbatim: rule.label).font(Mono.action)
                                        switch rule.date {
                                        case let .relative(edge, days):
                                            anchor(edge)
                                            LabeledContent("Смещение в днях", value: String(days))
                                        case let .month(edge, offset, day):
                                            anchor(edge)
                                            LabeledContent("Смещение в месяцах", value: String(offset))
                                            LabeledContent("Число месяца", value: String(day))
                                        }
                                        if let time = rule.reminder {
                                            LabeledContent("Время напоминания", value: PayVersionDraft.text(time))
                                        } else { Text("Без напоминания") }
                                    }
                                }.font(Mono.detail)
                            }
                        }
                    }.accessibilityIdentifier("pay.period.history")
                }
            }
        }
    }

    private func anchor(_ edge: PayDueRule.Edge) -> some View {
        let title: LocalizedStringKey = edge == .first ? "От начала периода" : "От последнего дня периода"
        return Text(title)
    }
}

private struct PayMonthDayPicker: View {
    let title: LocalizedStringKey
    @Binding var value: Int?

    var body: some View {
        Picker(title, selection: $value) {
            Text("Выберите").tag(Int?.none)
            ForEach(1...31, id: \.self) { day in
                Text(day, format: .number).tag(Optional(day))
            }
        }
        .pickerStyle(.navigationLink)
        if let value, value > 28 {
            Text("Если такого числа нет, используется последний день месяца.").font(Mono.detail)
        }
    }
}

private struct PayDueFields: View {
    @Binding var row: PayDueDraft
    let zone: String
    let focus: FocusState<PayPeriodFocus?>.Binding
    let remove: () -> Void

    var body: some View {
        Section("Дата выплаты") {
            MonoField("Название выплаты", text: $row.label)
                .focused(focus, equals: .name(row.id))
                .id(PayPeriodFocus.name(row.id))
                .accessibilityIdentifier("pay.period.dueName")
            Picker("Как выбрать дату", selection: $row.kind) {
                Text("Выберите").tag(PayDueDraft.Kind?.none)
                Text("Смещение в днях").tag(Optional(PayDueDraft.Kind.relative))
                Text("Число месяца").tag(Optional(PayDueDraft.Kind.month))
            }.pickerStyle(.navigationLink)
            if let kind = row.kind {
                Picker("Отсчёт", selection: $row.edge) {
                    Text("Выберите").tag(PayDueRule.Edge?.none)
                    Text("От начала периода").tag(Optional(PayDueRule.Edge.first))
                    Text("От последнего дня периода").tag(Optional(PayDueRule.Edge.last))
                }.pickerStyle(.navigationLink)
                switch kind {
                case .relative:
                    MonoField("Смещение в днях", text: $row.dayOffset)
                        .keyboardType(.numbersAndPunctuation)
                        .focused(focus, equals: .days(row.id))
                        .id(PayPeriodFocus.days(row.id))
                    Text("0 означает выбранный день. Укажите отрицательное число для более ранней даты.")
                        .font(Mono.detail)
                case .month:
                    MonoField("Смещение в месяцах", text: $row.monthOffset)
                        .keyboardType(.numbersAndPunctuation)
                        .focused(focus, equals: .months(row.id))
                        .id(PayPeriodFocus.months(row.id))
                    Text("0 означает месяц выбранного дня. Укажите отрицательное число для более раннего месяца.")
                        .font(Mono.detail)
                    PayMonthDayPicker(title: "Число месяца", value: $row.dayInMonth)
                }
            }
            Toggle("Напомнить в день выплаты", isOn: $row.wantsReminder)
            if row.wantsReminder {
                PayWallField(title: "Время напоминания", time: $row.time, zone: zone)
            }
            if let issue { MonoNotice(.info, issue) }
            Button("Убрать дату выплаты", role: .destructive, action: remove)
                .buttonStyle(.borderless)
                .frame(minHeight: Mono.minimumTarget)
        }
    }

    private var issue: LocalizedStringKey? {
        do {
            _ = try row.rule()
            return nil
        } catch { return PayEntryCopy.message(error) }
    }
}

private struct PayCalendarPreview: View {
    let value: PayCalendarSample.Preview

    var body: some View {
        PayReviewLine("Первый день периода") { PayDateText(day: value.period.first) }
        PayReviewLine("Последний день периода") { PayDateText(day: value.period.last) }
        if let zone = TimeZone(identifier: value.sample.calendar.zone) {
            PayReviewLine("Начисление полной суммы") {
                PayEventText(instant: value.creditDate, zone: zone)
            }
        }
        ForEach(value.dates, id: \.rule) { event in
            if let rule = value.sample.calendar.payments.first(where: { $0.id == event.rule }) {
                VStack(alignment: .leading, spacing: Mono.Space.small) {
                    Text(verbatim: rule.label).font(Mono.action)
                    PayDateText(day: event.due)
                    if let stamp = event.reminder, let zone = TimeZone(identifier: value.sample.calendar.zone) {
                        PayReviewLine("Напоминание") { PayEventText(instant: stamp, zone: zone) }
                        if let other = event.alternative {
                            MonoWarning("Время повторяется. Для напоминания используется первое вхождение.")
                            PayReviewLine("Второе вхождение") { PayEventText(instant: other, zone: zone) }
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        if !value.dates.isEmpty {
            Text("Предпросмотр не включает уведомления. Доставка зависит от разрешений и настроек напоминаний.")
                .font(Mono.detail)
        }
    }
}
