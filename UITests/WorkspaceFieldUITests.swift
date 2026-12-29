import XCTest

private extension XCTestCase {
    @MainActor
    func newFieldTemplate() throws -> FieldEditor {
        continueAfterFailure = false
        let app = XCUIApplication()
        try openWorkspace(app, restarting: false)
        let editor = FieldEditor(viewport: WorkspaceViewport(app), test: self)
        editor.create()
        return editor
    }
}

final class WorkspaceTextFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceParagraphFlagAndDrag() throws {
        let ui = try newFieldTemplate()
        ui.capture("wsTextTitle")
        ui.add("Gate", type: "Флажок", required: true)
        ui.tap("Начальное значение")
        let flag = ui.picker("Gate", showing: nil, choose: "Нет", key: "no",
                             before: "wsFlagInitial", opened: "wsFlagMenu", screen: "wsFlagDefault")
        ui.saveField()

        ui.add("Memo", type: "Многострочный текст")
        ui.enter("Two lines", in: ui.input("Подсказка"))
        ui.tap("Начальное значение")
        ui.enter("A1\nB2", in: ui.input("Memo"))
        ui.saveField()

        let (gate, memo) = try ui.dragSecondAboveFirst("Gate", "Memo")
        ui.tap(memo)
        ui.enter("2", in: ui.input("Название поля", id: "forms.field.name"), expected: "Memo2")
        ui.saveField()
        ui.reveal(ui.button(memo))
        XCTAssertTrue(ui.button(memo).label.contains("Memo2"))

        ui.preview()
        ui.find("Two lines")
        let text = ui.input("Memo2")
        ui.reveal(text)
        XCTAssertEqual(text.value as? String, "A1\nB2")
        ui.capture("wsFieldText")
        let trialFlag = ui.picker("Gate", showing: "Нет", choose: "Да", key: "yes")
        XCTAssertEqual(flag, trialFlag, "check-picker-owner")
        ui.checkValid()
        ui.closeTrial()

        ui.tap(gate)
        ui.tap("Удалить поле")
        XCTAssertTrue(ui.message("Старые записи сохранят поле").waitForExistence(timeout: 8))
        ui.command("Удалить из черновика")
        ui.reveal(ui.button(memo), up: true)
        XCTAssertFalse(ui.button(gate).exists)
        XCTAssertFalse(ui.button("Изменить порядок").exists)

        // Two fields now share both their name and control type. The second
        // sheet must keep its original target even after an unsaved rename.
        ui.add("Memo2", type: "Многострочный текст")
        ui.saveField()
        ui.reveal(ui.button(memo))
        XCTAssertTrue(ui.button(memo).label.contains("1. Memo2"))
        let prefix = "forms.template.field."
        let other = ui.app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, "2. Memo2"
        )).firstMatch
        ui.reveal(other)
        let otherID = other.identifier
        _ = try XCTUnwrap(UUID(uuidString: String(otherID.dropFirst(prefix.count))))
        XCTAssertNotEqual(otherID, memo)
        ui.tap(otherID)
        let heading = ui.app.staticTexts["forms.field.original"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 8))
        XCTAssertEqual(heading.label, "2. Memo2")
        let name = ui.input("Название поля", id: "forms.field.name")
        XCTAssertEqual(name.value as? String, "Memo2")
        ui.enter("3", in: name, expected: "Memo23")
        let alert = ui.app.alerts.firstMatch
        for action in ["Отмена", "Удалить из черновика"] {
            ui.tap("Удалить поле")
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            let note = alert.staticTexts.matching(NSPredicate(
                format: "label CONTAINS %@", "Старые записи сохранят поле"
            )).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 8))
            XCTAssertTrue(note.label.contains("2. Memo2"))
            XCTAssertFalse(note.label.contains("Memo23"))
            ui.viewport.command(alert.buttons[action].firstMatch)
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            if action == "Отмена" {
                ui.reveal(name, up: true)
                XCTAssertEqual(name.value as? String, "Memo23")
            }
        }
        XCTAssertTrue(ui.button("forms.field.type").waitForNonExistence(timeout: 8))
        ui.reveal(ui.button(memo), up: true)
        XCTAssertFalse(ui.button(otherID).exists)
        XCTAssertTrue(ui.button(memo).label.contains("Memo2"))
        XCTAssertFalse(ui.button(memo).label.contains("1. Memo2"))
        XCTAssertFalse(ui.button("Изменить порядок").exists)
    }
}

