import Foundation
import Testing
@testable import Worktact

struct SettingsPreviewTests {
    @Test func firstWeekdayRespectsEveryExplicitOverrideWhenTheInterfaceLanguageChanges() {
        let english = ["Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        let russian = ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"]
        for identifier in ["en_US", "ru_RU"] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: identifier)
            for index in english.indices {
                calendar.firstWeekday = index + 1
                let en = SettingsPreview.firstWeekday(calendar: calendar, locale: Locale(identifier: "en_US"))
                let ru = SettingsPreview.firstWeekday(calendar: calendar, locale: Locale(identifier: "ru_RU"))
                #expect(en == english[index])
                #expect(ru.lowercased() == russian[index])
                #expect(calendar.firstWeekday == index + 1)

                var preferences = Preferences()
                let next = (index + 1) % 7
                preferences.weekStart = WeekStart(rawValue: next + 1)
                let effective = preferences.displayCalendar(calendar)
                #expect(SettingsPreview.firstWeekday(calendar: effective, locale: Locale(identifier: "en_US")) == english[next])
                #expect(SettingsPreview.firstWeekday(calendar: effective, locale: Locale(identifier: "ru_RU")).lowercased() == russian[next])
                #expect(calendar.firstWeekday == index + 1)
            }
        }
    }

    @Test func previewRespectsAllModulesAndVisibility() {
        for enabled in 0..<8 {
            for shown in 0..<64 {
                var prefs = Preferences()
                if enabled & 1 != 0 { prefs.modules.insert(.earnings) }
                if enabled & 2 != 0 { prefs.modules.insert(.workspace) }
                if enabled & 4 != 0 { prefs.modules.insert(.schedule) }
                prefs.cards.reverse()
                var expected: [TodayCard] = []
                for i in prefs.cards.indices {
                    let visible = shown & (1 << i) != 0
                    prefs.cards[i].visible = visible
                    guard visible else { continue }
                    let id = prefs.cards[i].id
                    switch id {
                    case .income: if enabled & 1 != 0 { expected.append(id) }
                    case .entries: if enabled & 2 != 0 { expected.append(id) }
                    case .upcoming: if enabled & 4 != 0 { expected.append(id) }
                    default: expected.append(id)
                    }
                }
                #expect(SettingsPreview(prefs).visible == expected)
                prefs.resetCardOrder()
                #expect(SettingsPreview(prefs).visible == Array(expected.reversed()))
            }
        }
    }

    @Test func appearanceResetDoesNotChangePrivacyOrCardOrder() {
        var prefs = Preferences(theme: .dark, accent: .orange, haptics: false, modules: [.earnings])
        prefs.cards.reverse()
        for i in prefs.cards.indices where prefs.cards[i].id == .income { prefs.cards[i].visible = false }
        prefs.weekStart = .friday
        var expected = prefs
        expected.theme = .system
        expected.accent = .mono
        prefs.resetAppearance()
        #expect(prefs == expected)
        #expect(!SettingsPreview(prefs).visible.contains(.income))
        prefs.resetCardOrder()
        #expect(!SettingsPreview(prefs).visible.contains(.income))
    }

    @Test func aboutViewOnlyDisplaysValidatedNumericMetadata() {
        func validated(_ value: String?) -> String {
            let release = AppRelease(version: value, build: value)
            let report = Diagnostics(release: release, backupIssue: false)
            #expect(release.version == release.build)
            #expect(report.version == (release.version ?? "unknown"))
            #expect(report.build == report.version)
            return report.version
        }
        #expect(validated(nil) == "unknown")
        #expect(validated("1.0") == "1.0")
        #expect(validated("72") == "72")
        for invalid in [".", "...", ".1", "1.", "1..2", "１.１"] {
            #expect(validated(invalid) == "unknown")
        }
        #expect(validated("Test\\1") == "unknown")
        #expect(validated("1\n2") == "unknown")
        #expect(validated(String(repeating: "1", count: 13)) == "unknown")
    }

    @Test func feedbackIsOnlyTheReviewedMessage() {
        let message = FeedbackMessage("  Alpha\r\nBeta\t%42 🌙\n")
        #expect(message?.text == "Alpha\nBeta\t%42 🌙")
        #expect(FeedbackMessage("Пример")?.text == "Пример")
        #expect(FeedbackMessage("أب")?.text == "أب")
        #expect(FeedbackMessage("👨‍👩‍👧‍👧")?.text == "👨‍👩‍👧‍👧")
        #expect(FeedbackMessage("Test\u{200D}1")?.text == "Test\u{200D}1")
    }

    @Test func feedbackRefusesInvisibleOrMisleadingContent() {
        for value in ["", " \t\n", "\u{200B}", "\u{200D}\u{FEFF}", "ABC\u{0}DEF", "A\u{202E}B",
                      "A\u{2066}B", "A\u{0080}B", "A\u{007f}B", "X\u{0007}Y"] {
            #expect(FeedbackMessage(value) == nil)
        }
    }

    @Test func feedbackRejectsBlankAndHiddenTagSequences() {
        let hidden = "\u{E0054}\u{E0045}\u{E0053}\u{E0054}\u{E007F}"
        let flag = "\u{1F3F4}"
        let tag = "\u{E0067}\u{E0062}\u{E0065}\u{E006E}\u{E0067}"
        for invalid in ["\u{2800}", "\u{0301}", "A" + hidden, flag + hidden, "A\u{E0001}",
                        flag + tag, "A" + tag + "\u{E007F}", flag + tag + "\u{E007F}" + hidden] {
            #expect(FeedbackMessage(invalid) == nil)
        }
        let valid = flag + tag + "\u{E007F}"
        #expect(FeedbackMessage(valid)?.text == valid)
        #expect(FeedbackMessage("🇬🇧" + valid + flag)?.text == "🇬🇧" + valid + flag)
        #expect(FeedbackMessage("a\u{0301}")?.text == "a\u{0301}")
    }

    @Test func feedbackNeverSilentlyShortensTheDraft() {
        let exact = String(repeating: "🌙", count: 2_000)
        #expect(FeedbackMessage(exact)?.text == exact)
        #expect(FeedbackMessage(exact + "x") == nil)
        let veryLongCluster = "X" + String(repeating: "\u{0301}", count: 32_768)
        #expect(FeedbackMessage(veryLongCluster) == nil)
    }
}
