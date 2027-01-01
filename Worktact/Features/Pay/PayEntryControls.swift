import SwiftUI

/// Picker values describe a wall clock. A neutral calendar keeps gaps
/// and repeated hours visible until the domain resolves the profile zone.
struct PayDayField: View {
    let title: LocalizedStringKey
    @Binding var day: LocalDay?
    let zone: String

    var body: some View {
        let neutral = WorkCalendar(timeZone: .gmt)
        if let day, let date = try? neutral.dayInterval(on: day).start {
            DatePicker(title, selection: Binding(get: { date }, set: {
                self.day = neutral.localDay(containing: $0)
            }), displayedComponents: .date)
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, .gmt)
            .frame(minHeight: Mono.minimumTarget)
        } else if TimeZone.supportsWorkIdentifier(zone) {
            Button {
                day = try? PayPostingTime.clock(zone).localDay(containing: .now)
            } label: {
                LabeledContent(title) { Text("Указать сегодня") }
                    .frame(minHeight: Mono.minimumTarget)
                    .contentShape(Rectangle())
            }.buttonStyle(.borderless)
        }
    }
}

struct PayWallField: View {
    let title: LocalizedStringKey
    @Binding var time: WallTime?
    let zone: String

    var body: some View {
        if let time {
            let zero = Date(timeIntervalSinceReferenceDate: 0)
            let elapsed = time.hour * 3600 + time.minute * 60 + time.second
            let face = zero.addingTimeInterval(TimeInterval(elapsed))
            DatePicker(title, selection: Binding(get: { face }, set: { proposed in
                if let wall = WorkCalendar(timeZone: .gmt).wallTime(at: proposed) {
                    self.time = WallTime(hour: wall.hour, minute: wall.minute, second: time.second)
                }
            }), displayedComponents: .hourAndMinute)
            .environment(\.calendar, Calendar(identifier: .gregorian))
            .environment(\.timeZone, .gmt)
            .frame(minHeight: Mono.minimumTarget)
            Stepper(value: Binding(get: { time.second }, set: {
                self.time = WallTime(hour: time.hour, minute: time.minute, second: $0)
            }), in: 0...59) {
                LabeledContent("Секунды") { Text(time.second, format: .number) }
            }
        } else if TimeZone.supportsWorkIdentifier(zone) {
            Button {
                time = try? PayPostingTime.clock(zone).wallTime(at: .now)
            } label: {
                LabeledContent(title) { Text("Указать сейчас") }
                    .frame(minHeight: Mono.minimumTarget)
                    .contentShape(Rectangle())
            }.buttonStyle(.borderless)
        }
    }
}

struct PayDateText: View {
    @Environment(\.regionalDisplay) private var region
    let day: LocalDay

    var body: some View {
        if let text = try? PayEntryDisplay.day(day, locale: region.locale, formats: region.choices) {
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Недоступная дата")
        }
    }
}

struct PayEventText: View {
    @Environment(\.regionalDisplay) private var region
    let instant: Date
    let zone: TimeZone