final class WorkspaceChoiceFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceOptionsAndRequiredPhoto() throws {
        let ui = try newFieldTemplate()
        ui.add("Mode", type: "Один вариант")
        let (field, first) = try ui.configureOptions()
        ui.saveField()
        ui.add("Image", type: "Фотография", required: true)
        ui.tap("Начальное значение")
        ui.photoButton()
        ui.saveField()

        ui.preview()
        let trial = ui.picker("Mode", showing: "Q2", choose: "Q1", key: first, clearFirst: true)
        XCTAssertEqual(field, trial, "check-picker-owner")
        ui.tap("forms.check", up: true)
        ui.capture("wsPhotoReview")
        ui.verifyMissingPhoto()
        ui.capture("wsFieldPhoto")
        ui.closeTrial()

        // Publish only the schema. The trial choice must not replace its default.
        ui.publishAndOpen()
        let published = ui.picker("Mode", showing: "Q2")
        XCTAssertEqual(field, published, "check-picker-owner")
        ui.photoButton()
        XCTAssertFalse(ui.entrySave.isEnabled)
    }
}

final class WorkspaceClockFieldUITests: XCTestCase {
    @MainActor
    func testWorkspaceWallClockAndInstantControls() throws {
        let ui = try newFieldTemplate()
        let date = "Указать сегодняшнюю дату — Day"
        let time = "Указать текущее время — Clock"
        ui.add("Day", type: "Дата", required: true)
        ui.clock(date, day: true, time: false, screen: "wsFieldDate")
        ui.clearDefault(date)
        ui.verifyClearedDate()
        ui.saveField()
        ui.add("Clock", type: "Время", required: true)
        ui.clock(time, day: false, time: true, screen: "wsFieldTime")
        ui.clearDefault(time)
        ui.saveField()
        ui.add("Stamp", type: "Дата и время", required: true)
        let stamp = try XCTUnwrap(ui.clock("Указать текущую дату и время — Stamp", day: true, time: true,
                                           screen: "wsFieldInstant"))
        ui.saveField()

        ui.preview()
        ui.tap(date)
        ui.tap(time)
        XCTAssertEqual(ui.verifyOffset(preview: true, screen: "wsClockOffset"), stamp, "check-offset-owner")
        ui.checkValid()
        ui.closeTrial()
    }
}

@MainActor
private struct FieldEditor {
    let viewport: WorkspaceViewport
    let test: XCTestCase
    var app: XCUIApplication { viewport.app }
    var screen: CGRect { viewport.bounds }
    var entrySave: XCUIElement { app.buttons["forms.entry.save"] }
    private var fieldSave: XCUIElement { app.buttons["forms.field.save"] }

    func create() {
        viewport.section("Шаблоны", up: false, fieldEditor: true)
        tap("workspace.template.create")
        let title = input("Название шаблона", id: "forms.template.title")
        enter("Sample", in: title)
        XCTAssertEqual(title.value as? String, "Sample")
    }

    func add(_ name: String, type: String, required: Bool = false) {
        tap("forms.template.add")
        enter(name, in: input("Название поля", id: "forms.field.name"))
        tap("forms.field.type")
        selectFieldKind(type, in: app)
        if required {
            let kind = button("forms.field.type")
            viewport.waitForValue(type, in: kind)
            XCTAssertEqual(kind.value as? String, type, "check-picker-owner")
            let toggle = app.switches["forms.field.required"].firstMatch
            reveal(toggle, centered: true)
            XCTAssertEqual(toggle.label, "Обязательное поле")
            XCTAssertTrue(toggle.isEnabled && toggle.isHittable)
            XCTAssertEqual(toggle.value as? String, "0")
            if name == "Day" { capture("wsDayBefore") }
            toggle.tap()
            viewport.waitForValue("1", in: toggle)
            if name == "Day" { capture("wsDayRequired") }
            XCTAssertEqual(toggle.value as? String, "1", "check-switch-state")
        }
    }

