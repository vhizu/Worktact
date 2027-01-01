import Foundation

/// An arrangement contains only the visible card kinds, never profile or shift data.
struct SettingsPreview: Equatable, Sendable {
    let visible: [TodayCard]

    /// Changing the language of weekday names must not reset the user's
    /// explicit first weekday to the locale's default.
    static func firstWeekday(calendar: Calendar, locale: Locale) -> String {
        WeekStart(rawValue: calendar.firstWeekday)?.name(in: locale) ?? "—"
    }

    init(_ preferences: Preferences) {
        visible = preferences.availableCards.filter(\.visible).map(\.id)
    }
}

extension Preferences {
    mutating func resetAppearance() {
        theme = .system
        accent = .mono
    }
}

/// A draft exists only in memory. The share sheet receives the exact same
/// immutable text that was reviewed. No session, diagnostics or file inputs.
struct FeedbackMessage: Sendable, Equatable {
    static let characterLimit = 2_000
    let text: String

    init?(_ draft: String) {
        guard draft.utf8.count <= 32_768, draft.count <= Self.characterLimit else { return nil }
        let value = draft.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.unicodeScalars.contains(where: Self.isVisibleBase),
              !value.unicodeScalars.contains(where: Self.isUnsafe),
              Self.hasOnlyFlagTags(value) else { return nil }
        text = value
    }

    private static func isVisibleBase(_ scalar: Unicode.Scalar) -> Bool {
        guard !scalar.properties.isDefaultIgnorableCodePoint, !scalar.properties.isWhitespace,
              scalar.value != 0x2800 else { return false }
        switch scalar.properties.generalCategory {
        case .control, .format, .nonspacingMark, .enclosingMark, .spacingMark, .unassigned, .privateUse:
            return false
        default:
            return true
        }
    }

    private static func isUnsafe(_ scalar: Unicode.Scalar) -> Bool {
        let code = scalar.value
        return scalar.properties.isBidiControl || (code < 32 && code != 10 && code != 9)
            || (127...159).contains(code)
    }

    /// Reject invisible tag payloads. Preserve the three subdivision flag
    /// sequences, including their terminator, without changing shared text.
    private static func hasOnlyFlagTags(_ value: String) -> Bool {
        let tagRange: ClosedRange<UInt32> = 0xE0000...0xE007F
        let scalars = value.unicodeScalars.map(\.value)
        var i = 0
        while i < scalars.count {
            if tagRange.contains(scalars[i]) {
                guard i > 0, scalars[i - 1] == 0x1F3F4, i + 5 < scalars.count,
                      scalars[i + 5] == 0xE007F else { return false }
                let tag = scalars[i..<(i + 5)]
                guard ["gbeng", "gbsct", "gbwls"].contains(where: { code in
                    tag.elementsEqual(code.utf8.map { UInt32($0) + 0xE0000 })
                }) else { return false }
                i += 6
            } else {
                i += 1
            }
        }
        return true
    }
}
