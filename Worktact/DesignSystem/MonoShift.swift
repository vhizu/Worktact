import SwiftUI

/// The caller supplies the single current metric and its supporting information.
struct MonoStatusCard<Content: View>: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let profile: Text
    private let inverted: Bool
    private let content: Content

    init(
        _ title: LocalizedStringKey,
        symbol: String,
        profile: Text,
        inverted: Bool = true,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.symbol = symbol
        self.profile = profile
        self.inverted = inverted
        self.content = content()
    }

    var body: some View {
        MonoCard(inverted: inverted) {
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                Label(title, systemImage: symbol)
                    .font(Mono.heading)
                    .accessibilityAddTraits(.isHeader)
                profile
                    .font(Mono.detail)
                    .foregroundStyle(Mono.muted)
            }
            content
        }
    }
}

struct MonoMetric: View {
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 48
    private let label: LocalizedStringKey
    private let value: Text

    init(label: LocalizedStringKey, value: Text) {
        self.label = label
        self.value = value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.tight) {
            Text(label).font(Mono.detail).foregroundStyle(Mono.muted)
            ViewThatFits(in: .horizontal) {
                value.font(.system(size: size, weight: .bold)).monospacedDigit()
                value.font(Mono.display)
                value.font(Mono.figure).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Confine scheduled updates to the readout. The provided closure derives its
/// display from timestamps, never from a count of redraws.
struct MonoTicker<Content: View>: View {
    private let start: Date
    private let content: (Date) -> Content

    init(start: Date, @ViewBuilder content: @escaping (Date) -> Content) {
        self.start = start
        self.content = content
    }

    var body: some View {
        TimelineView(.periodic(from: start, by: 1)) { context in
            content(context.date)
        }
    }
}

struct MonoShiftChoice<ID: Hashable>: Identifiable {
    let id: ID
    let title: Text
    let symbol: String
    var detail: Text?
    var symbolColor: Color?
}

struct MonoShiftSelector<ID: Hashable>: View {
    let choices: [MonoShiftChoice<ID>]
    @Binding var selection: ID

    var body: some View {
        ForEach(choices) { choice in
            let selected = choice.id == selection
            Button {
                selection = choice.id
            } label: {
                HStack(spacing: Mono.Space.small) {
                    MonoRow(title: choice.title, symbol: choice.symbol,
                            detail: choice.detail, symbolColor: choice.symbolColor)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(selected ? Mono.ink : Mono.muted)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// Use the full date and interval names in speech, even when the visual mark
/// is a short code. Switch to a list when seven targets cannot fit.
struct MonoCalendarCell: View {
    let date: Date
    let mark: Text
    let description: Text
    let isSelected: Bool
    let hasConflict: Bool
    var shiftColor: Color?
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            VStack(spacing: Mono.Space.tight) {
                Text(date, format: .dateTime.day())
                    .font(.body.weight(isSelected ? .bold : .regular))
                    .monospacedDigit()
                HStack(spacing: 0) {
                    mark
                    if hasConflict {
                        Image(systemName: "exclamationmark.triangle.fill")
                    }
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, Mono.Space.tight)
                .background((shiftColor ?? .clear).opacity(0.14), in: Capsule())
            }
            .foregroundStyle(Mono.ink)
            .padding(.vertical, Mono.Space.tight)
            .frame(minWidth: Mono.minimumTarget, maxWidth: .infinity, minHeight: Mono.minimumTarget)
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: Mono.controlRadius)
                        .strokeBorder(Mono.ink, lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(date, format: .dateTime.weekday(.wide).day().month(.wide).year()))
        .accessibilityValue(description)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
