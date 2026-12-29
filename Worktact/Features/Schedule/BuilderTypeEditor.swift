import SwiftUI

struct BuilderTypeEditor: View {
    let request: BuilderTypeRequest
    let sample: LocalDay?
    let zone: String
    let profile: String
    let apply: (ShiftTypeSnapshot) -> Void
    @State private var draft: BuilderTypeDraft
    @State private var original: BuilderTypeDraft
    @State private var removal: UUID?
    private enum Field: Hashable { case name, offset(UUID) }
    @FocusState private var keyboard: Field?

    init(request: BuilderTypeRequest, sample: LocalDay?, zone: String, profile: String,
         apply: @escaping (ShiftTypeSnapshot) -> Void) {
        self.request = request
        self.sample = sample
        self.zone = zone
        self.profile = profile
        self.apply = apply
        let initial = BuilderTypeDraft(request)
        _draft = State(initialValue: initial)
        _original = State(initialValue: initial)
    }

    private var title: LocalizedStringKey {
        switch request.target {
        case .add: "Новый тип смены"
        case .copy: "Копия для этого дня"
        case .shared: "Изменить общий тип"
        }
    }

    private var color: Binding<Color> {
        Binding(get: { BuilderBar.color(draft.color) }, set: { choice in
            var r: CGFloat = 0
            var g: CGFloat = 0
            var b: CGFloat = 0
            guard UIColor(choice).getRed(&r, green: &g, blue: &b, alpha: nil) else { return }
            func byte(_ value: CGFloat) -> UInt32 { UInt32((min(1, max(0, value)) * 255).rounded()) }
            draft.color = (byte(r) << 16) | (byte(g) << 8) | byte(b)
        })
    }

    var body: some View {
        ScrollViewReader { scroll in editor(scroll) }
    }

    private func editor(_ scroll: ScrollViewProxy) -> some View {
        MonoEditorSheet(title, hasChanges: draft != original, isValid: draft.valid,
                        keyboardDone: { keyboard = nil }, save: accept) {
            Section {
                MonoRow(title: Text(verbatim: profile), symbol: "briefcase", detail: Text(verbatim: zone))
                let blank = draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                MonoField("Название", text: $draft.name, issue: blank && draft != original ? "Введите название" : nil,
                          inputID: "builder.type.name")
                    .focused($keyboard, equals: .name)
                    .submitLabel(.done)
                    .onSubmit { keyboard = nil }
                    .id(Field.name)
                ColorPicker("Цвет", selection: color, supportsOpacity: false)
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityIdentifier("builder.type.color")
            } footer: {
                switch request.target {
                case .add:
                    Text("Тип добавится к выбранному дню. Его можно использовать повторно.")
                case .copy:
                    Text("Отдельный тип заменит только это назначение. В цикле или неделе такой день будет повторяться.")
                case .shared:
                    Text("Обновятся все назначения этого типа в черновике. Сохранённые версии графика сохранят прежние часы.")
                }
            }
            ForEach($draft.periods) { $row in
                let index = draft.periods.firstIndex { $0.id == row.id } ?? 0
                Section {
                    BuilderTimeField(title: "Начало", time: $row.start)
                        .accessibilityLabel(Text("Начало интервала \(index + 1)"))
                        .accessibilityIdentifier("builder.type.start.\(index)")
                    BuilderTimeField(title: "Окончание", time: $row.end)
                        .accessibilityLabel(Text("Окончание интервала \(index + 1)"))
                        .accessibilityIdentifier("builder.type.end.\(index)")
                    offsetField($row, index: index)
                        .id(Field.offset(row.id))
                    if let value = row.period {
                        BuilderPeriodLabel(period: value)
                            .accessibilityIdentifier("builder.type.range.\(index)")
                        if let end = sample?.adding(days: value.endDayOffset) {
                            LabeledContent("Дата окончания") { BuilderDateLabel(day: end) }
                        } else {
                            MonoNotice(.error, "Дата окончания за пределами календаря.")
                        }
                    } else if let value = Int(row.offset), value == 0 {
                        MonoNotice(.error, "Окончание должно быть позже начала. Для ночной смены увеличьте число дней.")
                    } else {
                        MonoNotice(.error, "Введите целое число дней от 0 до 3 660 000.")
                    }
                    if draft.periods.count > 1 {
                        Button("Убрать интервал \(index + 1)", systemImage: "minus.circle", role: .destructive) {
                            removal = row.id
                        }
                        .frame(minHeight: Mono.minimumTarget)
                        .accessibilityIdentifier("builder.type.remove.\(index)")
                    }
                } header: {
                    HStack {
                        Text("Интервал")
                        Text(index + 1, format: .number)
                    }
                } footer: {
                    if index == 0 {
                        Text("0 — тот же день, 1 — следующий. Для длинной смены введите больше дней.")
                    }
                }
            }
            Section {
                Button("Добавить интервал", systemImage: "plus") {
                    if let next = BuilderPeriod.example(from: 16, to: 20) { draft.periods.append(next) }
                }
                .accessibilityIdentifier("builder.type.addPeriod")
                .frame(minHeight: Mono.minimumTarget)
                if draft.periods.allSatisfy({ $0.period != nil }) {
                    BuilderSample(periods: draft.periods.compactMap(\.period), day: sample, zone: zone)
                }
            } footer: {
                Text("Каждый интервал станет отдельной сменой. Промежуток между ними не входит в рабочее время.")
            }
        }
        .task(id: keyboard) { @MainActor in
            guard let target = keyboard else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard !Task.isCancelled, target == keyboard else { return }
            scroll.scrollTo(target, anchor: .center)
        }
        .alert(removalTitle, isPresented: Binding(
            get: { removal != nil }, set: { if !$0 { removal = nil } }
        ), presenting: removal) { id in
            Button("Убрать", role: .destructive) { draft.periods.removeAll { $0.id == id } }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var removalTitle: LocalizedStringKey {
        guard let removal, let index = draft.periods.firstIndex(where: { $0.id == removal }) else {
            return "Убрать интервал?"
        }
        return "Убрать интервал \(index + 1)?"
    }

    private func offsetField(_ row: Binding<BuilderPeriod>, index: Int) -> some View {
        let value = Binding<Int>(get: { min(3_660_000, max(0, Int(row.wrappedValue.offset) ?? 0)) },
                                 set: { row.wrappedValue.offset = String($0) })
        return VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text("Дней до окончания").font(Mono.detail)
            HStack {
                TextField("Дней до окончания", text: row.offset)
                    .keyboardType(.numberPad)
                    .focused($keyboard, equals: .offset(row.wrappedValue.id))
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityLabel(Text("Дней до окончания интервала \(index + 1)"))
                    .accessibilityIdentifier("builder.type.offset.\(index)")
                Stepper("Дней до окончания", value: value, in: 0...3_660_000)
                    .labelsHidden()
                    .frame(minHeight: Mono.minimumTarget)
                    .accessibilityLabel(Text("Дней до окончания интервала \(index + 1)"))
                    .accessibilityIdentifier("builder.type.step.\(index)")
            }
        }
    }

    private func accept() async -> LocalizedStringKey? {
        do {
            let snapshot = try draft.snapshot()
            guard let sample, snapshot.periods.allSatisfy({ sample.adding(days: $0.endDayOffset) != nil })
            else { return "Дата окончания за пределами календаря." }
            apply(snapshot)
            return nil
        } catch {
            return trackingMessage(error)
        }
    }
}
