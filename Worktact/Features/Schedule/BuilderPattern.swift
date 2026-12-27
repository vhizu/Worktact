import SwiftUI

enum BuilderPreset {
    case day, night, split

    func make() -> ShiftTypeSnapshot? {
        let name: String
        let color: UInt32
        let sample: [BuilderPeriod?]
        switch self {
        case .day:
            name = String(localized: "Дневная")
            color = 0x287D75
            sample = [BuilderPeriod.example(from: 8, to: 20)]
        case .night:
            name = String(localized: "Ночная")
            color = 0x6950B5
            sample = [BuilderPeriod.example(from: 20, to: 8, days: 1)]
        case .split:
            name = String(localized: "Дробная")
            color = 0xAD5725
            sample = [BuilderPeriod.example(from: 8, to: 12), BuilderPeriod.example(from: 16, to: 20)]
        }
        let periods = sample.compactMap { $0?.period }
        guard periods.count == sample.count else { return nil }
        return ShiftTypeSnapshot(typeID: UUID(), versionID: UUID(), name: name, colorRGB: color, periods: periods)
    }
}

enum BuilderPrompt {
    case exit, removeDay, removeSlot(UUID), rest, reset(ScheduleDraft.Example?)

    var title: LocalizedStringKey {
        switch self {
        case .exit: "Сохранить изменения?"
        case .removeDay: "Удалить этот день и сократить цикл?"
        case .removeSlot: "Убрать назначение из этого дня?"
        case .rest: "Сделать день выходным и убрать все назначения?"
        case .reset: "Заменить дни текущего цикла?"
        }
    }
}

struct BuilderPattern: View {
    @Environment(\.dynamicTypeSize) private var size
    @Binding var model: BuilderDraft
    @Binding var editor: BuilderTypeRequest?
    @Binding var prompt: BuilderPrompt?
    let source: EditorSource

    private var cycle: Bool { model.schedule.mode == .cycle }
    private var types: [ShiftTypeSnapshot] { model.catalog(source) }

