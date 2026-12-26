#if DEBUG
import SwiftUI

/// Isolated, synthetic examples. No storage, notifications or app dependencies.
private struct MonoGallery<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Mono.Space.inset) {
                content
            }
            .padding(Mono.Space.inset)
        }
        .background(Mono.background)
    }
}

#Preview("Пустое приложение и журнал") {
    MonoGallery {
        MonoEmpty("Нет рабочих профилей", symbol: "person.crop.circle.badge.plus",
                  detail: "Создайте профиль или восстановите резервную копию.")
        Divider()
        MonoEmpty("Журнал пуст", symbol: "book.closed",
                  detail: "Здесь появятся сохранённые записи.")
        MonoLoading(title: "Загружаем записи")
    }
    .preferredColorScheme(.light)
}

#Preview("Вне смены · модули скрыты") {
    MonoGallery {
        MonoStatusCard("Вне смены", symbol: "clock", profile: Text("Пример А"), inverted: false) {
            Text("График отключён. Смену можно начать вручную.")
        }
    }
}

private struct MonoRunningExample: View {
    @State private var start = Date.now.addingTimeInterval(-5_400)
    @State private var breakStart: Date?

    var body: some View {
        MonoGallery {
            if let breakStart {
                MonoStatusCard("Перерыв", symbol: "cup.and.saucer.fill", profile: Text("Пример А")) {
                    MonoTicker(start: breakStart) { now in
                        let elapsed = Duration.seconds(now.timeIntervalSince(breakStart))
                        MonoMetric(label: "Прошло", value: Text(elapsed.formatted(.time(pattern: .hourMinuteSecond))))
                    }
                    Text("Без лимита")
                }
                Button("Закончить перерыв") { self.breakStart = nil }
                    .buttonStyle(MonoPrimaryStyle())
            } else {
                MonoStatusCard("На смене", symbol: "sun.max.fill", profile: Text("Пример А")) {
                    let end = start.addingTimeInterval(28_800)
                    Text((start..<end).formatted(date: .omitted, time: .shortened))
                        .monospacedDigit()
                    MonoTicker(start: start) { now in
                        let remaining = Duration.seconds(max(0, end.timeIntervalSince(now)))
                        MonoMetric(label: "До конца смены", value: Text(remaining.formatted(.time(pattern: .hourMinuteSecond))))
                        ProgressView(value: min(1, max(0, now.timeIntervalSince(start) / end.timeIntervalSince(start))))
                            .tint(Mono.ink)
                    }
                }
                Button("Начать перерыв") { breakStart = .now }
                    .buttonStyle(MonoPrimaryStyle())
            }
        }
    }

    init(onBreak: Bool = false) {
        _breakStart = State(initialValue: onBreak ? Date.now.addingTimeInterval(-300) : nil)
    }
}

#Preview("Активная смена") {
    MonoRunningExample()
        .preferredColorScheme(.light)
}

#Preview("Перерыв · крупный шрифт") {
    MonoRunningExample(onBreak: true)
        .preferredColorScheme(.dark)
        .dynamicTypeSize(.accessibility2)
}

#Preview("Завершённая смена · длинные значения") {
    MonoGallery {
        MonoStatusCard("Смена завершена", symbol: "checkmark.circle",
                       profile: Text("Пример очень длинного названия рабочего профиля для проверки переноса строк"),
                       inverted: false) {
            MonoMetric(label: "Отработано", value: Text("8 ч"))
            Divider()
            Text("Начислено за смену")
            Text(123_456_789.12, format: .currency(code: "RUB"))
                .font(Mono.figure)
                .fixedSize(horizontal: false, vertical: true)
            Text(Date(timeIntervalSince1970: 4_102_444_800), format: .dateTime.weekday(.wide).day().month(.wide).year())
        }
        MonoNotice(.success, "Изменения сохранены")
    }
    .dynamicTypeSize(.accessibility3)
    .preferredColorScheme(.dark)
}

private struct MonoCalendarExample: View {
    @State private var selection: Int
    @State private var type = 0
    private let anchor = Date(timeIntervalSince1970: 1_893_499_200)

