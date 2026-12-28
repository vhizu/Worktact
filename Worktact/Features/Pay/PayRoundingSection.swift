import SwiftUI
import UIKit

/// A menu picker inside a Form can reuse the height of the shorter
/// placeholder. Measure the complete title and current choice separately.
struct PayChoiceMenu<Value: Hashable>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value?
    let choices: [Value]
    let label: (Value) -> Text

    private var current: Text { selection.map(label) ?? Text("Выберите") }

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                Text("Выберите").tag(Value?.none)
                ForEach(choices, id: \.self) { choice in
                    label(choice).tag(Optional(choice))
                }
            } label: {
                EmptyView()
            }
            .pickerStyle(.inline)
        } label: {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Text(title).font(Mono.detail)
                HStack(alignment: .firstTextBaseline, spacing: Mono.Space.small) {
                    current.font(Mono.action).layoutPriority(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(Mono.detail)
                        .accessibilityHidden(true)
                }
            }
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityValue(current)
    }
}

struct PayRoundingSection: View {
    let scroll: ScrollViewProxy
    @Binding var mode: PayRounding.Mode?
    @Binding var scale: Int?
    @State private var expanded = false

    var body: some View {
        Section {
            Button {
                UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                expanded.toggle()
            } label: {
                HStack {
                    Text("Округление").multilineTextAlignment(.leading)
                    Spacer()
                    Image(systemName: expanded ? "chevron.down" : "chevron.forward")
                        .accessibilityHidden(true)
                }
                .frame(minHeight: Mono.minimumTarget)
                .contentShape(Rectangle())
            }
            .accessibilityValue(expanded ? Text("Развёрнуто") : Text("Свёрнуто"))
            .accessibilityIdentifier("pay.rounding.expand")
            .id("pay.rounding.header")
            .onChange(of: expanded) { _, open in
                if open { scroll.scrollTo("pay.rounding.header", anchor: .top) }
            }
            // Sibling form rows have independent accessibility elements at
            // all text sizes, including when the form reuses its cells.
            if expanded {
                PayChoiceMenu(title: "Способ", selection: $mode,
                              choices: [.nearestAway, .nearestEven, .down, .up]) { value in
                    switch value {
                    case .nearestAway: Text("Ближайшее, половины вверх")
                    case .nearestEven: Text("Ближайшее, половины к чётному")
                    case .down: Text("Вниз")
                    case .up: Text("Вверх")
                    }
                }
                .accessibilityIdentifier("pay.rounding.mode")
                PayChoiceMenu(title: "Знаков после запятой", selection: $scale, choices: Array(0...8)) {
                    Text(verbatim: String($0))
                }
                .accessibilityIdentifier("pay.rounding.scale")
                Text("Каждая строка округляется один раз после суммирования её часов или единиц. Итог складывается из округлённых строк.")
                    .font(Mono.detail)
            }
            if mode == nil || scale == nil { MonoWarning(PayDraftIssue.rounding.message) }
        }
    }
}
