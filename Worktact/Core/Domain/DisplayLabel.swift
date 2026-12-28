import Foundation

/// Comparison only. Keep the original spelling for display and export.
enum DisplayLabel {
    static func normalized(_ title: String) -> String {
        let visible = title.unicodeScalars.filter {
            !$0.properties.isDefaultIgnorableCodePoint && $0.properties.generalCategory != .format && $0.value != 0x2800
        }
        return String(visible).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
    }
}
