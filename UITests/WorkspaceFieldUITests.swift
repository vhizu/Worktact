import XCTest

private extension XCTestCase {
    @MainActor
    func newFieldTemplate() throws -> FieldEditor {
        continueAfterFailure = false
        let app = XCUIApplication()
        try openWorkspace(app, restarting: false)
        let editor = FieldEditor(app: app, test: self, screen: app.frame)
        editor.create()
        return editor
    }
}

final class WorkspaceTextFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceParagraphFlagAndDrag() throws {
        let ui = try newFieldTemplate()
        ui.add("Gate", type: "Флажок", required: true)
        ui.tap("Начальное значение")
        ui.picker("Gate", choose: "Нет")
        ui.saveField()

        ui.add("Memo", type: "Многострочный текст")
        ui.enter("Two lines", in: ui.input("Подсказка"))
        ui.tap("Начальное значение")
        ui.enter("A1\nB2", in: ui.input("Memo"))
        ui.saveField()

        let (gate, memo) = try ui.dragSecondAboveFirst("Gate", "Memo")
        ui.tap(memo)
        ui.enter("2", in: ui.input("Название поля"), expected: "Memo2")
        ui.saveField()
        ui.reveal(ui.button(memo))
        XCTAssertTrue(ui.button(memo).label.contains("Memo2"))

        ui.preview()
        ui.find("Two lines")
        let text = ui.input("Memo2")
        ui.reveal(text)
        XCTAssertEqual(text.value as? String, "A1\nB2")
        ui.capture("wsFieldText")
        ui.picker("Gate", showing: "Нет", choose: "Да")
        ui.checkValid()
        ui.closeTrial()

        ui.tap(gate)
        ui.tap("Удалить поле")
        XCTAssertTrue(ui.message("Старые записи сохранят поле").waitForExistence(timeout: 8))
        ui.command("Удалить поле")
        ui.reveal(ui.button(memo), up: true)
        XCTAssertFalse(ui.button(gate).exists)
        XCTAssertFalse(ui.button("Изменить порядок").exists)
    }
}

final class WorkspaceChoiceFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceOptionsAndRequiredPhoto() throws {
        let ui = try newFieldTemplate()
        ui.add("Mode", type: "Один вариант")
        try ui.configureOptions()
        ui.saveField()
        ui.add("Image", type: "Фотография", required: true)
        ui.tap("Начальное значение")
        ui.photoButton()
        ui.saveField()

        ui.preview()
        ui.picker("Mode", showing: "Q2", choose: "Q1")
        ui.tap("forms.check", up: true)
        ui.photoButton()
        ui.find("Заполните обязательное поле.")
        ui.capture("wsFieldPhoto")
        ui.closeTrial()

        // Publish only the schema. The trial choice must not replace its default.
        ui.publishAndOpen()
        ui.picker("Mode", showing: "Q2")
        ui.photoButton()
        XCTAssertFalse(ui.save.isEnabled)
    }
}

final class WorkspaceClockFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceWallClockAndInstantControls() throws {
        let ui = try newFieldTemplate()
        let date = "Указать сегодняшнюю дату"
        let time = "Указать текущее время"
        ui.add("Day", type: "Дата", required: true)
        ui.clock(date, day: true, time: false, screen: "wsFieldDate")
        ui.clearDefault(date)
        ui.saveField()
        ui.add("Clock", type: "Время", required: true)
        ui.clock(time, day: false, time: true, screen: "wsFieldTime")
        ui.clearDefault(time)
        ui.saveField()
        ui.add("Stamp", type: "Дата и время", required: true)
        ui.clock("Указать текущую дату и время", day: true, time: true, screen: "wsFieldInstant")
        ui.saveField()

        ui.preview()
        ui.tap(date)
        ui.tap(time)
        ui.find("UTC+00:00")
        ui.checkValid()
        ui.closeTrial()
    }
}

@MainActor
private struct FieldEditor {
    let app: XCUIApplication
    let test: XCTestCase
    let screen: CGRect
    var save: XCUIElement { button("editor.save") }

