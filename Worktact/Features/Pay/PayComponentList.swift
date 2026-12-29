import SwiftUI

struct PayComponentList: View {
    @Binding var rows: [PayComponentDraft]
    let group: PayLine.Group
    let currency: String
    let hours: [PayComponentDraft]
    let labels: PayComponentLabels
    let scroll: ScrollViewProxy
    @State private var expanded: UUID?
    @State private var adding = false

    private var kinds: [PayDraftKind] {
        switch group {
        case .base: PayDraftKind.bases
        case .addition: PayDraftKind.additions
        case .deduction: PayDraftKind.deductions
        }
    }

    private var action: LocalizedStringKey {
        switch group {
        case .base: "Добавить составляющую"
        case .addition: "Добавить надбавку"
        case .deduction: "Добавить удержание"
        }
    }

    var body: some View {
        ForEach($rows) { $row in
            let id = row.id
            let target = labels.rates[id] ?? row.name
            DisclosureGroup(isExpanded: Binding(
                get: { expanded == id },
                set: { open in
                    if open { expanded = id }
                    else if expanded == id { expanded = nil }
                }
            )) {
                PayComponentFields(row: $row, group: group, currency: currency, hours: hours, labels: labels, scroll: scroll)
                HStack {
                    PayMoveButtons(target: target, first: rows.first?.id == id, last: rows.last?.id == id) { step in
                        if let index = rows.firstIndex(where: { $0.id == id }), rows.indices.contains(index + step) {
                            rows.swapAt(index, index + step)
                        }
                    }
                    Spacer()
                    Button(role: .destructive) {
                        expanded = nil
                        rows.removeAll { $0.id == id }
                    } label: {
                        Label("Удалить правило", systemImage: "trash").labelStyle(.iconOnly)
                            .frame(minWidth: 44, minHeight: 44)
                    }.buttonStyle(.borderless)
                        .accessibilityValue(Text(verbatim: target))
                }
            } label: {
                PayComponentSummary(row: row, currency: currency, labels: labels)
            }
        }
        .onMove { rows.move(fromOffsets: $0, toOffset: $1) }

        Button { adding = true } label: {
            Label {
                Text(action).lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "plus")
            }
            .labelStyle(MonoActionLabelStyle())
        }
            .accessibilityLabel(Text(action))
            .buttonStyle(MonoPrimaryStyle(emphasis: .secondary))
            .onChange(of: rows.map(\.id)) { previous, current in
                if let expanded, current.count > previous.count, current.contains(expanded), !previous.contains(expanded) {
                    scroll.scrollTo(PayComponentFields.nameAnchor(expanded), anchor: .center)
                }
            }
            .confirmationDialog(action, isPresented: $adding, titleVisibility: .visible) {
                ForEach(kinds, id: \.self) { kind in
                    Button(kind.editorTitle) {
                        let item = PayComponentDraft(kind)
                        rows.append(item)
                        expanded = item.id
                    }
                }
            }
    }
}

struct PayMoveButtons: View {
    let target: String
    let first: Bool
    let last: Bool
    let move: (Int) -> Void

    var body: some View {
        Button { move(-1) } label: {
            Label("Выше", systemImage: "arrow.up").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(.borderless).disabled(first)
            .accessibilityValue(Text(verbatim: target))
        Button { move(1) } label: {
            Label("Ниже", systemImage: "arrow.down").labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
        }.buttonStyle(.borderless).disabled(last)
            .accessibilityValue(Text(verbatim: target))
    }
}

struct PayOverlapFields: View {
    @Binding var draft: PayVersionDraft
    let labels: PayComponentLabels

    var body: some View {
        Section("Совмещение надбавок") {
            Picker("При пересечении", selection: $draft.overlap) {
                Text("Выберите").tag(PayVersionDraft.Overlap?.none)
                Text("Сложить").tag(Optional(PayVersionDraft.Overlap.stack))
                Text("Сообщить о конфликте").tag(Optional(PayVersionDraft.Overlap.reject))
                Text("По приоритету").tag(Optional(PayVersionDraft.Overlap.priority))
            }
                .accessibilityIdentifier("pay.overlap")
            switch draft.overlap {
            case .priority:
                Text("В пересечении действует только первая подходящая надбавка. Порядок расчёта остальных сумм не меняется.")
                    .font(Mono.detail)
                let ids = draft.orderedPremiums
                if labels.numbered {
                    Text("Номера правил сохраняются при смене приоритета. Первой применяется верхняя подходящая надбавка.")
                        .font(Mono.detail)
                }
                ForEach(ids, id: \.self) { id in
                    if let row = labels.rows[id] {
                        VStack(alignment: .leading, spacing: Mono.Space.tight) {
                            PayComponentSummary(row: row, currency: draft.currency, labels: labels)
                            HStack {
                                PayMoveButtons(target: labels.rates[id] ?? row.name,
                                               first: ids.first == id, last: ids.last == id) { step in
                                    guard let i = ids.firstIndex(of: id), ids.indices.contains(i + step) else { return }
                                    var next = ids
                                    next.swapAt(i, i + step)
                                    draft.priority = next
                                }
                            }
                        }
                    }
                }
                .onMove { indices, target in
                    var next = ids
                    next.move(fromOffsets: indices, toOffset: target)
                    draft.priority = next
                }
            case .reject:
                Text("При совпадении условий расчёт остановится до устранения конфликта.").font(Mono.detail)
            case .stack:
                Text("Каждая подходящая надбавка начисляется за свои часы.").font(Mono.detail)
            case nil:
                MonoWarning(PayDraftIssue.overlap.message)
            }
        }
    }
}
