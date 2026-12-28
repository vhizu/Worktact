import Foundation
import Testing
@testable import Worktact

struct WorkspacePresentationTests {
    private let owner = UUID()
    private let ru = Locale(identifier: "ru_RU")
    private let en = Locale(identifier: "en_US")
    private let commands = Set(["Все шаблоны", "Не указано", "Недоступно", "All templates", "Not set", "Unavailable"]
        .map(WorkspaceTemplateTitles.normalized))

    private func form(_ name: String) throws -> FormTemplate {
        try FormTemplate(profileID: owner, schema: .init(title: name, fields: [.init(label: "A", kind: .line)]))
    }

    private func checklist(_ name: String) throws -> ChecklistTemplate {
        let item = ChecklistDraft.Item(id: UUID(), title: "Read", required: false)
        return try ChecklistTemplate(profile: owner, schema: ChecklistDraft(title: name, items: [item]))
    }

    private func snapshot(_ forms: [FormTemplate], _ lists: [ChecklistTemplate] = []) throws -> WorkspaceSnapshot {
        try WorkspaceSnapshot(profile: owner, profileName: "Example", zone: .gmt, generation: 1,
                              forms: forms, checklists: lists)
    }

    @Test func invisibleOptionalAnswerCannotHideTheNextVisibleJournalValue() throws {
        let blank = FormField(label: "Extra", kind: .line)
        let code = FormField(label: "Batch", kind: .paragraph)
        let weight = FormField(label: "Weight", kind: .number(.init(precision: 2, signed: true, unit: "kg")))
        let sheet = try FormTemplate(profileID: owner, schema: .init(title: "Load", fields: [blank, code, weight]))
        let answers: [FormAnswer] = try [
            .init(fieldID: blank.id, value: .text("\u{2800}\u{200b}")),
            .init(fieldID: code.id, value: .text("\r\n\n \u{200b}B17")),
            .init(fieldID: weight.id, value: .number(FormNumber("-0,25")))
        ]
        let entry = try sheet.makeEntry(answers, basedOn: sheet.current.id)
        let lines = WorkspaceFormPreview.lines(for: entry, locale: ru, yes: "Да", no: "Нет")
        #expect(lines.map(\.value) == ["B17", "-0,25 kg"])
        #expect(entry.answers == answers)
    }

    @Test func profileWideNamesIncludeDisabledTargetsAndSurviveReordering() throws {
        let first = try form("Meter")
        let second = try form("Meter")
        var archived = try form("  Ｍｅｔｅｒ  ")
        archived.setArchived(true)
        let list = try checklist("ME\u{200b}TER")
        var oldList = try checklist("Meter")
        oldList.setArchived(true)
        let page = try snapshot([first, archived, second], [list, oldList])
        let restored = try snapshot([second, first, archived], [oldList, list])
        let targets: [WorkspaceReminder.Destination] = [
            .form(first.id), .form(second.id), .form(archived.id), .checklist(list.id), .checklist(oldList.id)
        ]
        let labels = targets.compactMap { page.templateTitles.caption($0, reserving: commands) }
        #expect(labels.count == targets.count)
        #expect(Set(labels.map(WorkspaceTemplateTitles.normalized)).count == targets.count)
        #expect(labels.allSatisfy { $0.hasPrefix("#") })
        #expect(restored.templateTitles == page.templateTitles)
        #expect(!page.available(.form(archived.id)))
        #expect(!page.available(.checklist(oldList.id)))
        #expect(page.available(.form(second.id)))
        #expect(page.templateTitles.caption(.form(UUID()), reserving: commands) == nil)
        let only = try snapshot([first, archived])
        #expect(only.templateTitles.caption(.form(first.id), reserving: commands)?.hasPrefix("#") == true)
    }

    @Test func pickerActionsAndLiteralIDPrefixesCannotImpersonateAnotherChoice() throws {
        let first = try form("Meter")
        let second = try form("Meter")
        let initial = try snapshot([first, second]).templateTitles
        let generated = try #require(initial.caption(.form(first.id), reserving: commands))
        let names = ["Все \u{a0} шаблоны", "НЕ УКАЗАНО", "Недоступно", " All Templates ", "Not set", "Unavailable",
                     generated, "＃hidden", "Недоступно · Meter", "Unavailable · Meter"]
        let aliases = try names.map(form)
        let plain = try form("Balance")
        let index = try snapshot(aliases + [first, second, plain]).templateTitles
        for alias in aliases {
            let name = try #require(index.caption(.form(alias.id), reserving: commands))
            #expect(name.hasPrefix("#") && name.hasSuffix(alias.current.schema.title))
            #expect(name != generated)
        }
        #expect(index.caption(.form(plain.id), reserving: commands) == "Balance")
    }

    @Test func sharedUUIDPrefixesAndTemplateNamespacesStayDistinct() throws {
        func copy<T: Codable>(_ value: T, replacing key: UUID, with id: UUID) throws -> T {
            let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
            let changed = json.replacingOccurrences(of: key.uuidString, with: id.uuidString)
            return try JSONDecoder().decode(T.self, from: Data(changed.utf8))
        }
        let a = try #require(UUID(uuidString: "ABCDEF01-0000-4000-8000-000000000001"))
        let b = try #require(UUID(uuidString: "ABCDEF01-0000-4000-8000-000000010001"))
        let c = try #require(UUID(uuidString: "ABCDEF01-0000-4000-8000-000000000002"))
        let template = try form("Value")
        let first = try copy(template, replacing: template.id, with: a)
        let second = try copy(template, replacing: template.id, with: b)
        let third = try copy(template, replacing: template.id, with: c)
        let index = try snapshot([first, second, third]).templateTitles
        #expect(index.caption(.form(a), reserving: commands) == "#" + a.uuidString + " · Value")
        #expect(index.caption(.form(b), reserving: commands) == "#" + b.uuidString + " · Value")
        #expect(index.caption(.form(c), reserving: commands) == "#ABCDEF01…0002 · Value")
        let list = try checklist("Value")
        let sameID = try copy(list, replacing: list.id, with: a)
        let both = try snapshot([first], [sameID]).templateTitles
        let formTitle = try #require(both.caption(.form(a), reserving: commands))
        let listTitle = try #require(both.caption(.checklist(a), reserving: commands))
        #expect(formTitle != listTitle)
    }

