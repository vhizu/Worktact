import SwiftUI

enum Mono {
    static let background = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let ink = Color.primary
    static let muted = Color.primary.opacity(0.74)

    enum Space {
        static let tight: CGFloat = 4
        static let small: CGFloat = 8
        static let row: CGFloat = 12
        static let inset: CGFloat = 16
        static let section: CGFloat = 24
    }

    static let cardRadius: CGFloat = 20
    static let controlRadius: CGFloat = 12
    static let minimumTarget: CGFloat = 44
    static let heading = Font.title3.weight(.semibold)
    static let action = Font.headline
    static let detail = Font.subheadline
    static let figure = Font.title2.weight(.semibold).monospacedDigit()
    static let display = Font.largeTitle.bold().monospacedDigit()

    enum Status {
        case info, success, warning, error

        var title: LocalizedStringKey {
            switch self {
            case .info: "Информация"
            case .success: "Готово"
            case .warning: "Предупреждение"
            case .error: "Ошибка"
            }
        }

        var symbol: String {
            switch self {
            case .info: "info.circle.fill"
            case .success: "checkmark.circle.fill"
            case .warning: "exclamationmark.triangle.fill"
            case .error: "xmark.octagon.fill"
            }
        }

        // Keep the icon distinct from the user-selected navigation tint.
        func color(in scheme: ColorScheme) -> Color {
            switch self {
            case .info: scheme == .dark ? .cyan : .indigo
            case .success: scheme == .dark ? .mint : Color(red: 0.04, green: 0.40, blue: 0.25)
            case .warning: scheme == .dark ? .yellow : Color(red: 0.57, green: 0.31, blue: 0)
            case .error: scheme == .dark ? Color(red: 1, green: 0.55, blue: 0.55)
                : Color(red: 0.70, green: 0.08, blue: 0.13)
            }
        }
    }
}

struct MonoCard<Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    private let inverted: Bool
    private let content: Content

    init(inverted: Bool = false, @ViewBuilder content: () -> Content) {
        self.inverted = inverted
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Mono.cardRadius, style: .continuous)
        let opposite: ColorScheme = scheme == .light ? .dark : .light
        VStack(alignment: .leading, spacing: Mono.Space.row) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Mono.Space.inset)
        .foregroundStyle(Mono.ink)
        .environment(\.colorScheme, inverted ? opposite : scheme)
        .background(inverted ? Mono.ink : Mono.surface, in: shape)
        .overlay {
            if contrast == .increased && !inverted {
                shape.strokeBorder(Mono.muted)
            }
        }
    }
}

struct MonoSection<Content: View>: View {
    private let title: LocalizedStringKey
    private let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Mono.Space.small) {
            Text(title)
                .font(Mono.heading)
                .accessibilityAddTraits(.isHeader)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Label for a native list row, navigation link or button.
struct MonoRow: View {
    let title: Text
    let symbol: String
    var detail: Text?
    var symbolColor: Color?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Mono.Space.row) {
            Image(systemName: symbol)
                .foregroundStyle(symbolColor ?? Mono.ink)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Mono.Space.tight) {
                title.font(.body)
                if let detail {
                    detail.font(Mono.detail).foregroundStyle(Mono.muted)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct MonoNotice: View {
    @Environment(\.colorScheme) private var scheme
    private let status: Mono.Status
    private let message: LocalizedStringKey

    init(_ status: Mono.Status, _ message: LocalizedStringKey) {
        self.status = status
        self.message = message
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Mono.Space.small) {
            Image(systemName: status.symbol)
                .foregroundStyle(status.color(in: scheme))
                .accessibilityLabel(Text(status.title))
            Text(message)
                .foregroundStyle(Mono.ink)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Mono.detail)
        .accessibilityElement(children: .combine)
    }
}

struct MonoWarning: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        MonoNotice(.warning, title)
    }
}

struct MonoEmpty: View {
    private let title: LocalizedStringKey
    private let symbol: String
    private let detail: LocalizedStringKey

    init(_ title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey) {
        self.title = title
        self.symbol = symbol
        self.detail = detail
    }

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(detail)
        }
    }
}

struct MonoLoading: View {
    let title: LocalizedStringKey

    var body: some View {
        ProgressView {
            Text(title)
        }
        .frame(maxWidth: .infinity, minHeight: Mono.minimumTarget)
    }
}