    func verifyClearedDate() {
        capture("wsDateCleared")
        XCTAssertTrue(fieldSave.waitForExistence(timeout: 8), "check-date-save-present")
        XCTAssertTrue(fieldSave.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-date-save-enabled")
        XCTAssertTrue(fieldSave.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-date-save-reachable")
    }

    func saveField() {
        command("forms.field.save")
        let kind = button("forms.field.type")
        XCTAssertTrue(kind.waitForNonExistence(timeout: 8))
    }

    func publishAndOpen() {
        command("editor.save")
        XCTAssertTrue(button("editor.cancel").waitForNonExistence(timeout: 15))
        tap("workspace.template.fill")
        reveal(button("forms.check"))
        XCTAssertTrue(entrySave.waitForExistence(timeout: 8))
    }

    func preview() {
        viewport.openPreview()
        let save = button("editor.save")
        XCTAssertFalse(save.exists && save.isHittable)
        XCTAssertFalse(entrySave.exists)
        XCTAssertFalse(fieldSave.exists)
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

    func picker(_ name: String, showing initial: String?, choose option: String? = nil,
                key: String? = nil, clearFirst: Bool = false,
                before: String? = nil, opened: String? = nil, screen: String? = nil, line: UInt = #line) -> String {
        let prefix = "forms.selection."
        // Each test template has one selection. Locate by stable identity,
        // then assert the exact accessible name separately from the value.
        let choices = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix))
        let control = choices.firstMatch
        reveal(control, line: line)
        XCTAssertEqual(choices.count, 1, "check-picker-owner", line: line)
        let id = control.identifier
        let owner = String(id.dropFirst(prefix.count))
        XCTAssertNotNil(UUID(uuidString: owner), "check-picker-owner", line: line)
        XCTAssertGreaterThanOrEqual(control.frame.height, 44, "check-target-height", line: line)
        let menu = button(id)
        func check(_ selected: String?, captureAs shot: String? = nil) {
            let expected = selected ?? "Не указано"
            viewport.waitForValue(expected, in: menu)
            if let shot {
                frameSheet([menu], below: "forms.field.cancel", line: line)
                capture(shot)
            }
            guard let state = try? menu.snapshot() else {
                XCTFail("check-reveal", line: line)
                return
            }
            XCTAssertEqual(state.label, name, "check-picker-owner", line: line)
            XCTAssertEqual(state.value as? String, expected, "check-picker-selected", line: line)
            XCTAssertEqual(state.isSelected, selected != nil, "check-picker-selected", line: line)
        }
        check(initial, captureAs: before)
        if let option {
            let cancel = button("forms.selection.cancel." + owner)
            let action = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label == %@", "forms.option." + owner + ".", option
            )).firstMatch
            menu.tap()
            viewport.visible(cancel, file: #filePath, line: line)
            if clearFirst {
                let clear = button("forms.clear." + owner)
                reveal(clear, line: line)
                XCTAssertEqual(clear.value as? String, name, "check-picker-owner", line: line)
                XCTAssertGreaterThanOrEqual(clear.frame.height, 44, "check-target-height", line: line)
                clear.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), line: line)
                reveal(menu, line: line)
                check(nil)
                menu.tap()
                viewport.visible(cancel, file: #filePath, line: line)
                XCTAssertFalse(clear.exists)
            }
            if opened != nil {
                cancel.tap()
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), line: line)
                reveal(menu, line: line)
                check(initial)
                menu.tap()
                viewport.visible(cancel, file: #filePath, line: line)
            }
            let present = action.waitForExistence(timeout: 10)
            if present { reveal(action, line: line) }
            if let opened { capture(opened) }
            XCTAssertTrue(present, "check-option-present", line: line)
            guard present else { return owner }
            XCTAssertEqual(action.identifier, "forms.option." + owner + "." + (key ?? ""),
                           "check-picker-owner", line: line)
            viewport.visible(action, file: #filePath, line: line)
            XCTAssertTrue(action.isEnabled || action.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                          "check-option-enabled", line: line)
            XCTAssertGreaterThanOrEqual(action.frame.height, 44, "check-target-height", line: line)
            action.tap()
            XCTAssertTrue(cancel.waitForNonExistence(timeout: 8), line: line)
            reveal(menu, line: line)
            check(option, captureAs: screen)
        }
        return owner
    }

    @discardableResult
    func photoButton() -> String {
        let action = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH %@ AND label == %@", "forms.photo.choose.", "Выбрать фотографию — Image"
        )).firstMatch
        reveal(action)
        XCTAssertTrue(action.isEnabled)
        XCTAssertTrue(action.isHittable)
        XCTAssertGreaterThanOrEqual(action.frame.height, 44)
        // Do not open a photo chooser or request access to camera or library.
        let owner = String(action.identifier.dropFirst("forms.photo.choose.".count))
        XCTAssertNotNil(UUID(uuidString: owner), "check-picker-owner")
        return owner
    }

    func verifyMissingPhoto() {
        let owner = photoButton()
        let warning = app.descendants(matching: .any).matching(identifier: "forms.issue." + owner).firstMatch
        guard warning.waitForExistence(timeout: 8) else {
            XCTFail("check-row-missing")
            return
        }
        let choose = button("forms.photo.choose." + owner)
        frameSheet([choose, warning], below: "forms.preview.close")
        XCTAssertGreaterThanOrEqual(warning.frame.minY, choose.frame.maxY, "check-row-covered")
        XCTAssertTrue(warning.label.contains("Заполните обязательное поле."), "check-picker-owner")
    }

    /// Require the complete group in the same frame. Sheets have no tab bar.
    private func frameSheet(_ items: [XCUIElement], below close: String, line: UInt = #line) {
        let toolbar = button(close)
        guard toolbar.waitForExistence(timeout: 8) else {
            XCTFail("check-reveal", line: line)
            return
        }
        let bottom = screen.maxY - (screen.height < 750 ? 8 : 36)
        for attempt in 0...6 {
            let top = viewport.sheetContentTop(below: toolbar)
            let frames = items.compactMap { try? $0.snapshot().frame }.filter { !$0.isEmpty }
            guard frames.count == items.count else {
                // The list can recycle either row as the scroll ends. Wait
                // for both original identifiers without repeating any gesture.
                if attempt < 6 {
                    RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
                    continue
                }
                XCTFail("check-row-snapshot", line: line)
                return
            }
            let group = frames.reduce(CGRect.null) { $0.union($1) }
            if group.minY >= top && group.maxY <= bottom { return }
            guard attempt < 6, group.height <= bottom - top else { break }
            let distance = (top + bottom) / 2 - group.midY
            let delta = min(abs(distance) + 8, screen.height * 0.35)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: distance < 0 ? 0.67 : 0.36))
            let end = start.withOffset(CGVector(dx: 0, dy: distance < 0 ? -delta : delta))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTFail("check-row-covered", line: line)
    }

    @discardableResult
    func clock(_ action: String, day: Bool, time: Bool, screen: String) -> String? {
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
        if day && time { return verifyOffset(preview: false, screen: screen) }
        XCTAssertFalse(part("offset").exists)
        capture(screen)
        return nil
    }

    func verifyOffset(preview: Bool, screen shot: String, line: UInt = #line) -> String {
        let prefix = "forms.clock.offset."
        let offset = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        reveal(offset, inspect: true, line: line)
        let close = button(preview ? "forms.preview.close" : "forms.field.cancel")
        XCTAssertTrue(close.waitForExistence(timeout: 8), "check-offset-visible", line: line)
        var top: CGFloat { max(screen.minY + 100, viewport.sheetContentTop(below: close)) }
        let bottom = screen.maxY - 40
        for _ in 0..<8 {
            let frame = offset.frame
            if frame.minY >= top, frame.maxY <= bottom { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.26, dy: 0.50))
            let end = start.withOffset(CGVector(dx: 0, dy: frame.minY < top ? 88 : -88))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        capture(shot)
        let frame = offset.frame
        XCTAssertTrue(!frame.isEmpty && screen.contains(frame) && frame.minY >= top && frame.maxY <= bottom,
                      "check-offset-visible", line: line)
        let id = String(offset.identifier.dropFirst(prefix.count))
        XCTAssertNotNil(UUID(uuidString: id), "check-offset-owner", line: line)
        XCTAssertTrue(offset.label.hasSuffix(" · UTC+00:00"), "check-offset-value", line: line)
        for component in ["date", "time", "seconds"] {
            let peer = "forms.clock." + component + "." + id
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: peer).firstMatch.exists,
                          "check-offset-owner", line: line)
        }
        return id
    }

    func clearDefault(_ action: String) {
        tap("Очистить значение")
        reveal(button(action), up: true)
    }

    func configureOptions() throws -> (String, String) {
        XCTAssertFalse(fieldSave.isEnabled)
        let prefix = "forms.choice.name."
        func addOption(excluding previous: String) throws -> (XCUIElement, String) {
            tap("Добавить вариант")
            let field = app.textFields.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND identifier != %@", prefix, previous
            )).firstMatch
            reveal(field, up: true)
            let id = field.identifier
            _ = try XCTUnwrap(UUID(uuidString: String(id.dropFirst(prefix.count))))
            return (app.textFields[id].firstMatch, id)
        }
        let (first, firstID) = try addOption(excluding: "")
        type("Q1", in: first)
        let (second, secondID) = try addOption(excluding: firstID)
        XCTAssertNotEqual(firstID, secondID)
        second.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "check-keyboard")
        second.typeText("Q1")
        viewport.waitForValue("Q1", in: second)
        XCTAssertEqual(second.value as? String, "Q1")
        XCTAssertTrue(fieldSave.wait(for: \.isEnabled, toEqual: false, timeout: 8))
        XCTAssertFalse(fieldSave.isEnabled)
        second.typeText(XCUIKeyboardKey.delete.rawValue)
        second.typeText("2")
        viewport.waitForValue("Q2", in: second)
        XCTAssertEqual(second.value as? String, "Q2")
        dismissKeyboard()
        XCTAssertEqual(second.value as? String, "Q2")
        XCTAssertTrue(fieldSave.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        XCTAssertTrue(fieldSave.isEnabled)
        capture("wsOptionsReady")
        XCTAssertLessThan(first.frame.midY, second.frame.midY)
        let id = String(secondID.dropFirst(prefix.count))
        tap("Начальное значение")
        let field = picker("Mode", showing: nil, choose: "Q2", key: id,
                           before: "wsChoiceInitial", opened: "wsChoiceMenu", screen: "wsChoiceDefault")
        let menu = button("forms.choice.move." + id)
        reveal(menu, up: true)
        XCTAssertEqual(menu.label, "Действия со строкой 2 — Q2")
        menu.tap()
        command("Выше")
        reveal(second, up: true)
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        XCTAssertEqual(second.value as? String, "Q2")
        XCTAssertEqual(menu.label, "Действия со строкой 1 — Q2")
        capture("wsFieldChoice")
        return (field, String(firstID.dropFirst(prefix.count)))
    }

    func dragSecondAboveFirst(_ a: String, _ b: String) throws -> (String, String) {
        tap("Изменить порядок")
        let prefix = "forms.template.field."
        func row(_ name: String) throws -> (XCUIElement, String) {
            let field = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH %@ AND label CONTAINS %@", prefix, name
            )).firstMatch
            reveal(field)
            let id = field.identifier
            _ = try XCTUnwrap(UUID(uuidString: String(id.dropFirst(prefix.count))))
            return (button(id), id)
        }
        let (first, aID) = try row(a)
        let (second, bID) = try row(b)
        XCTAssertNotEqual(aID, bID)
        frameSheet([first, second], below: "editor.cancel")
        capture("wsFieldDragBefore")
        let upper = try first.snapshot().frame
        let lower = try second.snapshot().frame
        XCTAssertLessThan(upper.midY, lower.midY)
        XCTAssertTrue(first.isHittable)
        XCTAssertTrue(second.isHittable)
        let cell = app.cells.containing(.button, identifier: bID).firstMatch
        let row = try cell.snapshot().frame
        let handle = cell.buttons.matching(NSPredicate(format: "identifier != %@", bID)).firstMatch
        // When the native grip is absent from the accessibility tree, use
        // the trailing target of the actual cell, independent of text insets.
        let grip = handle.exists ? try handle.snapshot().frame : .zero
        let center = CGPoint(x: grip.midX, y: grip.midY)
        let identified = !grip.isEmpty && grip.width <= 64 && center.x > lower.midX && row.contains(center)
        let target = identified ? center : CGPoint(x: row.maxX - 24, y: row.midY)
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: target.x - screen.minX, dy: target.y - screen.minY))
        let end = start.withOffset(CGVector(dx: 0, dy: upper.midY - 12 - target.y))
        start.press(forDuration: 0.45, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        let deadline = Date.now.addingTimeInterval(8)
        var moved = false
        repeat {
            if let a = try? first.snapshot().frame, let b = try? second.snapshot().frame,
               !a.isEmpty, !b.isEmpty, b.maxY <= a.minY {
                moved = true
                break
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.2))
        } while Date.now < deadline
        capture("wsFieldDragMoved")
        XCTAssertTrue(moved, "check-row-covered")
        tap("Завершить перестановку", up: true)
        reveal(first)
        frameSheet([first, second], below: "editor.cancel")
        XCTAssertLessThan(second.frame.midY, first.frame.midY)
        XCTAssertTrue(first.label.contains(a) && second.label.contains(b))
        capture("wsFieldDrag")
        return (aID, bID)
    }

    func button(_ key: String) -> XCUIElement { app.buttons[key].firstMatch }

    func input(_ name: String, id: String? = nil) -> XCUIElement {
        viewport.input(id, label: name)
    }

    func enter(_ text: String, in field: XCUIElement, expected: String? = nil, line: UInt = #line) {
        reveal(field, line: line)
        type(text, in: field, expected: expected, line: line)
    }

    private func type(_ text: String, in field: XCUIElement, expected: String? = nil, line: UInt = #line) {
        if expected != nil {
            // Append to the existing label rather than replacing a character
            // near the centre of a field at accessibility sizes.
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        } else {
            field.tap()
        }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "check-keyboard", line: line)
        field.typeText(text)
        viewport.waitForValue(expected ?? text, in: field)
        XCTAssertEqual(field.value as? String, expected ?? text, line: line)
        dismissKeyboard()
    }

    private func dismissKeyboard() {
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            viewport.command(viewport.keyboardDone())
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
    }

    func message(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    func find(_ text: String, line: UInt = #line) { reveal(message(text), inspect: true, line: line) }

    // Never try scrolling behind a transient menu, alert or keyboard bar.
    func command(_ key: String, line: UInt = #line) {
        print("Worktact step WorkspaceFieldUITests.swift:\(line)")
        viewport.command(button(key), file: #filePath, line: line)
    }

    func tap(_ key: String, up: Bool = false, line: UInt = #line) {
        let action = button(key)
        reveal(action, up: up, line: line)
        action.tap()
    }

    func reveal(_ item: XCUIElement, up: Bool = false, inspect: Bool = false,
                centered: Bool = false, line: UInt = #line) {
        print("Worktact step WorkspaceFieldUITests.swift:\(line)")
        viewport.reveal(item, up: up, inspect: inspect, centered: centered, fieldEditor: true,
                        file: #filePath, line: line)
    }

    func capture(_ name: String) {
        let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        shot.name = "synthetic-" + name
        shot.lifetime = .keepAlways
        test.add(shot)
    }
}