    @Test func previousNamesNeverBorrowCurrentNamesOrCollideWithTheirNewOwner() throws {
        var renamed = try form("Old")
        let historical = renamed.current
        var schema = historical.schema
        schema.title = "New"
        try renamed.publish(schema, basedOn: historical.id)
        let replacement = try form("Old")
        let index = try snapshot([renamed, replacement]).templateTitles
        let title = try #require(index.caption(.form(renamed.id), saved: historical.schema.title, reserving: commands))
        #expect(title.hasPrefix("#") && title.hasSuffix(" · Old"))
        #expect(index.caption(.form(renamed.id), reserving: commands) == "New")
        #expect(index.caption(.form(replacement.id), reserving: commands) == "Old")
    }

    @Test func previewUsesOriginalLabelsUnitsOrderAndSpellingWithoutChangingSearchOrCSV() throws {
        let note = FormField(label: "Optional", kind: .paragraph)
        let photo = FormField(label: "Image", kind: .photo)
        let weight = FormField(label: "Weight", kind: .number(.init(precision: 2, signed: true, unit: "kg")))
        let batch = FormField(label: "Batch", kind: .line)
        let extra = FormField(label: "Flag", kind: .flag)
        var schema = FormDraft(title: "Balance", fields: [note, photo, weight, batch, extra])
        var template = try FormTemplate(profileID: owner, schema: schema)
        let entry = try template.makeEntry([
            .init(fieldID: photo.id, value: .photo(UUID())),
            .init(fieldID: batch.id, value: .text("B17")),
            .init(fieldID: extra.id, value: .flag(false)),
            .init(fieldID: note.id, value: .text(" \n")),
            .init(fieldID: weight.id, value: .number(FormNumber("-0,25")))
        ], basedOn: template.current.id)
        schema.fields[2].label = "Mass"
        schema.fields[2].kind = .number(.init(precision: 2, signed: true, unit: "g"))
        try template.publish(schema, basedOn: entry.version.id)
        let lines = WorkspaceFormPreview.lines(for: entry, locale: ru, yes: "Да", no: "Нет")
        #expect(lines.map(\.label) == ["Weight", "Batch"])
        #expect(lines.map(\.value) == ["-0,25 kg", "B17"])
        let positive = try entry.editing(weight.id, to: .number(FormNumber("+0.50")))
        let english = WorkspaceFormPreview.lines(for: positive, locale: en, yes: "Yes", no: "No")
        #expect(english.first?.value == "+0.50 kg")
        #expect(try FormTable.searchValues(for: entry, locale: ru).contains("-0,25"))
        let table = try FormTable(versions: [entry.version])
        #expect(try table.cells(for: positive, locale: en)[2] == "+0.50")
    }

    @Test func previewIgnoresUnsetDefaultsAndResolvesChoiceLabelsAndFalseFlags() throws {
        let field = FormField(label: "Unset", kind: .line, initial: .text("Default"))
        let option = FormChoice(label: "Test")
        let choice = FormField(label: "Choice", kind: .choice([option]))
        let flag = FormField(label: "Flag", kind: .flag)
        let schema = FormDraft(title: "Test", fields: [field, choice, flag])
        let template = try FormTemplate(profileID: owner, schema: schema)
        let entry = try template.makeEntry([.init(fieldID: flag.id, value: .flag(false)),
                                            .init(fieldID: choice.id, value: .choice(option.id))],
                                           basedOn: template.current.id)
        let lines = WorkspaceFormPreview.lines(for: entry, locale: ru, yes: "Да", no: "Нет")
        #expect(lines.map(\.value) == ["Test", "Нет"])
        #expect(lines.map(\.id) == [choice.id, flag.id])
    }

    @Test func localWallValuesAndRecordedZoneRemainDistinctAcrossLocalesAndRollback() throws {
        let wall = FormValue.date(year: 2024, month: 3, day: 1)
        let time = FormValue.time(hour: 23, minute: 4, second: 5)
        let localDate = try #require(WorkspaceFormPreview.clock(wall, locale: ru))
        let englishDate = try #require(WorkspaceFormPreview.clock(wall, locale: en))
        #expect(localDate != englishDate && localDate.contains("2024") && englishDate.contains("2024"))
        #expect(WorkspaceFormPreview.clock(time, locale: ru)?.contains("23:04:05") == true)
        let value = FormValue.dateTime(unixSeconds: 1_704_067_200, zone: "Asia/Kathmandu")
        let local = try #require(WorkspaceFormPreview.clock(value, locale: ru))
        #expect(local.contains("5:45:00") && local.contains("Asia/Kathmandu") && local.contains("UTC+05:45"))
        let early = FormValue.dateTime(unixSeconds: 1_730_611_800, zone: "America/New_York")
        let late = FormValue.dateTime(unixSeconds: 1_730_615_400, zone: "America/New_York")
        #expect(WorkspaceFormPreview.clock(early, locale: en)?.contains("UTC−04:00") == true)
        #expect(WorkspaceFormPreview.clock(late, locale: en)?.contains("UTC−05:00") == true)
    }
}
