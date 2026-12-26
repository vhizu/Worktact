import Foundation
import Testing
@testable import Worktact

struct FormFieldDraftTests {
    private let ru = Locale(identifier: "ru_RU")

    @Test func everyTypeRoundTripsWithItsDefaultHintAndIdentifier() throws {
        let option = FormChoice(label: "Choice")
        let kinds: [(FormField.Kind, FormValue)] = [
            (.line, .text("a")), (.paragraph, .text("a\nb")),
            (.number(.init(precision: 2, signed: true, unit: "°C", minimum: try FormNumber("-1.10"))),
             .number(try FormNumber("+0.00"))),
            (.flag, .flag(false)), (.choice([option]), .choice(option.id)),
            (.date, .date(year: 2000, month: 2, day: 29)),
            (.time, .time(hour: 0, minute: 0, second: 0)),
            (.dateTime, .dateTime(unixSeconds: -1, zone: "UTC")), (.photo, .photo(UUID()))
        ]
        #expect(kinds.count == FormControlKind.allCases.count)
        for (kind, value) in kinds {
            let field = FormField(label: "X", kind: kind, required: true, hint: "Hint", initial: value)
            let draft = FormFieldDraft(field: field, locale: ru)
            #expect(draft.issue == nil)
            #expect(try draft.checkedField() == field)
        }
    }

    @Test func changingTypePreservesUnsavedOptionsAndOriginalChoice() throws {
        let option = FormChoice(label: "A")
        let other = FormChoice(label: "B")
        let original = FormField(
            label: "X", kind: .choice([option, other]), required: true, initial: .choice(option.id)
        )
        var draft = FormFieldDraft(field: original, locale: ru)
        draft.choices.swapAt(0, 1)
        draft.control = .number
        draft.initial.text = "1,"
        #expect(draft.issue == .syntax)
        draft.control = .choice
        #expect(try draft.checkedField().initial == .choice(option.id))
        draft.removeChoice(id: option.id)
        #expect(try draft.checkedField().initial == nil)
        #expect(draft.choices.map(\.id) == [other.id])
        draft.control = .number
        #expect(draft.initial.text == "1,")
        draft.initial.text = "0"
        let changed = try draft.checkedField()
        #expect(changed.id == original.id)
        #expect(try changed.initial == .number(FormNumber("0")))
        #expect(original.initial == .choice(option.id))
    }

    @Test func precisionSignBoundsAndInvisibleLabelsRequireCorrection() throws {
        var draft = FormFieldDraft(field: FormField(label: "X", kind: .number(.init(precision: 0))), locale: ru)
        draft.fractional = true
        for malformed in ["", "-1", "2.5", "0", String(Int.max) + "0"] {
            draft.digits = malformed
            #expect(draft.issue == .digits)
        }
        draft.digits = "2"
        draft.unit = "\u{FEFF}"
        #expect(draft.issue == .unit)
        draft.unit = "g"
        draft.minimum = "-2"
        #expect(draft.issue == .lowerBound)
        draft.signed = true
        draft.maximum = "0,000"
        #expect(draft.issue == .upperBound)
        draft.maximum = "-3"
        #expect(draft.issue == .inverted)
        draft.maximum = "+1.0"
        draft.initial.text = "5"
        #expect(draft.issue == .range)
        draft.initial.text = "-0,00"
        #expect(draft.issue == nil)
        draft.label = "\u{200D}"
        #expect(draft.issue == .title)
        draft.label = "X"
        draft.control = .choice
        draft.choices = [FormChoice(label: "A"), FormChoice(label: "A\u{200D}")]
        #expect(draft.issue == .choices)
        draft.choices[1].label = "B"
        #expect(draft.issue == nil)
    }
}
