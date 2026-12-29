import Foundation
import Testing
@testable import Worktact

struct FormSchemaTests {
    @Test func malformedGMTOffsetsCannotBeNormalizedIntoAnotherTimeZone() throws {
        let field = FormField(label: "Instant", kind: .dateTime)
        for zone in [
            "GMT+00:99", "GMT-00:60", "GMT+0160", "GMT-0061", "GMT+18:01", "GMT+19:00", "GMT+24",
            "GMT+1:9", "GMT+0:0:0", "GMT+00000", "GMT+\u{200D}01", "UTC+00:99", "UTC-0061"
        ] {
            #expect(throws: FormProblem.invalidAnswer(field.id)) {
                try field.validate(.dateTime(unixSeconds: 0, zone: zone))
            }
        }
        for zone in ["UTC", "GMT", "GMT+0139", "GMT-03:30", "Asia/Kolkata", "America/New_York"] {
            try field.validate(.dateTime(unixSeconds: 0, zone: zone))
        }
    }

    @Test func invisibleScalarsCannotStandInForLabelsUnitsOrRequiredText() throws {
        let invisible = [
            "\u{200D}", "\u{FEFF}", "\u{2060}", "\u{202E}", "\u{0001}",
            "\u{00AD}", "\u{2800}", "\u{FE0F}", "\u{0301}", " \u{200D}\u{FEFF}\u{00A0}"
        ]
        let visible = FormField(label: "X", kind: .line)
        for hidden in invisible {
            #expect(throws: FormProblem.invalidTemplate) {
                try FormDraft(title: hidden, fields: [visible]).validate()
            }
            let badFields = [
                FormField(label: hidden, kind: .line),
                FormField(label: "X", kind: .choice([.init(label: hidden)])),
                FormField(label: "X", kind: .number(.init(precision: 1, unit: hidden)))
            ]
            for bad in badFields {
                #expect(throws: FormProblem.invalidField(bad.id)) {
                    try FormDraft(title: "A", fields: [bad]).validate()
                }
            }
            for kind in [FormField.Kind.line, .paragraph] {
                var field = FormField(label: "X", kind: kind, required: true)
                let draft = FormDraft(title: "A", fields: [field])
                let answer = FormAnswer(fieldID: field.id, value: .text(hidden))
                #expect(throws: FormProblem.required(field.id)) { try draft.validatedAnswers([answer]) }
                field.initial = answer.value
                #expect(throws: FormProblem.required(field.id)) {
                    try FormDraft(title: "A", fields: [field]).validate()
                }
            }
        }
    }

    @Test func choiceComparisonIgnoresInvisibleEdgesAndKeepsInternalEmojiJoiners() throws {
        for edge in ["\u{200D}", "\u{FEFF}", "\u{2060}", "\u{202E}", "\u{0001}", " \u{200B} "] {
            for alternate in ["X" + edge, edge + "X", edge + "X" + edge] {
                let kind = FormField.Kind.choice([.init(label: "X"), .init(label: alternate)])
                let field = FormField(label: "Choice", kind: kind)
                #expect(throws: FormProblem.invalidField(field.id)) {
                    try FormDraft(title: "A", fields: [field]).validate()
                }
            }
        }
        let joined = "👩\u{200D}🔬"
        let options = [joined, "👩🔬", "e", "e\u{0301}"].map { FormChoice(label: $0) }
        let fields = [
            FormField(label: joined, kind: .choice(options), initial: .choice(options[0].id)),
            FormField(label: "Reading", kind: .number(.init(precision: 1, unit: "µg"))),
            FormField(label: "Text", kind: .line, required: true, initial: .text(joined))
        ]
        let draft = FormDraft(title: joined, fields: fields)
        let template = try FormTemplate(profileID: UUID(), schema: draft)
        let entry = try template.makeEntry(draft.defaults, basedOn: template.current.id)
        #expect(entry.answers.last?.value == .text(joined))
        #expect(entry.version.schema == draft)
    }

    @Test func repeatedFieldNamesRemainDistinctForInputAndClearWithoutRenamingAnswers() throws {
        let first = FormField(label: "Reading", kind: .line, initial: .text("Sample"))
        let second = FormField(label: "Reading", kind: .line, initial: .text("Example"))
        let number = FormField(label: "1. Reading", kind: .number(.init(precision: 1, unit: "kg")))
        var schema = FormDraft(title: "Form", fields: [first, second, number])
        let template = try FormTemplate(profileID: UUID(), schema: schema)
        for language in ["ru_RU", "en_US"] {
            let locale = Locale(identifier: language)
            let input = FormInputDraft(.new(template.current), locale: locale)
            #expect(input.responseTitles[first.id] == "1. Reading")
            #expect(input.responseTitles[second.id] == "2. Reading")
            #expect(input.responseTitles[number.id] == "3. 1. Reading")
            #expect(!input.modified && input.schema == schema)
            #expect(try input.checkedAnswers() == schema.defaults)
            var reverse = schema
            reverse.fields.reverse()
            let preview = FormInputDraft(preview: reverse, locale: locale)
            #expect(preview.responseTitles[first.id] == "3. Reading")
            #expect(preview.responseTitles[number.id] == "1. 1. Reading")
            #expect(try preview.checkedAnswers() == reverse.defaults)
            for text in ["reading", "\u{200B}Reading ", "Ｒｅａｄｉｎｇ"] {
                let copy = FormField(label: text, kind: .line)
                let near = FormDraft(title: "A", fields: [first, copy])
                #expect(near.responseTitles(locale: locale)[first.id] == "1. Reading")
            }
        }
        schema.fields.remove(at: 1)
        #expect(schema.responseTitles(locale: Locale(identifier: "ru_RU"))[first.id] == "Reading")
        #expect(template.current.schema.fields.map(\.label) == ["Reading", "Reading", "1. Reading"])
    }

    @Test func defaultsCoverEveryFieldAndPreserveChoiceAndPhotoIDs() throws {
        let option = FormChoice(label: "B")
        let photoID = UUID()
        let fields = [
            FormField(label: "Title", kind: .line, initial: .text("123")),
            FormField(label: "Notes", kind: .paragraph, initial: .text("a\nb")),
            FormField(label: "Count", kind: .number(.init(precision: 0)), initial: .number(try FormNumber("0"))),
            FormField(label: "Ready", kind: .flag, required: true, initial: .flag(false)),
            FormField(label: "Option", kind: .choice([.init(label: "A"), option]), initial: .choice(option.id)),
            FormField(label: "Day", kind: .date, initial: .date(year: 2000, month: 2, day: 29)),
            FormField(label: "Time", kind: .time, initial: .time(hour: 0, minute: 1, second: 2)),
            FormField(label: "Instant", kind: .dateTime, initial: .dateTime(unixSeconds: 0, zone: "UTC")),
            FormField(label: "Image", kind: .photo, initial: .photo(photoID))
        ]
        let draft = FormDraft(title: "Demo", fields: fields)
        let preview = try draft.validatedAnswers(draft.defaults.reversed())
        #expect(preview == draft.defaults)
        let template = try FormTemplate(profileID: UUID(), schema: draft)
        let entry = try template.makeEntry(preview, basedOn: template.current.id)
        let encoded = try JSONEncoder().encode(entry)
        let loaded = try JSONDecoder().decode(FormEntry.self, from: encoded)
        #expect(loaded == entry)
        let table = try FormTable(versions: [loaded.version])
        let cells = try table.cells(for: loaded, locale: Locale(identifier: "en_US"))
        #expect(cells == [
            "123", "a\nb", "0", "false", "B [\(option.id.uuidString)]",
            "2000-02-29", "00:01:02", "1970-01-01T00:00:00Z [UTC]", photoID.uuidString
        ])
        let copy = try template.duplicate(titled: "Other")
        #expect(copy.current.profileID == template.current.profileID)
        #expect(copy.id != template.id)
        let newFields = copy.current.schema.fields
        #expect(Set(fields.map(\.id)).isDisjoint(with: newFields.map(\.id)))
        guard case .choice(let options) = newFields[4].kind else { Issue.record("Missing options"); return }
        #expect(options[1].id != option.id)
        #expect(newFields[4].initial == .choice(options[1].id))
    }

    @Test func validationRejectsConflictingSchemaAndInvalidDefaults() throws {
        let field = FormField(label: "Title", kind: .line)
        let option = FormChoice(label: "A")
        let duplicate = FormChoice(id: option.id, label: "B")
        #expect(throws: FormProblem.invalidTemplate) { try FormDraft(title: " ", fields: [field]).validate() }
        #expect(throws: FormProblem.invalidTemplate) { try FormDraft(title: "A", fields: []).validate() }
        #expect(throws: FormProblem.duplicateField(field.id)) {
            try FormDraft(title: "A", fields: [field, field]).validate()
        }
        let badFields = [
            FormField(label: " ", kind: .line),
            FormField(label: "x", kind: .line, hint: "\u{0}"),
            FormField(label: "x", kind: .number(.init(precision: -1))),
            FormField(label: "x", kind: .number(.init(
                precision: 2, minimum: try FormNumber("2"), maximum: try FormNumber("1")
            ))),
            FormField(label: "x", kind: .choice([])),
            FormField(label: "x", kind: .choice([option, duplicate])),
            FormField(label: "x", kind: .choice([option, .init(label: " A ")])),
            FormField(label: "x", kind: .choice([.init(label: "")]))
        ]
        for bad in badFields {
            #expect(throws: FormProblem.invalidField(bad.id)) {
                try FormTemplate(profileID: UUID(), schema: FormDraft(title: "A", fields: [bad]))
            }
        }
        let invalid: [(FormField.Kind, FormValue)] = [
            (.line, .text("a\nb")), (.paragraph, .text("\u{0}")),
            (.flag, .text("true")), (.photo, .choice(UUID())), (.choice([option]), .choice(UUID())),
            (.number(.init(precision: 1)), .number(try FormNumber("0.10"))),
            (.date, .date(year: 1900, month: 2, day: 29)), (.date, .date(year: 2026, month: 4, day: 31)),
            (.date, .date(year: 2026, month: Int.min, day: 1)), (.date, .date(year: Int.max, month: 2, day: 1)),
            (.time, .time(hour: 24, minute: 0, second: 0)), (.time, .time(hour: 23, minute: 60, second: 0)),
            (.time, .time(hour: 23, minute: 59, second: 60)), (.dateTime, .dateTime(unixSeconds: 0, zone: "Bad/Zone")),
            (.dateTime, .dateTime(unixSeconds: .max, zone: "UTC"))
        ]
        for (kind, value) in invalid {
            let bad = FormField(label: "Field", kind: kind, initial: value)
            #expect(throws: FormProblem.invalidAnswer(bad.id)) {
                try FormDraft(title: "A", fields: [bad]).validate()
            }
        }
    }

    @Test func requiredAndDuplicateValuesCannotBeSilentlyFilledOrDropped() throws {
        let field = FormField(label: "Title", kind: .line, required: true, initial: .text("Sample"))
        let optional = FormField(label: "Title", kind: .line)
        let draft = FormDraft(title: "A", fields: [field, optional])
        let defaults = draft.defaults
        #expect(throws: FormProblem.required(field.id)) { try draft.validatedAnswers([]) }
        #expect(throws: FormProblem.required(field.id)) {
            try draft.validatedAnswers([FormAnswer(fieldID: field.id, value: .text("  "))])
        }
        #expect(throws: FormProblem.duplicateAnswer(field.id)) { try draft.validatedAnswers(defaults + defaults) }
        let unknown = UUID()
        #expect(throws: FormProblem.unknownField(unknown)) {
            try draft.validatedAnswers(defaults + [FormAnswer(fieldID: unknown, value: .flag(false))])
        }
        let template = try FormTemplate(profileID: UUID(), schema: draft)
        let entry = try template.makeEntry(defaults, basedOn: template.current.id)
        #expect(throws: FormProblem.required(field.id)) { try entry.editing(field.id, to: nil) }
        #expect(throws: FormProblem.unknownField(unknown)) { try entry.editing(unknown, to: nil) }
        let changed = try entry.editing(optional.id, to: .text(""))
        #expect(changed.answers.count == 2)
        #expect(try changed.editing(optional.id, to: nil) == entry)
    }

    @Test func noFixedFieldCountOrPositionalBinding() throws {
        let fields = (1...1_024).map { _ in FormField(label: "X", kind: .flag, required: true) }
        let draft = FormDraft(title: "A", fields: fields)
        let answers = fields.enumerated().map { index, field in
            FormAnswer(fieldID: field.id, value: .flag(index.isMultiple(of: 2)))
        }
        let ordered = try draft.validatedAnswers(answers.reversed())
        #expect(ordered == answers)
    }

    @Test func dateTimeCellsKeepAbsoluteSecondsAcrossRepeatedWallTimes() throws {
        let field = FormField(label: "Instant", kind: .dateTime)
        let template = try FormTemplate(profileID: UUID(), schema: FormDraft(title: "A", fields: [field]))
        let table = try FormTable(versions: [template.current])
        let zone = "America/New_York"
        let examples: [(Int64, String)] = [
            (-62_135_596_800, "0001-01-01T00:00:00Z"), (253_402_300_799, "9999-12-31T23:59:59Z"),
            (-62_035_891_200, "0004-02-29T00:00:00Z"), (-59_006_361_600, "0100-03-01T00:00:00Z"),
            (-49_539_340_800, "0400-02-29T00:00:00Z"), (-12_219_724_800, "1582-10-10T00:00:00Z"),
            (-1, "1969-12-31T23:59:59Z"), (951_782_400, "2000-02-29T00:00:00Z"),
            (4_107_542_400, "2100-03-01T00:00:00Z"),
            (1_730_611_800, "2024-11-03T05:30:00Z"), (1_730_615_400, "2024-11-03T06:30:00Z")
        ]
        for (seconds, iso) in examples {
            let answer = FormAnswer(fieldID: field.id, value: .dateTime(unixSeconds: seconds, zone: zone))
            let entry = try template.makeEntry([answer], basedOn: template.current.id)
            let row = try table.cells(for: entry, locale: Locale(identifier: "en_US"))
            #expect(row == ["\(iso) [\(zone)]"])
        }
    }
}
