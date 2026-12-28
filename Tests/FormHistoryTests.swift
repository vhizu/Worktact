import Foundation
import Testing
@testable import Worktact

struct FormHistoryTests {
    @Test func replaceManyFieldsAtomicallyPreservingSchemaAndIdentity() throws {
        let fields = (0..<800).map { FormField(label: "Field \($0)", kind: .line, required: $0 == 0) }
        let template = try FormTemplate(profileID: UUID(), schema: FormDraft(title: "Batch", fields: fields))
        let original = fields.map { FormAnswer(fieldID: $0.id, value: .text("A")) }
        let saved = try template.makeEntry(original, basedOn: template.current.id)
        let answers = fields.dropLast().map { FormAnswer(fieldID: $0.id, value: .text("B")) }
        let edited = try saved.replacingAnswers(answers.reversed())
        #expect(edited.id == saved.id && edited.version == saved.version)
        #expect(edited.answers == answers)
        #expect(throws: FormProblem.self) { try saved.replacingAnswers(Array(answers.dropFirst())) }
        #expect(throws: FormProblem.self) { try saved.replacingAnswers(answers + answers.prefix(1)) }
        #expect(saved.answers == original)
    }

    @Test func archiveBoundaryRejectsRepeatedAnswerPropertiesAndExtraData() throws {
        let value = FormValue.text("a:,[]\\\"{}🙂")
        let stored = try JSONEncoder().encode(value)
        #expect(try ArchiveJSON.decode(FormValue.self, from: stored) == value)
        for raw in [
            #"{"text":{"_0":"A","_0":"B"}}"#,
            #"{"text":{"_0":"A","\u005f0":"B"}}"#,
            #"{"text":{"_0":"A","other":"B"}}"#,
            #"{"text":{"_0":"A"},"unknown":[]}"#
        ] {
            #expect(throws: StoreFailure.damaged) { try ArchiveJSON.decode(FormValue.self, from: Data(raw.utf8)) }
        }
        let repeated = Data(#"["schedule","schedule"]"#.utf8)
        #expect(throws: StoreFailure.damaged) { try ArchiveJSON.decode(Set<Module>.self, from: repeated) }
    }

    @Test func syntheticHourlyInspectionSurvivesRenameReorderAndRestart() throws {
        let fields = [
            FormField(label: "Ручей", kind: .line, required: true),
            FormField(label: "Пачки", kind: .number(.init(precision: 0))),
            FormField(label: "SD", kind: .number(.init(precision: 2))),
            FormField(label: "MW, г", kind: .number(.init(precision: 2, signed: true, unit: "г"))),
            FormField(label: "EFF, %", kind: .number(.init(precision: 1, unit: "%")))
        ]
        var schema = FormDraft(title: "Почасовой контроль", fields: fields)
        var template = try FormTemplate(profileID: UUID(), schema: schema)
        let first = template.current
        let values: [FormValue] = try [
            .text("A01"), .number(FormNumber("10500")), .number(FormNumber("1,20")),
            .number(FormNumber("+0.10")), .number(FormNumber("99.0"))
        ]
        let input = zip(fields, values).map { FormAnswer(fieldID: $0.id, value: $1) }
        let saved = try template.makeEntry(input, basedOn: first.id)
        let bytes = try JSONEncoder().encode(saved)
        schema.fields[2].label = "SD2"
        schema.fields.swapAt(0, 2)
        try template.publish(schema, basedOn: first.id)
        let second = template.current
        #expect(second.number == 2)
        #expect(second.id != first.id)
        #expect(second.schema.fields[0].id == first.schema.fields[2].id)
        let restored = try JSONDecoder().decode(FormEntry.self, from: bytes)
        #expect(restored == saved)
        #expect(restored.version.schema.fields[2].label == "SD")
        let revised = try restored.editing(fields[3].id, to: .number(FormNumber("-0,10")))
        #expect(revised.id == restored.id)
        #expect(revised.version == first)
        let moved = try revised.migrating(to: template, confirmedVersion: second.id)
        #expect(moved.id == restored.id)
        #expect(moved.version == second)
        #expect(moved.answers.map(\.fieldID) == second.schema.fields.map(\.id))
        let table = try FormTable(versions: [first, second, first])
        #expect(table.columns.count == 10)
        #expect(table.columns[2].fieldID == table.columns[5].fieldID)
        #expect(table.columns[2].versionID != table.columns[5].versionID)
        #expect(table.columns[2].heading.contains("SD "))
        #expect(table.columns[5].heading.contains("SD2 "))
        #expect(table.columns[8].heading.contains("(г)"))
        let en = Locale(identifier: "en_US")
        let ru = Locale(identifier: "ru_RU")
        let before = try table.cells(for: restored, locale: en)
        let after = try table.cells(for: moved, locale: ru)
        #expect(before == ["A01", "10500", "1.20", "+0.10", "99.0", nil, nil, nil, nil, nil])
        #expect(after == [nil, nil, nil, nil, nil, "1,20", "10500", "A01", "-0,10", "99,0"])
    }

    @Test func archivePreventsCreationButKeepsOldEntriesEditable() throws {
        let field = FormField(label: "A", kind: .line)
        let schema = FormDraft(title: "A", fields: [field])
        var template = try FormTemplate(profileID: UUID(), schema: schema)
        let snapshot = template.current
        let entry = try template.makeEntry([], basedOn: snapshot.id)
        try template.publish(schema, basedOn: snapshot.id)
        #expect(template.current == snapshot)
        template.setArchived(true)
        let bytes = try JSONEncoder().encode(template)
        var loaded = try JSONDecoder().decode(FormTemplate.self, from: bytes)
        #expect(loaded == template)
        #expect(throws: FormProblem.archived) { try loaded.makeEntry([], basedOn: snapshot.id) }
        #expect(throws: FormProblem.archived) { try loaded.publish(schema, basedOn: snapshot.id) }
        #expect(try entry.editing(field.id, to: .text("B")).version == snapshot)
        loaded.setArchived(false)
        #expect(try loaded.makeEntry([], basedOn: snapshot.id).version == snapshot)
        var change = schema
        change.title = "B"
        try loaded.publish(change, basedOn: snapshot.id)
        let published = loaded
        #expect(throws: FormProblem.staleVersion) { try loaded.makeEntry([], basedOn: snapshot.id) }
        #expect(throws: FormProblem.staleVersion) { try loaded.publish(schema, basedOn: snapshot.id) }
        change.fields = []
        #expect(throws: FormProblem.invalidTemplate) { try loaded.publish(change, basedOn: published.current.id) }
        #expect(loaded == published)
    }

    @Test func migrationRequiresConsentAndCompatibleValues() throws {
        let field = FormField(label: "A", kind: .number(.init(precision: 2, signed: true, unit: "m")))
        let schema = FormDraft(title: "A", fields: [field])
        let template = try FormTemplate(profileID: UUID(), schema: schema)
        let answer = FormAnswer(fieldID: field.id, value: .number(try FormNumber("-0.01")))
        let entry = try template.makeEntry([answer], basedOn: template.current.id)
        let variants = [
            FormField(label: "A", kind: field.kind),
            FormField(id: field.id, label: "A", kind: .line),
            FormField(id: field.id, label: "A", kind: .number(.init(precision: 2, signed: true, unit: "km")))
        ]
        for variant in variants {
            var revised = template
            try revised.publish(FormDraft(title: "A", fields: [variant]), basedOn: template.current.id)
            #expect(throws: FormProblem.incompatibleField(field.id)) {
                try entry.migrating(to: revised, confirmedVersion: revised.current.id)
            }
            #expect(throws: FormProblem.staleVersion) {
                try entry.migrating(to: revised, confirmedVersion: template.current.id)
            }
        }
        let extra = FormField(label: "B", kind: .flag, required: true, initial: .flag(true))
        var expanded = template
        try expanded.publish(FormDraft(title: "A", fields: [field, extra]), basedOn: template.current.id)
        #expect(throws: FormProblem.required(extra.id)) {
            try entry.migrating(to: expanded, confirmedVersion: expanded.current.id)
        }
        let addition = FormAnswer(fieldID: extra.id, value: .flag(false))
        let transferred = try entry.migrating(
            to: expanded, confirmedVersion: expanded.current.id, additions: [addition]
        )
        #expect(transferred.answers == [answer, addition])
        #expect(throws: FormProblem.duplicateAnswer(field.id)) {
            try entry.migrating(to: expanded, confirmedVersion: expanded.current.id, additions: [answer, addition])
        }
        var narrowed = schema
        narrowed.fields[0].kind = .number(.init(precision: 1, signed: true, unit: "m"))
        var restricted = template
        try restricted.publish(narrowed, basedOn: template.current.id)
        #expect(throws: FormProblem.invalidAnswer(field.id)) {
            try entry.migrating(to: restricted, confirmedVersion: restricted.current.id)
        }
        var foreign = try FormTemplate(profileID: UUID(), schema: schema)
        try foreign.publish(narrowed, basedOn: foreign.current.id)
        #expect(throws: FormProblem.staleVersion) {
            try entry.migrating(to: foreign, confirmedVersion: foreign.current.id)
        }
        #expect(entry.answers == [answer])
    }

    @Test func deletedOptionsAndAmbiguousColumnNamesNeverRebindOldValues() throws {
        let option = FormChoice(label: "Old")
        let first = FormField(label: "Same", kind: .choice([option]))
        let second = FormField(label: "Same", kind: .line)
        var schema = FormDraft(title: "A", fields: [first, second])
        var template = try FormTemplate(profileID: UUID(), schema: schema)
        let entry = try template.makeEntry([
            FormAnswer(fieldID: second.id, value: .text("=1+2")),
            FormAnswer(fieldID: first.id, value: .choice(option.id))
        ], basedOn: template.current.id)
        schema.fields[0].kind = .choice([.init(label: "Old")])
        try template.publish(schema, basedOn: template.current.id)
        #expect(throws: FormProblem.invalidAnswer(first.id)) {
            try entry.migrating(to: template, confirmedVersion: template.current.id)
        }
        let table = try FormTable(versions: [entry.version, template.current])
        #expect(Set(table.columns.map(\.heading)).count == 4)
        let row = try table.cells(for: entry, locale: Locale(identifier: "en_US"))
        #expect(row == ["Old [\(option.id.uuidString)]", "=1+2", nil, nil])
        schema.fields.remove(at: 0)
        try template.publish(schema, basedOn: template.current.id)
        #expect(throws: FormProblem.incompatibleField(first.id)) {
            try entry.migrating(to: template, confirmedVersion: template.current.id)
        }
        let edited = try entry.editing(second.id, to: .text("Updated"))
        #expect(edited.answers.first?.value == .choice(option.id))
    }

    @Test func conflictingOrUnlistedSnapshotsAbortTheExport() throws {
        var draft = FormDraft(title: "A", fields: [FormField(label: "X", kind: .line)])
        var one = try FormTemplate(profileID: UUID(), schema: draft)
        var two = one
        let entry = try one.makeEntry([], basedOn: one.current.id)
        draft.title = "B"
        try one.publish(draft, basedOn: one.current.id)
        draft.title = "C"
        try two.publish(draft, basedOn: two.current.id)
        #expect(throws: FormProblem.conflictingVersion) { try FormTable(versions: [one.current, two.current]) }
        let table = try FormTable(versions: [one.current])
        #expect(throws: FormProblem.conflictingVersion) {
            try table.cells(for: entry, locale: Locale(identifier: "en_US"))
        }
        let forged = try altered(one.current) { version in
            version["schema"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(draft))
        }
        let alias = try JSONDecoder().decode(FormVersion.self, from: forged)
        #expect(throws: FormProblem.conflictingVersion) { try FormTable(versions: [one.current, alias]) }
    }

    @Test func decodingRevalidatesVersionsAndAllAnswers() throws {
        let field = FormField(label: "Flag", kind: .flag, required: true, initial: .flag(false))
        let schema = FormDraft(title: "A", fields: [field])
        let template = try FormTemplate(profileID: UUID(), schema: schema)
        let entry = try template.makeEntry(schema.defaults, basedOn: template.current.id)
        let duplicate = try altered(entry) { object in
            object["answers"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry.answers + entry.answers))
        }
        #expect(throws: FormProblem.duplicateAnswer(field.id)) {
            try JSONDecoder().decode(FormEntry.self, from: duplicate)
        }
        let cleared = try altered(entry) { $0["answers"] = [] }
        #expect(throws: FormProblem.required(field.id)) { try JSONDecoder().decode(FormEntry.self, from: cleared) }
        let invalid = try altered(template.current) { $0["number"] = 0 }
        #expect(throws: FormProblem.invalidTemplate) { try JSONDecoder().decode(FormVersion.self, from: invalid) }
        let bad = try altered(template.current) { version in
            let duplicated = FormDraft(title: "A", fields: [field, field])
            version["schema"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(duplicated))
        }
        #expect(throws: FormProblem.duplicateField(field.id)) { try JSONDecoder().decode(FormVersion.self, from: bad) }
    }

    private func altered<T: Encodable>(_ original: T, change: (inout [String: Any]) throws -> Void) throws -> Data {
        let bytes = try JSONEncoder().encode(original)
        let root = try JSONSerialization.jsonObject(with: bytes)
        var object = try #require(root as? [String: Any])
        try change(&object)
        return try JSONSerialization.data(withJSONObject: object)
    }
}
