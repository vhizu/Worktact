import SwiftUI

struct PayCorrectionFields: View {
    @Binding var draft: PayCorrectionDraft
    let scroll: ScrollViewProxy
    let reference: Date
    @State private var specialDate: Date?

    var body: some View {
        if draft.target == nil { firstStart }
        Section("Основная оплата") {
            if draft.target == nil {
                Picker("Валюта", selection: $draft.recipe.currency) {
                    Text("Не выбрана").tag("")
                    ForEach(Set(Locale.commonISOCurrencyCodes + [draft.recipe.currency]).filter { !$0.isEmpty }.sorted(),
                            id: \.self) { code in Text(verbatim: code).tag(code) }
                }.pickerStyle(.navigationLink)
            } else {
                LabeledContent("Валюта", value: draft.recipe.currency)
            }
            PayComponentList(rows: $draft.recipe.bases, group: .base, currency: draft.recipe.currency,
                             hours: draft.recipe.hours, scroll: scroll)
            if draft.recipe.bases.isEmpty {
                MonoWarning(PayDraftIssue.system.message)
            } else if draft.recipe.bases.count > 1 {
                Text("В комбинированной оплате складываются все основные суммы.").font(Mono.detail)
            }
        }
        if !draft.recipe.bases.isEmpty {
            rounding
            Section("Надбавки") {
                PayComponentList(rows: $draft.recipe.additions, group: .addition, currency: draft.recipe.currency,
                                 hours: draft.recipe.hours, scroll: scroll)
            }
            if draft.recipe.premiums.count > 1 { PayOverlapFields(draft: $draft.recipe) }
            if draft.recipe.requiresNight {
                Section("Границы ночи") {
                    MonoField("Начало ночи", text: $draft.recipe.nightStart).keyboardType(.numbersAndPunctuation)
                    MonoField("Конец ночи", text: $draft.recipe.nightEnd).keyboardType(.numbersAndPunctuation)
                    if let a = PayVersionDraft.wall(draft.recipe.nightStart),
                       let b = PayVersionDraft.wall(draft.recipe.nightEnd), a != b {
                        if PayVersionDraft.text(a) > PayVersionDraft.text(b) {
                            Text("Ночь заканчивается на следующий день.").font(Mono.detail)
                        }
                    } else { MonoWarning(PayDraftIssue.night.message) }
                }
            }
            if draft.recipe.requiresSpecialDays || !draft.recipe.specialDays.isEmpty { specialDays }
            Section("Удержания") {
                PayComponentList(rows: $draft.recipe.deductions, group: .deduction, currency: draft.recipe.currency,
                                 hours: draft.recipe.hours, scroll: scroll)
            }
        }
    }

    private var firstStart: some View {
        let zone = draft.recipe.zone
        return Section("Начало оплаты за прошлое время") {
            PayDayField(title: "Дата", day: $draft.start.day, zone: zone)
            PayWallField(title: "Время", time: $draft.start.time, zone: zone)
            if let tz = TimeZone(identifier: zone), let choices = try? draft.start.choices(in: zone),
               let second = choices.secondOccurrence {
                Picker("Смещение от UTC", selection: $draft.start.occurrence) {
                    Text("Выберите").tag(PayPostingTime.Occurrence?.none)
                    PayEventText(instant: choices.date, zone: tz).tag(Optional(PayPostingTime.Occurrence.earlier))
                    PayEventText(instant: second, zone: tz).tag(Optional(PayPostingTime.Occurrence.later))
                }.pickerStyle(.inline)
            }
            if let issue = startIssue { MonoWarning(issue) }
            Text("Укажите местные дату и время до начала первой версии. Ранее введённые версии сохранят свои границы.")
                .font(Mono.detail)
        }
    }

    private var startIssue: LocalizedStringKey? {
        do {
            let date = try draft.start.instant(in: draft.recipe.zone, now: reference)
            return date < reference ? nil : PayCorrectionIssue.notPast.message
        } catch { return PayEntryCopy.message(error) }
    }

    private var rounding: some View {
        Section {
            DisclosureGroup("Округление") {
                Picker("Способ", selection: $draft.recipe.rounding) {
                    Text("Выберите").tag(PayRounding.Mode?.none)
                    Text("Ближайшее, половины вверх").tag(Optional(PayRounding.Mode.nearestAway))
                    Text("Ближайшее, половины к чётному").tag(Optional(PayRounding.Mode.nearestEven))
                    Text("Вниз").tag(Optional(PayRounding.Mode.down))
                    Text("Вверх").tag(Optional(PayRounding.Mode.up))
                }
                Picker("Знаков после запятой", selection: $draft.recipe.scale) {
                    Text("Выберите").tag(Int?.none)
                    ForEach(0...8, id: \.self) { n in Text(verbatim: String(n)).tag(Optional(n)) }
                }
                Text("Каждая строка округляется один раз после суммирования её часов или единиц. Итог складывается из округлённых строк.")
                    .font(Mono.detail)
            }
            if draft.recipe.rounding == nil || draft.recipe.scale == nil { MonoWarning(PayDraftIssue.rounding.message) }
        }
    }

    private var specialDays: some View {
        let zone = draft.recipe.zone
        let clock = WorkCalendar(timeZone: TimeZone(identifier: zone) ?? .gmt)
        let date = Binding(get: { specialDate ?? reference }, set: { specialDate = $0 })
        let selected = clock.localDay(containing: date.wrappedValue)
        return Section("Особые дни") {
            DatePicker("Дата", selection: date, displayedComponents: .date)
            Button("Добавить дату", systemImage: "plus") {
                if let selected { draft.recipe.specialDays.insert(selected) }
            }.disabled(selected.map { draft.recipe.specialDays.contains($0) } ?? true)
            ForEach(draft.recipe.specialDays.sorted(), id: \.self) { day in
                HStack {
                    PayDateText(day: day)
                    Spacer()
                    Button(role: .destructive) { draft.recipe.specialDays.remove(day) } label: {
                        Label("Удалить дату", systemImage: "minus.circle").labelStyle(.iconOnly)
                            .frame(minWidth: Mono.minimumTarget, minHeight: Mono.minimumTarget)
                    }.buttonStyle(.borderless)
                }
            }
            if draft.recipe.specialDays.isEmpty { MonoWarning("Пока дат нет, надбавка за особые дни не начисляется.") }
        }
    }
}
