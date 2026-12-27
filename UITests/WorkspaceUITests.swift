import XCTest

/// The host supplies one isolated synthetic profile and the same database on relaunch.
final class TodayTransferUITests: XCTestCase {
    @MainActor
    func testTodayEntryAndExplicitTransferSurviveRestart() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-JournalScenario", "-TransferScenario", "-AppleLanguages", "(ru)",
                               "-AppleLocale", "ru_RU"]
        app.launch()
        XCTAssertTrue(app.buttons["shift.break.start"].firstMatch.waitForExistence(timeout: 25))
        let flow = WorkspaceJourney(app: app, test: self)
        try flow.enterFromToday()
        try openWorkspace(app, restarting: true)
        let oldID = try flow.transferSavedReading()
        try openWorkspace(app, restarting: true)
        flow.verifyTransferredReading(oldID)
    }
}

final class WorkspaceInventoryUITests: XCTestCase {
    @MainActor
    func testInventorySelectsTheSecondMatchingTitleAndSearchesItsCodeAfterRestart() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        try openWorkspace(app, restarting: false)
        let flow = WorkspaceJourney(app: app, test: self)
        flow.registerEquipment()
        try openWorkspace(app, restarting: true)
        flow.searchEquipment()
    }
}

final class WorkspaceArchiveUITests: XCTestCase {
    @MainActor
    func testWorkspaceArchiveKeepsItsOwnerAcrossRestartAndCannotEdit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-ArchiveScenario",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        XCTAssertTrue(app.tabBars.buttons["Работа"].waitForExistence(timeout: 25))
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20))
        app.launch()
        let flow = WorkspaceJourney(app: app, test: self)
        flow.openArchive()
    }
}

final class WorkspaceUITests: XCTestCase {
    @MainActor
    func testWorkspaceWorkflow() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let flow = WorkspaceJourney(app: app, test: self)
        try openWorkspace(app, restarting: false)
        let original = try scenario(app)
        try flow.buildAndPreview()
        flow.enterRecord(count: "0", code: "Q52", underTimer: true)
        flow.reviseTemplate()
        flow.enterRecord(count: "6", code: "808", underTimer: false)
        flow.completeChecklist()
        try openWorkspace(app, restarting: true)
        let reopened = try scenario(app)
        XCTAssertEqual(reopened, original)
        flow.checkHistory()
        flow.filterAndPrepareExport()
        flow.repeatChecklist()
    }

    @MainActor
    private func scenario(_ app: XCUIApplication) throws -> UUID {
        let arguments = app.launchArguments
        XCTAssertTrue(arguments.contains("-SyntheticUITest"))
        let flag = try XCTUnwrap(arguments.firstIndex(of: "-SyntheticScenario"))
        let value = try XCTUnwrap(arguments.dropFirst(flag + 1).first)
        return try XCTUnwrap(UUID(uuidString: value))
    }
}

@MainActor
private final class WorkspaceJourney {
    private let app: XCUIApplication
    private unowned let test: XCTestCase
    private var countID = ""
    private var codeID = ""

    init(app: XCUIApplication, test: XCTestCase) {
        self.app = app
        self.test = test
    }

    func registerEquipment() {
        tap(button("Объекты и категории"))
        for code in ["Q10", "Q20"] {
            tap(button("Добавить объект"))
            enter(input("workspace.item.title", label: "Название"), "Bench")
            let inventory = input("workspace.item.code", label: "Инвентарный код")
            enter(inventory, code)
            XCTAssertTrue(save.isEnabled)
            if code == "Q20" { capture("wsItemCode") }
            commitOuter()
        }
        for code in ["Q10", "Q20"] {
            tap(button("workspace.new"), towardTop: true)
            enter(input("workspace.record.title", label: "Заголовок"), "Inspection")
            tap(button("workspace.record.objectMode"))
            let mode = button("Из справочника")
            visible(mode)
            mode.tap()
            tap(button("workspace.record.object"))
            let selected = button("Bench · " + code)
            visible(selected)
            XCTAssertTrue(button("Bench · Q10").exists)
            XCTAssertTrue(button("Bench · Q20").exists)
            if code == "Q20" { capture("wsItemOptions") }
            selected.tap()
            let chosen = app.descendants(matching: .any).matching(identifier: "workspace.reference.code").firstMatch
            reveal(chosen, inspect: true)
            XCTAssertEqual(chosen.value as? String, code)
            if code == "Q20" { capture("wsItemIdentity") }
            commitOuter()
        }
    }