    var body: some View {
        Text(verbatim: PayEntryDisplay.instant(instant, zone: zone, locale: region.locale, formats: region.choices))
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct PayOperationAmount: View {
    @Environment(\.locale) private var locale
    let money: PayMoney

    var body: some View {
        Text(verbatim: PayEntryDisplay.amount(money, locale: locale))
            .monospacedDigit()
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Use separate lines so long amounts, date ranges and reasons stay visible
/// at larger type sizes and are read together with their label.
struct PayReviewLine<Content: View>: View {
    private let label: Text
    private let content: Content

    init(_ label: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.label = Text(label)
        self.content = content()
    }

    init(verbatim label: String, @ViewBuilder content: () -> Content) {
        self.label = Text(verbatim: label)
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            label.font(Mono.detail).foregroundStyle(Mono.muted)
            content
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}

struct PayCurrencyLink: View {
    @Binding var currency: String

    private var value: Text {
        currency.isEmpty ? Text("Не выбрана") : Text(verbatim: currency)
    }

    var body: some View {
        NavigationLink {
            PayCurrencyList(currency: $currency)
        } label: {
            LabeledContent("Валюта") {
                value.foregroundStyle(Mono.ink)
            }
            .frame(minHeight: Mono.minimumTarget)
        }
        .accessibilityLabel("Валюта")
        .accessibilityValue(value)
        .accessibilityIdentifier("pay.currency")
    }
}

private struct PayCurrencyList: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var currency: String
    @State private var query = ""

    private var codes: [String] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return Set(Locale.commonISOCurrencyCodes + [currency, ""]).filter {
            search.isEmpty || $0.contains(search)
        }.sorted()
    }

    var body: some View {
        List(codes, id: \.self) { code in
            Button {
                currency = code
                dismiss()
            } label: {
                HStack {
                    if code.isEmpty { Text("Не выбрана") }
                    else { Text(verbatim: code) }
                    Spacer()
                    if currency == code { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .foregroundStyle(Mono.ink)
                .frame(minHeight: Mono.minimumTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(currency == code ? .isSelected : [])
        }
        .overlay {
            if codes.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .navigationTitle("Валюта")
        .searchable(text: $query, prompt: "Код валюты")
    }
}

enum PayEntryCopy {
    static var conflict: LocalizedStringKey {
        "Профиль или параметры расчёта изменились. Черновик сохранён на экране. Сверьте данные перед повторным открытием."
    }

    static func message(_ error: any Error) -> LocalizedStringKey {
        switch error {
        case let issue as PayCalendarIssue: issue.message
        case let issue as PayPostingIssue: issue.message
        case WorkCalendar.ResolutionError.nonexistentDay:
            "В этом часовом поясе нет выбранной даты. Укажите другой день."
        case WorkCalendar.ResolutionError.nonexistentTime:
            "Местные часы пропускают это время. Выберите другое время."
        case PayPeriodCalendar.Problem.invalidZone:
            PayPostingIssue.zone.message
        case PayPeriodCalendar.Problem.invalidPayment:
            "Проверьте названия и даты выплат."
        default:
            "Проверьте даты, часовой пояс и смещения выплат."
        }
    }
}

extension PayCalendarIssue {
    var message: LocalizedStringKey {
        switch self {
        case .scheme: "Выберите способ задания периода."
        case .startDay: "Выберите число начала периода."
        case .anchor: "Укажите дату начала одного из периодов."
        case .length: "Укажите положительное число дней. Конец периода должен быть в пределах календаря."
        case .range: "Укажите обе даты. Конец периода не может быть раньше начала."
        case .sample: "Выберите существующую дату для предпросмотра."
        case .credit: "Выберите момент начисления полной суммы за период."
        case .label: "Введите название выплаты в одну строку."
        case .dueType: "Выберите способ определения даты выплаты."
        case .edge: "Выберите первый или последний день периода для отсчёта."
        case .dayOffset: "Укажите целое число дней от −3 660 000 до 3 660 000."
        case .monthOffset: "Укажите целое число месяцев от −119 987 до 119 987."
        case .dayInMonth: "Выберите число месяца для выплаты."
        case .reminder: "Укажите время напоминания или выключите его."
        }
    }
}

extension PayPostingIssue {
    var message: LocalizedStringKey {
        switch self {
        case .zone: "Проверьте часовой пояс работы."
        case .periods: "Проверьте список периодов. Их названия и идентификаторы должны различаться."
        case .amount: "Укажите сумму больше нуля. До 18 цифр в целой части без лишних нулей в начале и пробелов. До 8 знаков после запятой или точки."
        case .date: "Укажите дату операции."
        case .time: "Укажите время операции."
        case .fold: "Это время встречается дважды. Выберите нужное смещение от UTC."
        case .future: "Фактическая дата и время не могут быть в будущем."
        case .purpose: "Укажите назначение полученной суммы."
        case .reason: "Укажите основание корректировки."
        case .allocation: "Для каждой части выберите период и укажите сумму больше нуля."
        case .duplicatedPeriod: "Период выбран дважды. Объедините суммы за него."
        case .overallocated: "Распределено больше, чем получено. Исправьте суммы."
        case .direction: "Выберите вид корректировки."
        case .target: "Выберите период корректировки."
        case .invalidMode: "Неверный вид операции. Проверьте черновик."
        }
    }
}