    func create() {
        let tabs = app.descendants(matching: .any).matching(identifier: "workspace.tabs").firstMatch
        reveal(tabs, inspect: true)
        if app.segmentedControls.firstMatch.exists {
            app.segmentedControls.buttons.matching(NSPredicate(format: "label == %@", "Шаблоны")).firstMatch.tap()
        } else {
            tap("workspace.tabs")
            command("Шаблоны")
        }
        tap("workspace.template.create")
        enter("Sample", in: input("Название шаблона"))
    }

    func add(_ name: String, type: String, required: Bool = false) {
        tap("forms.template.add")
        enter(name, in: input("Название поля"))
        tap("forms.field.type")
        // On the SE the last few rows may be below the menu's own scroll edge.
        let option = button(type)
        if !option.exists || !option.isHittable {
            let middle = button("Флажок")
            if middle.exists && middle.isHittable { middle.swipeUp(velocity: .slow) }
            XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 8))
        }
        option.tap()
        if required {
            let toggle = app.switches["Обязательное поле"].firstMatch
            reveal(toggle)
            XCTAssertEqual(toggle.value as? String, "0")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, "1")
        }
    }

    func saveField() {
        command("editor.save")
        let kind = button("forms.field.type")
        if kind.exists { XCTAssertTrue(kind.waitForNonExistence(timeout: 8)) }
    }

    func publishAndOpen() {
        command("editor.save")
        XCTAssertTrue(button("editor.cancel").waitForNonExistence(timeout: 15))
        tap("workspace.template.fill")
        reveal(button("forms.check"))
        XCTAssertTrue(save.exists)
    }

    func preview() {
        tap("forms.template.preview", up: true)
        XCTAssertTrue(button("forms.preview.close").waitForExistence(timeout: 8))
        XCTAssertFalse(save.exists && save.isHittable)
    }

    func closeTrial() {
        command("forms.preview.close")
        command("Закрыть без записи")
        XCTAssertTrue(button("forms.preview.close").waitForNonExistence(timeout: 8))
    }

    func checkValid() {
        tap("forms.check", up: true)
        find("Значения прошли проверку.")
    }

    func picker(_ name: String, showing initial: String? = nil, choose option: String? = nil, line: UInt = #line) {
        let menu = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
        reveal(menu, line: line)
        func check(_ expected: String) {
            XCTAssertTrue((menu.label + " " + (menu.value as? String ?? "")).contains(expected), line: line)
        }
        if let initial { check(initial) }
        if let option {
            menu.tap()
            command(option, line: line)
            check(option)
        }
    }

    func photoButton() {
        let action = button("Выбрать фотографию")
        reveal(action)
        XCTAssertTrue(action.isEnabled)
        // Do not open a photo chooser or request access to camera or library.
    }

    func clock(_ action: String, day: Bool, time: Bool, screen: String) {
        tap("Начальное значение")
        tap(action)
        func part(_ name: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(
                format: "identifier BEGINSWITH %@", "forms.clock." + name + "."
            )).firstMatch
        }
        if day { reveal(part("date"), inspect: true) }
        else { XCTAssertFalse(part("date").exists) }
        if time {
            reveal(part("time"), inspect: true)
            reveal(part("seconds"), inspect: true)
        } else {
            XCTAssertFalse(part("time").exists || part("seconds").exists)
        }
        if day && time { find("UTC+00:00") }
        capture(screen)
    }

    func clearDefault(_ action: String) {
        tap("Очистить значение")
        reveal(button(action), up: true)
    }

    func configureOptions() throws {
        XCTAssertFalse(save.isEnabled)
        let prefix = "forms.choice.name."
        func addOption(excluding previous: String) throws -> XCUIElement {
            tap("Добавить вариант")
            let field = app.textFields.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier != %@", prefix, previous
            )).firstMatch
            reveal(field, up: true)
            let id = field.identifier
            _ = try XCTUnwrap(UUID(uuidString: String(id.dropFirst(prefix.count))))
            return app.textFields[id].firstMatch
        }
        let first = try addOption(excluding: "")
        enter("Q1", in: first)
        let second = try addOption(excluding: first.identifier)
        second.tap()
        second.typeText("Q1")
        XCTAssertFalse(save.isEnabled)
        second.typeText(XCUIKeyboardKey.delete.rawValue)
        second.typeText("2")
        dismissKeyboard()
        XCTAssertEqual(second.value as? String, "Q2")
        XCTAssertTrue(save.isEnabled)
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        let id = String(second.identifier.dropFirst(prefix.count))
        tap("Начальное значение")
        picker("Mode", choose: "Q2")
        tap("forms.choice.move." + id, up: true)
        command("Выше")
        reveal(second, up: true)
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        XCTAssertEqual(second.value as? String, "Q2")
        capture("wsFieldChoice")
    }

    func dragSecondAboveFirst(_ a: String, _ b: String) throws -> (String, String) {
        tap("Изменить порядок")
        let prefix = "forms.template.field."
        func row(_ name: String) throws -> XCUIElement {
            let field = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, name
            )).firstMatch
            reveal(field)
            let id = field.identifier
            _ = try XCTUnwrap(UUID(uuidString: String(id.dropFirst(prefix.count))))
            return button(id)
        }
        let first = try row(a)
        let second = try row(b)
        let aID = first.identifier
        let bID = second.identifier
        XCTAssertNotEqual(aID, bID)
        let upper = first.frame
        let lower = second.frame
        XCTAssertLessThan(upper.midY, lower.midY)
        XCTAssertTrue(first.isHittable)
        let cell = app.cells.containing(.button, identifier: bID).firstMatch
        let handle = cell.buttons.matching(NSPredicate(format: "identifier != %@", bID)).firstMatch
        // SwiftUI can omit the native reorder grip from the accessibility tree.
        // In that case mirror the row's leading inset at the trailing edge.
        let grip = handle.exists ? handle.frame : .zero
        let x = grip.midX > lower.midX ? grip.midX : screen.maxX - (lower.minX - screen.minX) - 6
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: x - screen.minX, dy: lower.midY - screen.minY))
        let end = start.withOffset(CGVector(dx: 0, dy: upper.midY - 12 - lower.midY))
        start.press(forDuration: 0.45, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        tap("Завершить перестановку", up: true)
        reveal(first)
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        XCTAssertTrue(first.label.contains(a) && second.label.contains(b))
        capture("wsFieldDrag")
        return (aID, bID)
    }

    func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }

    func input(_ name: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)", name,
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue
        )).firstMatch
    }

    func enter(_ text: String, in field: XCUIElement, expected: String? = nil) {
        reveal(field)
        field.tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, expected ?? text)
        dismissKeyboard()
    }

    private func dismissKeyboard() {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            command("editor.keyboard.done")
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
    }

    func message(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func find(_ text: String, line: UInt = #line) { reveal(message(text), inspect: true, line: line) }

    // Never try scrolling behind a transient menu, alert or keyboard bar.
    func command(_ key: String, line: UInt = #line) {
        let action = button(key)
        if !action.exists || !action.isHittable {
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 8), line: line)
        }
        if key == "editor.save" { XCTAssertTrue(action.isEnabled, line: line) }
        action.tap()
    }

    func tap(_ key: String, up: Bool = false, line: UInt = #line) {
        let action = button(key)
        reveal(action, up: up, line: line)
        action.tap()
    }

    // Leave overlap between drags for accessibility-sized rows on the SE.
    func reveal(_ item: XCUIElement, up: Bool = false, inspect: Bool = false, line: UInt = #line) {
        print("Worktact step WorkspaceFieldUITests.swift:\(line)")
        var earlier = up
        for attempt in 0...8 {
            if item.exists {
                let frame = item.frame
                if !frame.isEmpty {
                    if frame.midY >= screen.minY + screen.height * 0.14, frame.midY < screen.maxY - 38,
                       inspect || item.isHittable { return }
                    earlier = frame.midY < screen.midY
                }
            }
            guard attempt < 8 else { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: earlier ? 0.30 : 0.70))
            let end = start.withOffset(CGVector(dx: 0, dy: screen.height * (earlier ? 0.4 : -0.4)))
            start.press(forDuration: 0.05, thenDragTo: end,
                        withVelocity: .default, thenHoldForDuration: 0.15)
        }
        XCTFail("check-reveal WorkspaceFieldUITests.swift:\(line)", line: line)
    }

    func capture(_ name: String) {
        let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = "synthetic-" + name
        shot.lifetime = .keepAlways
        test.add(shot)
    }
}