    func searchEquipment() {
        reveal(row("Q10"))
        reveal(row("Q20"), towardTop: true)
        tap(button("workspace.filters"), towardTop: true)
        enter(input("workspace.filter.text", label: "Поиск по журналу"), "q20")
        commitOuter()
        let linked = row("Q20")
        reveal(linked)
        XCTAssertEqual(rows.count, 1)
        XCTAssertTrue(linked.label.contains("Inspection"))
        XCTAssertFalse(row("Q10").exists)
        XCTAssertTrue(linked.label.contains("Bench · Q20"))
        XCTAssertFalse(linked.label.contains("Q10"))
        capture("wsItemResult")
    }

    func openArchive() {
        let more = app.tabBars.buttons["Ещё"].firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 25))
        visible(more)
        more.tap()
        tap(button("settings.profiles"))
        let owner = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Sample A")).firstMatch
        tap(owner)
        tap(button("profiles.archive.workspace"))
        let catalog = button("workspace.archive.catalog")
        XCTAssertTrue(catalog.waitForExistence(timeout: 15))
        XCTAssertFalse(button("workspace.new").exists)
        capture("wsArchive")
        tap(row("Archive sample"))
        let detail = app.staticTexts["Sample detail"].firstMatch
        XCTAssertTrue(detail.waitForExistence(timeout: 8))
        reveal(detail, inspect: true)
        XCTAssertFalse(save.exists)
        capture("wsArchivedEntry")
        let displayed = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value == %@", "Sample A", "Sample A"
        )).firstMatch
        reveal(displayed, inspect: true)
        XCTAssertFalse(app.staticTexts["Sample B"].firstMatch.exists)
    }

    func enterFromToday() throws {
        let shortcut = button("today.entry.template")
        reveal(shortcut, centered: true)
        capture("wsToday")
        tap(shortcut)
        tap(button("Balance"))
        XCTAssertTrue(button("forms.check").waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        let weight = app.textFields["Weight"].firstMatch
        let batch = app.textFields["Batch"].firstMatch
        enter(weight, "-0,259")
        enter(batch, "B17")
        // The extra digit must not be silently rounded, even when all
        // required fields have an answer.
        XCTAssertFalse(save.isEnabled)
        reveal(weight, towardTop: true, centered: true)
        weight.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
        weight.typeText(XCUIKeyboardKey.delete.rawValue)
        XCTAssertEqual(weight.value as? String, "-0,25")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let done = button("editor.keyboard.done")
        visible(done)
        XCTAssertTrue(weight.isHittable)
        XCTAssertLessThanOrEqual(weight.frame.maxY, min(done.frame.minY, keyboard.frame.minY))
        capture("wsSigned")
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        tap(save)
        let shift = button("workspace.record.shift")
        visible(shift)
        let selected = shift.label + " " + (shift.value as? String ?? "")
        XCTAssertFalse(selected.contains("Вне смены") || selected.contains("Исходная смена"))
        XCTAssertTrue(selected.contains(where: \.isNumber))
        commitOuter()
        let created = row("B17")
        reveal(created)
        XCTAssertTrue(created.label.contains("-0,25"))
        _ = try journalID(created)
    }

    private func journalID(_ row: XCUIElement) throws -> UUID {
        let prefix = "workspace.journal.row."
        XCTAssertTrue(row.identifier.hasPrefix(prefix))
        return try XCTUnwrap(UUID(uuidString: String(row.identifier.dropFirst(prefix.count))))
    }

    func transferSavedReading() throws -> UUID {
        let old = row("Weighing")
        reveal(old)
        XCTAssertTrue(old.label.contains("+0,50"))
        let id = try journalID(old)
        tap(old)
        tap(button("workspace.record.migrate"))
        let retained = app.staticTexts["+0,50 kg"].firstMatch
        reveal(retained, inspect: true)
        let consent = app.switches["workspace.transfer.confirm"].firstMatch
        reveal(consent, inspect: true)
        XCTAssertFalse(consent.isEnabled)
        XCTAssertFalse(save.isEnabled)
        let batch = app.textFields["Batch"].firstMatch
        reveal(batch, towardTop: true)
        enter(batch, "A03")
        XCTAssertFalse(save.isEnabled)
        toggle(consent)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        capture("wsTransfer")
        commitOuter()
        return id
    }

    func verifyTransferredReading(_ id: UUID) {
        let fresh = row("B17")
        reveal(fresh)
        XCTAssertTrue(fresh.label.contains("-0,25"))
        let transferred = row("A03")
        reveal(transferred)
        XCTAssertEqual(transferred.identifier, "workspace.journal.row." + id.uuidString)
        XCTAssertTrue(transferred.label.contains("+0,50") && transferred.label.contains("Balance"))
        XCTAssertFalse(row("Weighing").exists)
        XCTAssertEqual(rows.count, 2)
        capture("wsTransferred")
    }

    func buildAndPreview() throws {
        visible(button("workspace.new"))
        section("Шаблоны", towardTop: false)
        capture("wsTemplates")
        tap(button("workspace.template.create"))
        enter(input("forms.template.title", label: "Название шаблона"), "Meter")
        capture("wsTemplateName")
        addField("Code", number: false)
        addField("Count", number: true)
        let code = field("Code")
        let count = field("Count")
        reveal(code)
        codeID = try identity(code)
        reveal(count)
        capture("wsFields")
        countID = try identity(count)
        XCTAssertNotEqual(codeID, countID)
        XCTAssertLessThan(code.frame.minY, count.frame.minY)
        tap(button("forms.template.move." + countID))
        tap(button("Выше"))
        reveal(code)
        XCTAssertTrue(count.exists)
        XCTAssertLessThan(count.frame.minY, code.frame.minY)
        capture("wsStructure")

        tap(button("forms.template.preview"), towardTop: true)
        visible(button("forms.preview.close"))
        XCTAssertFalse(save.exists && save.isHittable)
        let trial = answer(countID, "Count")
        enter(trial, "997")
        reveal(trial)
        XCTAssertEqual(trial.value as? String, "997")
        capture("wsTrial")
        tap(button("forms.preview.close"))
        tap(button("Закрыть без записи"))
        XCTAssertTrue(button("forms.preview.close").waitForNonExistence(timeout: 8))
        commitOuter()
        reveal(button("workspace.template.fill"))
        section("Журнал")
        let empty = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "workspace.journal.empty", "Записей нет"
        )).firstMatch
        reveal(empty, inspect: true)
        XCTAssertEqual(rows.count, 0)
        capture("wsEmpty")
        section("Шаблоны")
    }

    private func addField(_ name: String, number: Bool) {
        tap(button("forms.template.add"))
        let title = input("forms.field.name", label: "Название поля")
        visible(title)
        XCTAssertFalse(save.isEnabled)
        enter(title, name)
        if number {
            chooseNumber()
            toggle(app.switches["Обязательное поле"].firstMatch)
        }
        tap(save)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        reveal(button("forms.template.add"), towardTop: true)
    }

    private func chooseNumber() {
        tap(button("forms.field.type"))
        selectFieldKind("Число", in: app)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
    }

    func enterRecord(count: String, code: String, underTimer: Bool) {
        tap(button("workspace.template.fill"))
        // The standalone response sheet appears above a journal draft.
        reveal(button("forms.check"))
        XCTAssertFalse(save.isEnabled)
        let quantity = answer(countID, "Count")
        reveal(quantity)
        XCTAssertNotEqual(quantity.value as? String, "997")
        enter(quantity, count)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let value = answer(codeID, "Code")
        if underTimer {
            reveal(value)
            value.tap()
            value.typeText("Q5")
            XCTAssertEqual(value.value as? String, "Q5")
            let keyboard = app.keyboards.firstMatch
            let appeared = keyboard.exists
            let before = value.frame
            // A deliberate observation window spans two one-second timer updates.
            // Do not refocus, scroll or reissue the first keystrokes in this window.
            RunLoop.current.run(until: Date.now.addingTimeInterval(2.2))
            XCTAssertEqual(value.value as? String, "Q5")
            XCTAssertTrue(value.isHittable)
            XCTAssertEqual(before.midY, value.frame.midY, accuracy: 8)
            if appeared {
                XCTAssertTrue(keyboard.exists)
                XCTAssertLessThanOrEqual(value.frame.maxY, keyboard.frame.minY)
            }
            value.typeText("2")
            XCTAssertEqual(value.value as? String, code)
            capture("wsTyping")
        } else {
            enter(value, code)
        }
        tap(save)
        let shift = button("workspace.record.shift")
        visible(shift)
        let selected = shift.label + " " + (shift.value as? String ?? "")
        XCTAssertFalse(selected.contains("Вне смены"))
        XCTAssertFalse(selected.contains("Исходная смена"))
        XCTAssertFalse(selected.replacingOccurrences(of: "Смена", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if underTimer { capture("wsBinding") }
        reveal(button("workspace.record.form"))
        commitOuter()
    }

    func reviseTemplate() {
        tap(button("workspace.template.actions", label: "Действия с шаблоном"))
        tap(button("workspace.template.edit", label: "Изменить шаблон"))
        visible(cancel)
        XCTAssertFalse(save.isEnabled)
        // Reusing this ID with a numeric type must not reinterpret the text in v1.
        tap(button("forms.template.field." + codeID))
        visible(button("forms.field.type"))
        chooseNumber()
        tap(save)
        XCTAssertTrue(button("forms.field.type").waitForNonExistence(timeout: 8))
        let version = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Изменения создадут новую версию"
        )).firstMatch
        reveal(version, towardTop: true, inspect: true)
        capture("wsRevision")
        commitOuter()
    }

    func completeChecklist() {
        section("Чек-листы")
        tap(button("workspace.checklist.create"))
        enter(input("workspace.checklist.title", label: "Название чек-листа"), "Review")
        tap(button("workspace.checklist.add"))
        enter(input("workspace.checklist.item", label: "Название пункта"), "Seal")
        toggle(app.switches["workspace.checklist.required"].firstMatch)
        commitOuter()
        startRun()
        let item = app.switches["workspace.run.item"].firstMatch
        toggle(item, towardTop: true)
        tap(button("workspace.run.complete"))
        reveal(button("workspace.run.reopen"))
        XCTAssertFalse(item.isEnabled)
        capture("wsDone")
        commitOuter()
    }

    private func startRun() {
        // A previous run and its template share the same visible title.
        tap(button("workspace.checklist.actions"))
        tap(button("workspace.run.start", label: "Начать вручную"))
        visible(cancel)
        let item = app.switches["workspace.run.item"].firstMatch
        reveal(item)
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual(item.value as? String, "0")
        let complete = button("workspace.run.complete")
        reveal(complete, inspect: true)
        XCTAssertFalse(complete.isEnabled)
    }

    func checkHistory() {
        visible(button("workspace.new"))
        reveal(row("808"))
        let old = row("Q52")
        tap(old)
        visible(cancel)
        tap(button("workspace.record.form"))
        reveal(button("forms.check"))
        XCTAssertFalse(save.isEnabled)
        let number = answer(countID, "Count")
        reveal(number)
        XCTAssertEqual(number.value as? String, "0")
        let code = answer(codeID, "Code")
        reveal(code)
        XCTAssertEqual(code.value as? String, "Q52")
        capture("wsOld")
        tap(cancel)
        reveal(button("workspace.record.form"))
        // Code changed from text to number. A separate transfer may
        // inspect the original but must never silently coerce Q52.
        tap(button("workspace.record.migrate"))
        let warning = app.descendants(matching: .any)
            .matching(identifier: "workspace.transfer.incompatible").firstMatch
        reveal(warning, inspect: true)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.switches["workspace.transfer.confirm"].firstMatch.exists)
        let preserved = app.staticTexts["Q52"].firstMatch
        reveal(preserved, inspect: true)
        capture("wsIncompatible")
        tap(cancel)
        reveal(button("workspace.record.form"), towardTop: true)
        tap(cancel)
        waitForOuterDismissal()
    }

    func filterAndPrepareExport() {
        tap(button("workspace.filters"), towardTop: true)
        enter(input("workspace.filter.text", label: "Поиск по журналу"), "Q52")
        commitOuter()
        let search = app.textFields["workspace.search"].firstMatch
        reveal(search, towardTop: true)
        XCTAssertEqual(search.value as? String, "Q52")
        reveal(row("Q52"))
        XCTAssertFalse(row("808").exists)
        XCTAssertEqual(rows.count, 1)
        capture("wsFilter")
        tap(button("workspace.export"), towardTop: true)
        let prepared = button("workspace.export.ready", label: "Сохранить CSV")
        visible(prepared)
        XCTAssertTrue(prepared.isEnabled)
        capture("wsExport")
        // Stop at the app's confirmation. Never open a system save or share destination.
        tap(button("Отмена"))
        XCTAssertTrue(prepared.waitForNonExistence(timeout: 8))
        reveal(button("workspace.export"))
    }

    func repeatChecklist() {
        section("Чек-листы")
        tap(button("workspace.run.open"))
        visible(cancel)
        let item = app.switches["workspace.run.item"].firstMatch
        reveal(item, inspect: true)
        XCTAssertEqual(item.value as? String, "1")
        XCTAssertFalse(item.isEnabled)
        reveal(button("workspace.run.reopen"))
        tap(cancel)
        waitForOuterDismissal()
        startRun()
        capture("wsRepeat")
        tap(cancel)
        tap(button("Не сохранять"))
        waitForOuterDismissal()
        reveal(button("workspace.run.open"), towardTop: true)
        XCTAssertEqual(app.buttons.matching(identifier: "workspace.run.open").count, 1)
    }

    private var save: XCUIElement { button("editor.save") }
    private var cancel: XCUIElement { button("editor.cancel") }

    private func button(_ id: String, label: String? = nil) -> XCUIElement {
        guard let label else { return app.buttons[id].firstMatch }
        return app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", id, label
        )).firstMatch
    }

    private func input(_ id: String, label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "(identifier == %@ OR label == %@) AND (elementType == %d OR elementType == %d)",
            id, label, XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue
        )).firstMatch
    }

    private func answer(_ id: String, _ label: String) -> XCUIElement {
        input("forms.input." + id, label: label)
    }

    private func field(_ name: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", "forms.template.field.", name
        )).firstMatch
    }

    private func identity(_ field: XCUIElement) throws -> String {
        let id = String(field.identifier.dropFirst("forms.template.field.".count))
        _ = try XCTUnwrap(UUID(uuidString: id))
        return id
    }

    private var rows: XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "workspace.journal.row."))
    }

    private func row(_ value: String) -> XCUIElement {
        rows.matching(NSPredicate(format: "label CONTAINS %@", value)).firstMatch
    }

    private func section(_ name: String, towardTop: Bool = true) {
        let control = app.descendants(matching: .any).matching(identifier: "workspace.tabs").firstMatch
        reveal(control, towardTop: towardTop, inspect: true)
        if app.segmentedControls.firstMatch.exists {
            tap(app.segmentedControls.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch)
        } else {
            // The large Dynamic Type layout presents the sections as a menu.
            tap(button("workspace.tabs"))
            let action = button(name)
            visible(action)
            action.tap()
        }
    }

    private func enter(_ field: XCUIElement, _ text: String) {
        reveal(field)
        field.tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = button("editor.keyboard.done", label: "Скрыть клавиатуру")
            visible(done)
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
    }

    private func toggle(_ item: XCUIElement, towardTop: Bool = false) {
        reveal(item, towardTop: towardTop, centered: true)
        XCTAssertEqual(item.value as? String, "0")
        item.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertEqual(item.value as? String, "1")
    }

    private func commitOuter() {
        tap(save)
        waitForOuterDismissal()
    }

    private func waitForOuterDismissal() {
        // The save button alone also disappears during an in-flight write.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 15))
    }

    private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 10), file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
    }

    private func tap(_ element: XCUIElement, towardTop: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        reveal(element, towardTop: towardTop, file: file, line: line)
        XCTAssertTrue(element.wait(for: \.isEnabled, toEqual: true, timeout: 8), file: file, line: line)
        element.tap()
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false, inspect: Bool = false,
                        centered: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        // Short drags keep adjacent large Dynamic Type rows in view on the SE.
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.34))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.68))
        let bounds = app.frame
        let middle = bounds.midY
        let viewport = bounds.insetBy(dx: 0, dy: bounds.height * 0.14)
        // Allow for menu presentation and asynchronous reads before dragging a list.
        if !element.exists { _ = element.waitForExistence(timeout: 1) }
        for _ in 0..<12 {
            let present = element.exists
            let frame = present ? element.frame : .zero
            if present && !inspect && element.isHittable &&
                (!centered || viewport.contains(CGPoint(x: frame.midX, y: frame.midY))) {
                if frame.midY < bounds.maxY - 125 || cancel.exists { return }
                let tabs = app.tabBars.firstMatch
                if !tabs.exists || frame.midY <= tabs.frame.minY - 8 { return }
            }
            // A disabled action must be visible but cannot be required to take a tap.
            if inspect && !frame.isEmpty && frame.intersection(viewport).height >= min(32, frame.height) {
                return
            }
            let above = frame.isEmpty ? towardTop : frame.midY < middle
            let start = above ? top : bottom
            start.press(forDuration: 0.05, thenDragTo: above ? bottom : top,
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("check-reveal WorkspaceUITests.swift:\(line)", file: file, line: line)
    }

    private func capture(_ name: String) {
        let evidence = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        evidence.name = "synthetic-" + name
        evidence.lifetime = .keepAlways
        test.add(evidence)
    }
}
