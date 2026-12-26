import Foundation
import Testing
@testable import Worktact

struct FormInputDraftTests {
    private let ru = Locale(identifier: "ru_RU")

    @Test func previewAndEntryValidateTheSameSyntheticInspection() throws {
        let fields = [
            FormField(label: "Ручей", kind: .line, required: true),
            FormField(label: "Пачки", kind: .number(.init(precision: 0))),
            FormField(label: "SD", kind: .number(.init(precision: 2))),
            FormField(label: "MW, г", kind: .number(.init(precision: 2, signed: true, unit: "г"))),
            FormField(label: "EFF, %", kind: .number(.init(precision: 1, unit: "%")))
        ]
        let schema = FormDraft(title: "Почасовой контроль", fields: fields)
        let template = try FormTemplate(profileID: UUID(), schema: schema)
        var preview = FormInputDraft(preview: schema, locale: ru)
        var entry = FormInputDraft(.new(template.current), locale: ru)
        #expect(entry.issues == [fields[0].id: .missing])
        #expect(!preview.modified)
        for (field, raw) in zip(fields, ["A01", "10500", "1,20", "+0.10", "99.0"]) {
            preview[field.id].text = raw
            entry[field.id].text = raw
        }
        #expect(preview == entry)
        #expect(entry.modified)
        #expect(entry.issues.isEmpty)
        let saved = try template.makeEntry(entry.checkedAnswers(), basedOn: template.current.id)
        let loaded = FormInputDraft(.editing(saved), locale: ru)
        #expect(loaded[fields[2].id].text == "1,20")
        #expect(loaded[fields[3].id].text == "+0,10")
        #expect(try loaded.checkedAnswers() == preview.checkedAnswers())
    }

    @Test func partialInputSurvivesValidationAndZeroIsNotMissing() throws {
        let rule = try FormNumberRule(
            precision: 2, signed: true, minimum: FormNumber("-1.0"), maximum: FormNumber("1")
        )
        let field = FormField(label: "X", kind: .number(rule), required: true)
        let schema = FormDraft(title: "A", fields: [field])
        var draft = FormInputDraft(preview: schema, locale: ru)
        let cases: [(String, FormInputIssue)] = [
            ("", .missing), (" ", .missing), ("-", .syntax), ("+", .syntax),
            ("1,", .syntax), ("1.000", .precision), ("-1.01", .range)
        ]
        for (text, expected) in cases {
            draft[field.id].text = text
            #expect(throws: expected) { try draft.checkedAnswers() }
            #expect(draft[field.id].text == text)
            #expect(draft.issues[field.id] == expected)
        }
        draft[field.id].text = "-0,00"
        #expect(draft.issues.isEmpty)
        #expect(try draft.checkedAnswers().first?.value == .number(FormNumber("-0.00")))
        draft[field.id] = .missing
        #expect(!draft.modified)
        #expect(draft.issues == [field.id: .missing])
    }

    @Test func archivedEntryKeepsMissingOptionalValuesAndAnIndependentSnapshot() throws {
        let fields = [
            FormField(label: "A", kind: .line, initial: .text("Default")),
            FormField(label: "B", kind: .flag, required: true, initial: .flag(true)),
            FormField(label: "C", kind: .paragraph)
        ]
        var schema = FormDraft(title: "First", fields: fields)
        var template = try FormTemplate(profileID: UUID(), schema: schema)
        let prior = try template.makeEntry([
            FormAnswer(fieldID: fields[1].id, value: .flag(false)),
            FormAnswer(fieldID: fields[2].id, value: .text(""))
        ], basedOn: template.current.id)
        let source = FormEntrySource.editing(prior)
        var draft = FormInputDraft(source, locale: ru)
        schema.fields.removeLast()
        schema.fields.reverse()
        schema.fields[0].label = "New"
        try template.publish(schema, basedOn: template.current.id)
        template.setArchived(true)
        #expect(draft.schema == prior.version.schema)
        #expect(draft.schema != template.current.schema)
        #expect(source.version != template.current)
        #expect(try draft.checkedAnswers() == prior.answers)
        #expect(draft[fields[0].id] == .missing)
        #expect(draft[fields[1].id].selection == .flag(false))
        #expect(draft[fields[2].id] == .raw(""))
        draft[fields[2].id].text = "Updated\ntext"
        let edited = try draft.checkedAnswers()
        #expect(edited.last?.value == .text("Updated\ntext"))
        #expect(prior.answers.last?.value == .text(""))
        draft[fields[2].id].text = ""
        #expect(!draft.modified)
    }

    @Test func emptyChoiceAndPhotoAreExplicitAndConfinedToTheirFields() throws {
        let option = FormChoice(label: "One")
        let choice = FormField(label: "X", kind: .choice([option]), required: true)
        let image = FormField(label: "Y", kind: .photo, required: true)
        let schema = FormDraft(title: "A", fields: [choice, image])
        var draft = FormInputDraft(preview: schema, locale: ru)
        let sample = UUID()
        draft[image.id].selection = .photo(sample)
        draft[choice.id].selection = .choice(UUID())
        #expect(draft.issues == [choice.id: .mismatch])
        draft[choice.id].selection = .choice(option.id)
        #expect(draft.issues.isEmpty)
        #expect(try draft.checkedAnswers().map(\.value) == [.choice(option.id), .photo(sample)])
        draft[image.id].selection = nil
        #expect(draft.issues == [image.id: .missing])
        #expect(draft[choice.id].selection == .choice(option.id))
    }

    @Test func longFormLastEditLeavesEarlierInputInPlace() throws {
        let fields = (0..<1_024).map { _ in FormField(label: "X", kind: .line, required: true) }
        let schema = FormDraft(title: "A", fields: fields)
        var draft = FormInputDraft(preview: schema, locale: ru)
        for (index, field) in fields.enumerated() { draft[field.id].text = String(index) }
        #expect(draft.issues.isEmpty)
        let last = try #require(fields.last)
        draft[last.id] = .missing
        #expect(draft.issues == [last.id: .missing])
        draft[last.id].text = "updated"
        let answers = try draft.checkedAnswers()
        #expect(answers.count == 1_024)
        #expect(answers.first?.value == .text("0"))
        #expect(answers.last?.value == .text("updated"))
    }
}