    init(selectedDay: Int = 0) {
        _selection = State(initialValue: selectedDay)
    }

    var body: some View {
        MonoGallery {
            MonoSection("Ночные и дробные смены") {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 0) { days }
                    VStack { days }
                }
                MonoCard {
                    if selection == 0 {
                        MonoRow(title: Text("Ночная · Пример А"), symbol: "moon.fill",
                                detail: Text("20:00–08:00"), symbolColor: .indigo)
                        Divider()
                        MonoRow(title: Text("Вечерняя · Пример Б"), symbol: "sunset.fill", detail: Text("18:00–21:00"))
                        MonoWarning("Смены двух профилей пересекаются с 20:00 до 21:00.")
                    } else {
                        MonoRow(title: Text("Дробная · Пример А"), symbol: "sun.max.fill",
                                detail: Text("08:00–12:00 · 16:00–20:00"))
                    }
                }
            }
            MonoSection("Тип смены") {
                MonoCard {
                    MonoShiftSelector(choices: [
                        MonoShiftChoice(id: 0, title: Text("Дневная"), symbol: "sun.max", symbolColor: .orange),
                        MonoShiftChoice(id: 1, title: Text("Ночная"), symbol: "moon", symbolColor: .indigo),
                        MonoShiftChoice(id: 2, title: Text("Выходной"), symbol: "house")
                    ], selection: $type)
                }
            }
        }
    }

    private var days: some View {
        ForEach(0..<7, id: \.self) { index in
            MonoCalendarCell(
                date: Calendar.current.date(byAdding: .day, value: index, to: anchor) ?? anchor,
                mark: index == 0 ? Text("Н+") : Text("Д"),
                description: index == 0 ? Text("Ночная и вечерняя, конфликт") : Text("Дробная смена"),
                isSelected: index == selection,
                hasConflict: index == 0,
                shiftColor: index == 0 ? .indigo : .orange
            ) { selection = index }
        }
    }
}

#Preview("Несколько работ · конфликт") {
    MonoCalendarExample()
}

#Preview("Дробная смена · крупный шрифт") {
    MonoCalendarExample(selectedDay: 1)
        .dynamicTypeSize(.accessibility1)
        .preferredColorScheme(.dark)
}

private struct MonoDraftExample: View {
    @State private var draft: String
    @State private var history = ["Пример А", "Пример Б"]
    @State private var editing = true
    @State private var simulateFailure = false

    init(draft: String) {
        _draft = State(initialValue: draft)
    }

    private var valid: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        MonoGallery {
            MonoSection("История примера") {
                historyRows
            }
            Button("Изменить пример") {
                draft = history.last ?? ""
                editing = true
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .sheet(isPresented: $editing) {
            MonoEditorSheet("Пример редактора", hasChanges: draft != history.last, isValid: valid) {
                if simulateFailure { return "Не удалось сохранить пример. Черновик остался в редакторе." }
                history.append(draft)
                return nil
            } content: {
                Section {
                    MonoField("Название", text: $draft, issue: valid ? nil : "Укажите название.")
                    Toggle("Имитировать ошибку сохранения", isOn: $simulateFailure)
                }
                Section("Предпросмотр") {
                    if valid { Text(verbatim: draft) }
                    MonoNotice(.info, "Это пример. Изменения хранятся только в этом окне.")
                }
                Section("История") { historyRows }
                Section {
                    Button("Вернуть сохранённое название") { draft = history.last ?? "" }
                        .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
                        .disabled(draft == history.last)
                    Button("Очистить поле", role: .destructive) { draft = "" }
                        .buttonStyle(MonoPrimaryStyle())
                        .disabled(draft.isEmpty)
                }
            }
        }
    }

    private var historyRows: some View {
        ForEach(history.indices, id: \.self) { index in
            Text(verbatim: history[index])
        }
    }
}

#Preview("Черновик · валидный · история") {
    MonoDraftExample(draft: "Пример Б")
}

#Preview("Черновик · ошибка") {
    MonoDraftExample(draft: "")
        .preferredColorScheme(.dark)
}

#Preview("Черновик · несохранённые изменения") {
    MonoDraftExample(draft: "Пример В")
}
#endif