    var body: some View {
        if cycle {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: size.isAccessibilitySize ? 105 : 61))]) {
                    example("2/2", .twoTwo, id: "22")
                    example("3/3", .threeThree, id: "33")
                    example("5/2", .fiveTwo, id: "52")
                    example("Свой", nil, id: "custom")
                }
            } header: {
                Text("Примеры цикла")
            } footer: {
                Text("В примерах рабочий день длится с 08:00 до 20:00. Дни и часы можно изменить.")
            }
        }

        if model.schedule.mode == .manual {
            manual
        } else {
            grid
        }
        selectedDay
    }

    private func example(_ title: LocalizedStringKey, _ example: ScheduleDraft.Example?, id: String) -> some View {
        Button {
            if model.schedule.cycle == [[]] {
                model.usePreset(example, source: source)
            } else {
                prompt = .reset(example)
            }
        } label: {
            Text(title).font(Mono.action)
                .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget)
                .background(Mono.ink.opacity(0.07), in: RoundedRectangle(cornerRadius: Mono.controlRadius))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("builder.example.\(id)")
    }

    private var manual: some View {
        Section {
            BuilderDateField(title: "Дата смены", day: $model.manualDay)
                .accessibilityIdentifier("builder.manual.date")
            if model.manualDay < model.schedule.effective {
                MonoWarning("Выбрана дата до начала действия графика.")
            }
            if !model.schedule.manual.isEmpty {
                Menu {
                    ForEach(model.schedule.manual.keys.sorted(), id: \.self) { date in
                        Button { model.manualDay = date } label: {
                            BuilderDateLabel(day: date)
                        }
                    }
                } label: {
                    LabeledContent("Назначенные даты") {
                        Text(model.schedule.manual.count, format: .number)
                        Image(systemName: "chevron.up.chevron.down")
                    }
                    .frame(minHeight: Mono.minimumTarget)
                }
                .accessibilityIdentifier("builder.manual.assigned")
            }
        } footer: {
            Text("Выбирайте дату и добавляйте смены. Они не повторяются автоматически.")
        }
    }

    private var grid: some View {
        let values = cycle ? model.schedule.cycle : model.schedule.week
        let selection = cycle ? model.cycleIndex : model.weekIndex
        let first = selection / 12 * 12
        let end = min(first + 12, values.count)
        let columns = size.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 120))]
        return Section {
            LazyVGrid(columns: columns, spacing: Mono.Space.small) {
                ForEach(first..<end, id: \.self) { index in
                    Button {
                        if cycle { model.cycleIndex = index } else { model.weekIndex = index }
                    } label: {
                        BuilderDayCell(index: index, cycle: cycle, slots: values[index], selected: index == selection)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(index == selection ? .isSelected : [])
                    .accessibilityIdentifier("builder.day.\(index)")
                }
            }
            if values.count > 12 {
                HStack {
                    Button("Назад", systemImage: "chevron.left") { model.cycleIndex = first - 1 }
                        .disabled(first == 0)
                    Spacer()
                    Text(verbatim: "\(first + 1)–\(end) / \(values.count)").monospacedDigit()
                    Spacer()
                    Button("Далее", systemImage: "chevron.right") { model.cycleIndex = end }
                        .disabled(end == values.count)
                }
                .frame(minHeight: Mono.minimumTarget)
                .buttonStyle(.borderless)
                .labelStyle(.iconOnly)
            }
            if cycle {
                Button("Добавить день", systemImage: "plus") {
                    model.schedule.cycle.append([])
                    model.cycleIndex = model.schedule.cycle.count - 1
                }
                .frame(minHeight: Mono.minimumTarget)
                .accessibilityIdentifier("builder.addDay")
                if values.count > 1 {
                    NavigationLink {
                        BuilderOrder(model: $model)
                    } label: {
                        MonoRow(title: Text("Порядок дней"), symbol: "arrow.up.arrow.down")
                    }
                    .accessibilityIdentifier("builder.order")
                }
            }
        } header: {
            if cycle {
                LabeledContent("Дней в цикле") { Text(values.count, format: .number) }
            } else {
                Text("Дни недели")
            }
        }
    }

    private var selectedDay: some View {
        Section {
            if model.slots.isEmpty {
                MonoRow(title: Text("Выходной"), symbol: "moon.zzz")
            }
            ForEach(model.slots) { slot in
                assignment(slot)
            }
            if !model.slots.isEmpty {
                BuilderSample(periods: model.slots.flatMap(\.type.periods), day: model.sampleDay,
                              zone: source.policy.zone)
            }
            Menu {
                ForEach(types, id: \.typeID) { type in
                    Button { model.assign(type) } label: { Text(verbatim: type.name) }
                }
                Section("Примеры") {
                    Button("Дневная · 08–20") { add(.day) }
                    Button("Ночная · 20–08") { add(.night) }
                    Button("Дробная · 08–12 и 16–20") { add(.split) }
                }
            } label: {
                MonoRow(title: Text("Добавить смену"), symbol: "plus.circle")
            }
            .accessibilityIdentifier("builder.addShift")
            Button("Создать тип смены", systemImage: "square.and.pencil") {
                editor = BuilderTypeRequest(target: .add, initial: nil)
            }
            .frame(minHeight: Mono.minimumTarget)
            .accessibilityIdentifier("builder.newType")
            if !types.isEmpty {
                Menu {
                    ForEach(types, id: \.typeID) { type in
                        Button { editor = BuilderTypeRequest(target: .shared, initial: type) } label: {
                            Text(verbatim: type.name)
                        }
                    }
                } label: {
                    MonoRow(title: Text("Изменить общий тип"), symbol: "rectangle.stack")
                }
                .accessibilityIdentifier("builder.catalog")
            }
            if !model.slots.isEmpty {
                Button("Сделать выходным", systemImage: "moon.zzz", role: .destructive) { prompt = .rest }
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityIdentifier("builder.rest")
            }
            if cycle && model.schedule.cycle.count > 1 {
                Button("Удалить день из цикла", systemImage: "trash", role: .destructive) { prompt = .removeDay }
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityIdentifier("builder.removeDay")
            }
        } header: {
            switch model.schedule.mode {
            case .cycle: BuilderDayName(index: model.cycleIndex, cycle: true)
            case .week: BuilderDayName(index: model.weekIndex, cycle: false)
            case .manual: BuilderDateLabel(day: model.manualDay)
            }
        }
        .multilineTextAlignment(.leading)
    }

    private func assignment(_ slot: DaySlot) -> some View {
        let index = model.slots.firstIndex { $0.id == slot.id } ?? 0
        return VStack(alignment: .leading, spacing: Mono.Space.small) {
            HStack {
                BuilderBar(rgb: slot.type.colorRGB)
                Text(verbatim: slot.type.name).font(Mono.action)
            }
            ForEach(slot.type.periods) { period in
                BuilderPeriodLabel(period: period)
            }
            Menu {
                Button("Копия для этого дня") {
                    editor = BuilderTypeRequest(target: .copy(slot.id), initial: slot.type)
                }
                if let latest = types.first(where: { $0.typeID == slot.type.typeID }) {
                    Button("Изменить общий тип") { editor = BuilderTypeRequest(target: .shared, initial: latest) }
                }
                if !types.isEmpty {
                    Menu("Заменить тип") {
                        ForEach(types, id: \.typeID) { type in
                            Button { model.assign(type, replacing: slot.id) } label: {
                                Text(verbatim: type.name)
                            }
                        }
                    }
                }
                Button("Убрать назначение", role: .destructive) { prompt = .removeSlot(slot.id) }
            } label: {
                Label("Изменить назначение", systemImage: "ellipsis.circle")
                    .frame(minHeight: Mono.minimumTarget)
            }
            .accessibilityIdentifier("builder.slot.\(index)")
        }
    }

    private func add(_ preset: BuilderPreset) {
        guard let example = preset.make() else { return }
        let type = model.suggest(example, source: source)
        model.assign(type)
    }
}

