import SwiftUI

private struct PayFocus: ViewModifier {
    let scroll: ScrollViewProxy
    let anchor: String
    @FocusState private var focused: Bool

    init(scroll: ScrollViewProxy, anchor: String) {
        self.scroll = scroll
        self.anchor = anchor
    }

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .id(anchor)
            .task(id: focused) { @MainActor in
                guard focused else { return }
                // Wait for keyboard layout once per focus change. Validation
                // and subsequent keystrokes should leave the scroll alone.
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                guard focused, !Task.isCancelled else { return }
                scroll.scrollTo(anchor, anchor: .center)
            }
    }
}

/// The native editing surface itself occupies the whole outlined area.
/// A minimum frame outside a vertical TextField only enlarges its wrapper.
struct PayEditorField: View {
    private let label: LocalizedStringKey
    @Binding private var text: String
    private let issue: LocalizedStringKey?
    private let inputID: String?
    private let context: Text?
    @State private var edited = false

    init(_ label: LocalizedStringKey, text: Binding<String>, issue: LocalizedStringKey? = nil,
         inputID: String? = nil, context: Text? = nil) {
        self.label = label
        _text = text
        self.issue = issue
        self.inputID = inputID
        self.context = context
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(label)
                .font(Mono.detail)
                .foregroundStyle(Mono.muted)
                .accessibilityHidden(true)
            Text(verbatim: text.isEmpty ? " " : text)
                .font(.body)
                .lineLimit(1...5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: 52)
                .hidden()
                .accessibilityHidden(true)
                .overlay {
                    let field = TextEditor(text: $text)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .accessibilityLabel(context.map { Text("\(Text(label)) — \($0)") } ?? Text(label))
                    if let inputID { field.accessibilityIdentifier(inputID) }
                    else { field }
                }
                .background(Mono.background, in: RoundedRectangle(cornerRadius: 6))
                .overlay { MonoFieldBorder() }
            if let issue {
                if !edited && text.isEmpty {
                    Text("Заполните поле для расчёта.")
                        .font(Mono.detail)
                        .foregroundStyle(Mono.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    MonoNotice(.error, issue)
                }
            }
        }
        .onChange(of: text) { edited = true }
    }
}

struct PayComponentFields: View {
    @Binding var row: PayComponentDraft
    let group: PayLine.Group
    let currency: String
    let hours: [PayComponentDraft]
    let labels: PayComponentLabels
    let scroll: ScrollViewProxy

    static func nameAnchor(_ id: UUID) -> String { "name." + id.uuidString }

    private var choices: [PayDraftBasis] {
        switch row.kind {
        case .salary: PayDraftBasis.period
        case .fixed: [.perUnit] + PayDraftBasis.period
        case .percent: group == .deduction ? [.base, .gross, .remaining] : [.base, .grossSoFar]
        default: []
        }
    }

    var body: some View {
        if group != .base {
            let prefix = group == .addition ? "pay.addition.enabled." : "pay.deduction.enabled."
            Toggle("Применять правило", isOn: $row.enabled)
                .frame(minHeight: 44)
                .accessibilityIdentifier(prefix + row.id.uuidString)
        }
        if row.enabled {
            PayEditorField("Название", text: $row.name,
                           issue: row.name.hasPayLabel ? nil : PayDraftIssue.label.message,
                           inputID: group == .base ? "pay.base.name" :
                            group == .addition ? "pay.addition.name" : "pay.deduction.name")
                .modifier(PayFocus(scroll: scroll, anchor: Self.nameAnchor(row.id)))
            HStack(alignment: .firstTextBaseline) {
                PayEditorField(row.kind.valueTitle, text: $row.amount,
                          issue: (try? PayComponentDraft.number(row.amount)) == nil ? PayDraftIssue.number.message : nil)
                    .keyboardType(.decimalPad)
                Text(verbatim: row.kind.isPercent ? "%" : currency)
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
            }
            .modifier(PayFocus(scroll: scroll, anchor: "amount." + row.id.uuidString))
            if !choices.isEmpty {
                Picker("База расчёта", selection: $row.basis) {
                    Text("Выберите").tag(PayDraftBasis?.none)
                    ForEach(choices, id: \.self) { choice in
                        Text(choice.editorTitle).tag(Optional(choice))
                    }
                }
                    .accessibilityIdentifier("pay.component.basis")
                if row.basis == nil { MonoWarning(PayDraftIssue.basis.message) }
            }
            if row.needsUnit {
                PayEditorField(row.kind == .piece ? "Единица выработки" : "Название единицы", text: $row.unit,
                          issue: PayComponentDraft.validCode(row.unit) ? nil : PayDraftIssue.unit.message)
                    .autocorrectionDisabled()
                    .modifier(PayFocus(scroll: scroll, anchor: "unit." + row.id.uuidString))
            }
            if row.kind == .premiumPercent {
                Picker("Часовая ставка", selection: $row.source) {
                    Text("Выберите").tag(UUID?.none)
                    if let source = row.source, !hours.contains(where: { $0.id == source }) {
                        Text("Ставка удалена").tag(Optional(source))
                    }
                    ForEach(hours) { hour in
                        Text(verbatim: labels.rates[hour.id] ?? hour.name).tag(Optional(hour.id))
                    }
                }
                    .accessibilityIdentifier("pay.component.source")
                if !hours.contains(where: { $0.id == row.source }) { MonoWarning(PayDraftIssue.source.message) }
            }
            if row.kind.premium { conditions }
            guidance
        } else {
            Text("Правило не войдёт в новую версию. В прежней версии оно сохранится.")
                .font(Mono.detail).foregroundStyle(Mono.muted)
        }
    }

