import SwiftUI
import UIKit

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
                Picker("Способ", selection: $mode) {
                    Text("Выберите").tag(PayRounding.Mode?.none)
                    Text("Ближайшее, половины вверх").tag(Optional(PayRounding.Mode.nearestAway))
                    Text("Ближайшее, половины к чётному").tag(Optional(PayRounding.Mode.nearestEven))
                    Text("Вниз").tag(Optional(PayRounding.Mode.down))
                    Text("Вверх").tag(Optional(PayRounding.Mode.up))
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pay.rounding.mode")
                Picker("Знаков после запятой", selection: $scale) {
                    Text("Выберите").tag(Int?.none)
                    ForEach(0...8, id: \.self) { n in Text(verbatim: String(n)).tag(Optional(n)) }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pay.rounding.scale")
                Text("Каждая строка округляется один раз после суммирования её часов или единиц. Итог складывается из округлённых строк.")
                    .font(Mono.detail)
            }
            if mode == nil || scale == nil { MonoWarning(PayDraftIssue.rounding.message) }
        }
    }
}