extension BuilderDraft {
    mutating func usePreset(_ example: ScheduleDraft.Example?, source: EditorSource) {
        guard let example, let candidate = BuilderPreset.day.make() else {
            reset(nil, using: nil)
            return
        }
        let type = suggest(candidate, source: source)
        reset(example, using: type)
    }
}

private struct BuilderDayName: View {
    let index: Int
    let cycle: Bool

    var body: some View {
        if cycle {
            HStack(spacing: Mono.Space.tight) {
                Text("День")
                Text(index + 1, format: .number)
            }
        } else if let date = LocalDay(year: 2001, month: 1, day: index + 1) {
            // The weekly grid is Monday-first, as is the underlying pattern.
            Text(BuilderCivil.date(date), format: .dateTime.weekday(.wide))
                .environment(\.timeZone, .gmt)
        }
    }
}

private struct BuilderDayCell: View {
    let index: Int
    let cycle: Bool
    let slots: [DaySlot]
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Mono.controlRadius, style: .continuous)
        let periods = slots.flatMap(\.type.periods)
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            HStack {
                BuilderDayName(index: index, cycle: cycle)
                Spacer(minLength: 0)
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }
            .font(.subheadline.weight(.semibold))
            if let slot = slots.first {
                HStack(spacing: Mono.Space.tight) {
                    BuilderBar(rgb: slot.type.colorRGB)
                    Text(verbatim: slot.type.name).font(Mono.action)
                }
                if periods.count == 1, let first = periods.first {
                    BuilderPeriodLabel(period: first).font(.caption)
                } else {
                    HStack {
                        Text("Интервалов")
                        Text(periods.count, format: .number)
                    }.font(.caption)
                }
            } else {
                Text("Выходной").font(Mono.detail).foregroundStyle(Mono.muted)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(Mono.Space.small)
        .frame(maxWidth: .infinity, minHeight: 82, alignment: .topLeading)
        .background(Mono.ink.opacity(0.045), in: shape)
        .overlay { if selected { shape.strokeBorder(Mono.ink, lineWidth: 2) } }
        .contentShape(shape)
    }
}

private struct BuilderOrder: View {
    @Binding var model: BuilderDraft

    var body: some View {
        List {
            Section {
                Button("Выше", systemImage: "arrow.up") { model.moveDay(to: model.cycleIndex - 1) }
                    .disabled(model.cycleIndex == 0)
                    .accessibilityIdentifier("builder.moveEarlier")
                Button("Ниже", systemImage: "arrow.down") { model.moveDay(to: model.cycleIndex + 1) }
                    .disabled(model.cycleIndex + 1 == model.schedule.cycle.count)
                    .accessibilityIdentifier("builder.moveLater")
            } header: {
                BuilderDayName(index: model.cycleIndex, cycle: true)
            }
            Section {
                ForEach(Array(model.schedule.cycle.indices), id: \.self) { index in
                    Button { model.cycleIndex = index } label: {
                        BuilderDayCell(index: index, cycle: true, slots: model.schedule.cycle[index],
                                       selected: index == model.cycleIndex)
                    }
                    .buttonStyle(.plain)
                }
                .onMove { from, destination in
                    guard let index = from.first, from.count == 1 else { return }
                    model.cycleIndex = index
                    model.moveDay(to: destination > index ? destination - 1 : destination)
                }
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Порядок дней")
    }
}