    @ViewBuilder private var conditions: some View {
        Toggle("Все оплачиваемые часы", isOn: $row.everySegment)
        if !row.everySegment {
            Text("Все отмеченные условия должны выполняться одновременно.").font(Mono.detail)
            Toggle("Ночные часы", isOn: $row.night)
            Toggle("Сверхурочные", isOn: $row.overtime)
            Toggle("Особые дни", isOn: $row.special)
            ForEach($row.codes) { $code in
                let id = code.id
                HStack {
                    PayEditorField("Код условия", text: $code.text)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Button(role: .destructive) {
                        row.codes.removeAll { $0.id == id }
                    } label: {
                        Label("Удалить условие", systemImage: "minus.circle").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.borderless)
                }
            }
            Button("Добавить своё условие", systemImage: "plus") { row.codes.append(.init()) }
                .buttonStyle(.borderless)
            if row.marks.isEmpty || !row.codes.allSatisfy({ PayComponentDraft.validCode($0.text) })
                || Set(row.codes.map(\.text)).count != row.codes.count {
                MonoWarning(PayDraftIssue.condition.message)
            }
        }
    }

    @ViewBuilder private var guidance: some View {
        Group {
            if row.kind == .hourly {
                Text("Час равен 60 минутам оплачиваемого времени. Неоплачиваемый отдых исключается.")
            }
            if row.kind == .piece {
                Text("Количество вводится отдельно. Одинаковые названия используют одно количество.")
            }
            if row.basis == .perUnit {
                Text("Укажите количество вручную. Если смена оплачивается целиком, посчитайте все её части как одну единицу. Приложение не объединяет части автоматически.")
            } else if row.basis == .full {
                Text("Сумма начисляется один раз за расчётный период, независимо от числа смен.")
            } else if let basis = row.basis, PayDraftBasis.period.contains(basis) {
                Text("Сумма за полный период умножается на отношение части к норме. Доля не может превышать единицу.")
            }
            if row.kind == .premiumPercent {
                Text("Процент применяется к исходной ставке только за подходящие оплачиваемые часы.")
            }
        }
        .font(Mono.detail).foregroundStyle(Mono.muted)
    }
}

struct PayComponentSummary: View {
    let row: PayComponentDraft
    let currency: String
    let labels: PayComponentLabels

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            if row.name.hasPayLabel { Text(verbatim: labels.names[row.id] ?? row.name).font(Mono.action) }
            Text(row.kind.editorTitle)
            if !row.amount.isEmpty {
                Text(verbatim: row.amount + (row.kind.isPercent ? "%" : " " + currency)).monospacedDigit()
            }
            if let basis = row.basis { Text(basis.editorTitle) }
            if row.needsUnit { Text(verbatim: row.unit) }
            if row.kind.premium {
                if row.everySegment { Text("Все оплачиваемые часы") }
                else {
                    if row.night { Text("Ночные часы") }
                    if row.overtime { Text("Сверхурочные") }
                    if row.special { Text("Особые дни") }
                    ForEach(row.codes) { code in Text("Код условия — \(code.text)") }
                }
                if let rate = labels.hourlySources[row.id] {
                    Text("Часовая ставка")
                    Text(verbatim: rate).monospacedDigit()
                }
            }
            if !row.enabled { Label("Выключено", systemImage: "pause.circle") }
            else if (try? row.validate(hourly: labels.hourlyIDs)) == nil {
                Label("Заполните правило", systemImage: "exclamationmark.circle")
            } else {
                Label("Включено", systemImage: "checkmark.circle")
            }
        }
        .font(Mono.detail)
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
