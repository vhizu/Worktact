import XCTest

/// The app is portrait only. Cache screen geometry, never the contents of a
/// form or a reference to a recycled cell. Both field and journal tests use
/// the same protections against the tab bar, modal menus and lazy rows.
@MainActor
struct WorkspaceViewport {
    let app: XCUIApplication
    let bounds: CGRect

    init(_ app: XCUIApplication) {
        self.app = app
        bounds = app.frame
    }

    /// A parent editor and its nested sheet may both observe the keyboard.
    /// Match only an exposed editor button, never the system return key.
    func keyboardDone(file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let matches = app.buttons.matching(identifier: "editor.keyboard.done")
        let deadline = Date.now.addingTimeInterval(12)
        repeat {
            for action in matches.allElementsBoundByIndex where action.isHittable && action.isEnabled {
                return action
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
        } while Date.now < deadline
        XCTFail("check-keyboard-action", file: file, line: line)
        return matches.firstMatch
    }

    func visible(_ action: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        guard action.exists || action.waitForExistence(timeout: 10) else {
            XCTFail("check-reveal", file: file, line: line)
            return
        }
        XCTAssertTrue(action.isHittable || action.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "check-reveal", file: file, line: line)
    }

    // Dragging behind a toolbar, menu or confirmation dialog can close the
    // presentation. Wait for the intended action, then perform a real tap.
    func command(_ action: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        visible(action, file: file, line: line)
        XCTAssertTrue(action.isEnabled || action.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                      file: file, line: line)
        action.tap()
    }

    /// The close button can end above the bottom of its navigation bar.
    /// Measure the lowest matching edge, including during sheet transitions.
    /// A missing bar cannot establish that the full row is on screen.
    func sheetContentTop(below button: XCUIElement) -> CGFloat {
        let bars = app.navigationBars.containing(.button, identifier: button.identifier)
        for attempt in 0...4 {
            let elements = bars.allElementsBoundByIndex
            let frames = elements.compactMap { try? $0.snapshot().frame }.filter { !$0.isEmpty }
            if frames.count == elements.count, let edge = frames.map(\.maxY).max(),
               let action = try? button.snapshot().frame, !action.isEmpty,
               frames.contains(where: { $0.intersects(action) }) {
                return max(action.maxY + 12, edge + 2)
            }
            if attempt < 4 { RunLoop.current.run(until: Date.now.addingTimeInterval(0.15)) }
        }
        XCTFail("check-row-snapshot")
        return bounds.maxY
    }

    func reveal(_ item: XCUIElement, up: Bool = false, inspect: Bool = false, centered: Bool = false,
                fieldEditor: Bool = false, requireEnabled: Bool = false, sheetBar: XCUIElement? = nil,
                file: StaticString = #filePath, line: UInt = #line) {
        let inset = bounds.height * 0.14
        var viewport = bounds.insetBy(dx: 0, dy: inset)
        // A sheet has its own navigation controls and no tab bar. The final
        // consent row can be fully visible below the root tab bar's cutoff.
        if let sheetBar { visible(sheetBar, file: file, line: line) }
        var earlier = up
        var missing = 0
        for attempt in 0...16 {
            if let sheetBar {
                let top = sheetContentTop(below: sheetBar)
                let bottom = bounds.maxY - (bounds.height < 750 ? 8 : 36)
                guard top < bottom else {
                    XCTFail("check-row-covered", file: file, line: line)
                    return
                }
                viewport = CGRect(x: bounds.minX, y: top, width: bounds.width, height: bottom - top)
            }
            if item.exists || (attempt == 0 && item.waitForExistence(timeout: 1)) {
                // A row may have been recycled since the existence query.
                // Re-query in place instead of acting on stale geometry.
                guard let snapshot = try? item.snapshot() else {
                    if attempt < 16 { RunLoop.current.run(until: Date.now.addingTimeInterval(0.1)) }
                    continue
                }
                let frame = snapshot.frame
                if !frame.isEmpty {
                    missing = 0
                    earlier = frame.midY < bounds.midY
                    let insideSheet = sheetBar == nil || (frame.minY >= viewport.minY && frame.maxY <= viewport.maxY)
                    let safe = insideSheet && (!fieldEditor || (frame.midY >= viewport.minY && frame.midY < bounds.maxY - 38))
                    if safe && inspect {
                        // Includes disabled actions, labels and warning text.
                        if frame.intersection(viewport).height >= min(32, frame.height),
                           !fieldEditor || unobstructed(frame) { return }
                    } else if safe && (!centered || viewport.contains(CGPoint(x: frame.midX, y: frame.midY))),
                              item.isHittable, unobstructed(frame, sheetBar: sheetBar) {
                        if requireEnabled {
                            XCTAssertTrue(snapshot.isEnabled || item.wait(for: \.isEnabled, toEqual: true, timeout: 8),
                                          file: file, line: line)
                        }
                        return
                    }
                } else {
                    missing += 1
                }
            } else {
                missing += 1
            }
            // With no cell in the accessibility tree there is no direction
            // information. A sheet may restore a different scroll position
            // after typing or closing a nested editor. Search both ways.
            if missing == 8 { earlier.toggle() }
            guard attempt < 16 else { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: earlier ? 0.30 : 0.70))
            let end = start.withOffset(CGVector(dx: 0, dy: bounds.height * (earlier ? 0.4 : -0.4)))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.15)
        }
        XCTFail("check-reveal", file: file, line: line)
    }

    /// Evidence for a short journal result must include its last line.
    /// A reachable button or a partially visible icon is insufficient.
    func frameJournalResult(_ item: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        let bar = app.tabBars.firstMatch
        let navigation = app.navigationBars.firstMatch
        for attempt in 0...4 {
            guard let snapshot = try? item.snapshot(), !snapshot.frame.isEmpty else { break }
            let frame = snapshot.frame
            let top = max(bounds.minY + 80, navigation.exists ? navigation.frame.maxY : bounds.minY) + 4
            let bottom = min(bounds.maxY - 80, bar.exists ? bar.frame.minY : bounds.maxY) - 4
            guard bottom - top >= frame.height else { break }
            if frame.minY >= top && frame.maxY <= bottom { return }
            guard attempt < 4 else { break }
            let offset = (top + bottom) / 2 - frame.midY
            let delta = min(abs(offset) + 10, bounds.height * 0.40)
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.24, dy: offset < 0 ? 0.70 : 0.30))
            let end = start.withOffset(CGVector(dx: 0, dy: offset < 0 ? -delta : delta))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.2)
        }
        XCTFail("check-journal-visibility", file: file, line: line)
    }

    private func unobstructed(_ frame: CGRect, sheetBar: XCUIElement? = nil) -> Bool {
        // The root tab bar may remain in the accessibility tree behind
        // the schedule review. Require the sheet's own navigation control
        // and the entire action inside the previously measured viewport.
        if let sheetBar, sheetBar.identifier == "builder.review.back" {
            return sheetBar.isHittable && bounds.contains(frame) && !app.keyboards.firstMatch.exists
        }
        if frame.midY < bounds.maxY - 125 || app.buttons.matching(NSPredicate(
            format: "identifier IN %@",
            ["editor.cancel", "forms.field.cancel", "forms.entry.cancel", "workspace.transfer.cancel"] as NSArray
        )).count > 0 { return true }
        let bar = app.tabBars.firstMatch
        return !bar.exists || frame.midY <= bar.frame.minY - 8
    }

    func section(_ name: String, up: Bool, fieldEditor: Bool = false,
                 file: StaticString = #filePath, line: UInt = #line) {
        let selector = app.descendants(matching: .any).matching(identifier: "workspace.tabs").firstMatch
        reveal(selector, up: up, inspect: true, fieldEditor: fieldEditor, file: file, line: line)
        if app.segmentedControls.firstMatch.exists {
            let segment = app.segmentedControls.buttons.matching(NSPredicate(format: "label == %@", name)).firstMatch
            command(segment, file: file, line: line)
        } else {
            command(app.buttons["workspace.tabs"].firstMatch, file: file, line: line)
            command(app.buttons[name].firstMatch, file: file, line: line)
        }
    }

    func openPreview(before: () -> Void = {}, after: () -> Void = {},
                     file: StaticString = #filePath, line: UInt = #line) {
        let open = app.buttons["forms.template.preview"].firstMatch
        reveal(open, up: true, centered: true, fieldEditor: true, requireEnabled: true, file: file, line: line)
        let cancel = app.buttons["editor.cancel"].firstMatch
        visible(cancel, file: file, line: line)
        var top: CGFloat { max(bounds.minY + 100, sheetContentTop(below: cancel)) }
        let bottom = bounds.maxY - 40
        for _ in 0..<10 {
            let frame = open.frame
            if frame.minY >= top, frame.maxY <= bottom, open.isHittable { break }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.52))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: frame.minY < top ? 0.66 : 0.38))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        before()
        let target = open.frame
        XCTAssertTrue(target.minY >= top && target.maxY <= bottom && target.height >= 44 &&
                      open.isEnabled && open.isHittable, "check-preview-control", file: file, line: line)
        open.tap()
        let close = app.buttons["forms.preview.close"].firstMatch
        let present = close.waitForExistence(timeout: 12)
        after()
        XCTAssertTrue(present, "check-preview-present", file: file, line: line)
        XCTAssertTrue(close.wait(for: \.isHittable, toEqual: true, timeout: 8),
                      "check-preview-reachable", file: file, line: line)
        XCTAssertTrue(close.isEnabled, file: file, line: line)
        let check = app.buttons["forms.check"].firstMatch
        reveal(check, fieldEditor: true, requireEnabled: true, file: file, line: line)
        XCTAssertTrue(check.isHittable, file: file, line: line)
    }

    func waitForValue(_ text: String, in field: XCUIElement) {
        // A text view may commit its accessibility value a frame after insertion.
        // Observe the original field without tapping or typing the value twice.
        let limit = Date.now.addingTimeInterval(8)
        while (field.value as? String) != text && Date.now < limit {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
    }

    func input(_ id: String?, label: String) -> XCUIElement {
        let match: NSPredicate
        if let id, id.hasPrefix("forms.input.") {
            // Both the editor and the localized label must identify this field.
            match = NSPredicate(format: "identifier == %@ AND label == %@", id, label)
        } else if let id {
            // A search field with the same label can exist behind the filter sheet.
            match = NSPredicate(format: "identifier == %@", id)
        } else {
            match = NSPredicate(format: "label == %@", label)
        }
        let text = NSPredicate(format: "elementType == %d OR elementType == %d",
                               XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)
        let query = NSCompoundPredicate(andPredicateWithSubpredicates: [match, text])
        return app.descendants(matching: .any).matching(query).firstMatch
    }
}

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
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "check-foreground")
        XCTAssertTrue(app.buttons["shift.break.start"].firstMatch.waitForExistence(timeout: 25), "check-work-active")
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
        try openWorkspace(app, restarting: false)
        let flow = WorkspaceJourney(app: app, test: self)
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
    private let viewport: WorkspaceViewport
    private unowned let test: XCTestCase
    private var countID = ""
    private var codeID = ""

    init(app: XCUIApplication, test: XCTestCase) {
        self.app = app
        viewport = WorkspaceViewport(app)
        self.test = test
    }

    func registerEquipment() {
        tap(button("Объекты и категории"))
        for code in ["Q10", "Q20"] {
            tap(button("Добавить объект"))
            let title = input("workspace.item.title", label: "Название")
            reveal(title)
            type("Bench", into: title, evidence: code == "Q10" ? "wsItemReady" : nil,
                 beforeCheck: code == "Q10" ? "wsItemTitle" : nil)
            XCTAssertEqual(title.value as? String, "Bench")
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
            command(button("Из справочника"))
            let warning = app.descendants(matching: .any).matching(identifier: "workspace.record.missingObject").firstMatch
            reveal(warning, inspect: true)
            XCTAssertTrue(warning.label.contains("Выберите объект."))
            XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "workspace.record.missingContent").firstMatch.exists)
            XCTAssertFalse(save.isEnabled)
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
        viewport.frameJournalResult(linked)
        XCTAssertTrue(linked.isHittable)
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
        XCTAssertTrue(shortcut.isEnabled)
        shortcut.tap()
        command(button("Balance"))
        // Two modal transitions follow navigation. On SE the first form
        // action can be below the profile and version rows.
        let check = button("forms.check")
        print("Worktact step WorkspaceUITests.swift:\(#line)")
        if !check.waitForExistence(timeout: 10) { reveal(check) }
        XCTAssertTrue(check.exists, "check-module-open")
        XCTAssertTrue(entrySave.waitForExistence(timeout: 8))
        XCTAssertFalse(entrySave.isEnabled)
        let weight = app.textFields["Weight"].firstMatch
        let batch = app.textFields["Batch"].firstMatch
        reveal(weight, centered: true)
        type("-0,259", into: weight, evidence: "wsInvalidWeight", beforeCheck: "wsWeightTyped")
        let precision = precisionWarning
        reveal(precision, inspect: true)
        capture("wsPrecision")
        enter(batch, "B17")
        // A VoiceOver user navigating by buttons needs to distinguish both
        // actions even with hints disabled. Keep the invalid value intact.
        for name in ["Batch", "Weight"] {
            let clear = app.buttons.matching(NSPredicate(
                format: "label == %@ AND value == %@", "Очистить значение", name
            )).firstMatch
            reveal(clear, towardTop: name == "Weight")
            XCTAssertTrue(clear.isHittable)
            XCTAssertEqual(clear.value as? String, name)
        }
        // The extra digit must not be silently rounded, even when all
        // required fields have an answer.
        XCTAssertFalse(entrySave.isEnabled)
        reveal(weight, towardTop: true, centered: true)
        // Place the insertion point after the extra digit, even when a
        // large text size puts the field's centre inside the number.
        weight.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        let keyboard = app.keyboards.firstMatch
        print("Worktact step WorkspaceUITests.swift:\(#line)")
        XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "check-keyboard")
        weight.typeText(XCUIKeyboardKey.delete.rawValue)
        viewport.waitForValue("-0,25", in: weight)
        XCTAssertEqual(weight.value as? String, "-0,25")
        let done = viewport.keyboardDone()
        visible(done)
        let edge = min(done.frame.minY, keyboard.frame.minY)
        let deadline = Date.now.addingTimeInterval(6)
        let top = entrySave.frame.maxY
        while (weight.frame.maxY > edge || weight.frame.minY < top) && Date.now < deadline {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
        }
        capture("wsSigned")
        XCTAssertTrue(precision.waitForNonExistence(timeout: 8))
        print("Worktact step WorkspaceUITests.swift:\(#line)")
        XCTAssertTrue(entrySave.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-ready")
        XCTAssertGreaterThanOrEqual(weight.frame.minY, top)
        XCTAssertTrue(weight.isHittable, "check-focus")
        XCTAssertLessThanOrEqual(weight.frame.maxY, edge, "check-clearance")
        done.tap()
        XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        reveal(batch)
        XCTAssertEqual(batch.value as? String, "B17")
        XCTAssertTrue(precision.waitForNonExistence(timeout: 8))
        tap(check, towardTop: true)
        let valid = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Значения прошли проверку."
        )).firstMatch
        reveal(valid, inspect: true)
        command(entrySave)
        let shift = button("workspace.record.shift")
        reveal(shift)
        let selected = shift.label + " " + (shift.value as? String ?? "")
        XCTAssertFalse(selected.contains("Вне смены") || selected.contains("Исходная смена"))
        XCTAssertTrue(selected.contains(where: \.isNumber))
        commitOuter()
        let created = row("B17")
        reveal(created)
        XCTAssertTrue(created.label.contains("-0,25 kg") && created.label.contains("Weight"))
        XCTAssertTrue(created.label.contains("Batch"))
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
        XCTAssertTrue(old.label.contains("+0,50 kg") && old.label.contains("Mass"))
        let id = try journalID(old)
        tap(old)
        tap(button("workspace.record.migrate"))
        let retained = app.staticTexts["+0,50 kg"].firstMatch
        reveal(retained, inspect: true)
        let consent = app.switches["workspace.transfer.confirm"].firstMatch
        viewport.reveal(consent, inspect: true, sheetBar: transferCancel)
        capture("wsConsentLocked")
        XCTAssertFalse(consent.isEnabled)
        XCTAssertTrue(transferSave.waitForExistence(timeout: 8))
        XCTAssertFalse(transferSave.isEnabled)
        let batch = app.textFields["Batch"].firstMatch
        enter(batch, "A03", towardTop: true)
        XCTAssertFalse(transferSave.isEnabled)
        toggle(consent, sheetBar: transferCancel, before: "wsConsentBefore", after: "wsConsentChecked")
        XCTAssertEqual(consent.label, "Подтверждаю перенос в новую версию")
        XCTAssertTrue(transferSave.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        capture("wsTransfer")
        command(transferSave)
        XCTAssertTrue(transferCancel.waitForNonExistence(timeout: 15))
        waitForOuterDismissal()
        return id
    }

    func verifyTransferredReading(_ id: UUID) {
        let fresh = row("B17")
        reveal(fresh)
        XCTAssertTrue(fresh.label.contains("-0,25 kg") && fresh.label.contains("Weight"))
        let transferred = row("A03")
        reveal(transferred)
        XCTAssertEqual(transferred.identifier, "workspace.journal.row." + id.uuidString)
        XCTAssertTrue(transferred.label.contains("+0,50 kg") && transferred.label.contains("Balance"))
        XCTAssertTrue(transferred.label.contains("Weight") && transferred.label.contains("Batch"))
        XCTAssertFalse(row("Weighing").exists)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(app.navigationBars["Работа"].firstMatch.waitForExistence(timeout: 8), "check-module-title")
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
        let menu = button("forms.template.move." + countID)
        viewport.reveal(menu, requireEnabled: true)
        XCTAssertTrue(menu.isEnabled)
        XCTAssertEqual(menu.label, "Действия со строкой 2 — Count")
        menu.tap()
        command(button("Выше"))
        reveal(code)
        XCTAssertTrue(count.exists)
        XCTAssertLessThan(count.frame.minY, code.frame.minY)
        XCTAssertEqual(menu.label, "Действия со строкой 1 — Count")
        capture("wsStructure")

        viewport.openPreview(before: { capture("wsPreviewControl") }, after: { capture("wsPreviewSheet") })
        XCTAssertFalse(save.exists && save.isHittable)
        XCTAssertFalse(entrySave.exists)
        XCTAssertFalse(fieldSave.exists)
        let trial = answer(countID, "Count")
        enter(trial, "997")
        reveal(trial)
        XCTAssertEqual(trial.value as? String, "997")
        capture("wsTrial")
        command(button("forms.preview.close"))
        command(button("Закрыть без записи"))
        XCTAssertTrue(button("forms.preview.close").waitForNonExistence(timeout: 8))
        commitOuter()
        reveal(button("workspace.template.fill"))
        section("Журнал")
        let empty = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ OR label == %@", "workspace.journal.empty", "Записей нет"
        )).firstMatch
        reveal(empty, inspect: true)
        XCTAssertEqual(rows.count, 0)
        viewport.frameJournalResult(empty)
        XCTAssertTrue(empty.label.contains("Записей нет"))
        XCTAssertTrue(empty.label.contains("Добавьте запись или измените параметры поиска."))
        capture("wsEmpty")
        section("Шаблоны")
    }

    private func addField(_ name: String, number: Bool) {
        tap(button("forms.template.add"))
        let title = input("forms.field.name", label: "Название поля")
        reveal(title)
        XCTAssertTrue(fieldSave.waitForExistence(timeout: 8))
        XCTAssertFalse(fieldSave.isEnabled)
        type(name, into: title, evidence: number ? nil : "wsFieldEditorKeyboard")
        if number {
            chooseNumber()
            let required = app.switches["forms.field.required"].firstMatch
            toggle(required, before: "wsCountBefore", after: "wsCountChecked")
            XCTAssertEqual(required.label, "Обязательное поле")
        }
        if !number { capture("wsFieldReady") }
        command(fieldSave)
        XCTAssertTrue(title.waitForNonExistence(timeout: 8))
        reveal(button("forms.template.add"), towardTop: true)
    }

    private func chooseNumber() {
        tap(button("forms.field.type"))
        selectFieldKind("Число", in: app)
        XCTAssertTrue(fieldSave.wait(for: \.isEnabled, toEqual: true, timeout: 8))
    }

    func enterRecord(count: String, code: String, underTimer: Bool) {
        tap(button("workspace.template.fill"))
        // The standalone response sheet appears above a journal draft.
        reveal(button("forms.check"))
        XCTAssertTrue(entrySave.waitForExistence(timeout: 8))
        XCTAssertFalse(entrySave.isEnabled)
        let quantity = answer(countID, "Count")
        reveal(quantity)
        XCTAssertNotEqual(quantity.value as? String, "997")
        type(count, into: quantity)
        XCTAssertTrue(entrySave.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        let value = answer(codeID, "Code")
        if underTimer {
            reveal(value)
            value.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "check-keyboard")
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
        command(entrySave)
        let shift = button("workspace.record.shift")
        reveal(shift)
        let selected = shift.label + " " + (shift.value as? String ?? "")
        XCTAssertFalse(selected.contains("Вне смены"))
        XCTAssertFalse(selected.contains("Исходная смена"))
        XCTAssertFalse(selected.replacingOccurrences(of: "Смена", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if underTimer {
            XCTAssertTrue(selected.contains("#"))
            XCTAssertTrue(selected.contains("–"))
            XCTAssertGreaterThanOrEqual(shift.frame.height, 44)
            capture("wsBinding")
            restoreShiftThroughHistory(shift)
            let text = input("workspace.record.text", label: "Текст записи")
            reveal(text, centered: true)
            XCTAssertTrue(text.isEnabled && text.isHittable)
            XCTAssertGreaterThanOrEqual(text.frame.minY, save.frame.maxY)
            XCTAssertLessThanOrEqual(text.frame.maxY, viewport.bounds.maxY)
            XCTAssertEqual(text.label, "Текст записи")
            XCTAssertGreaterThanOrEqual(text.frame.height, 44)
            capture("wsRecordText")
        }
        reveal(button("workspace.record.form"))
        commitOuter()
    }

    private func restoreShiftThroughHistory(_ shift: XCUIElement) {
        // Save the displayed time and reference, never assume the first row is the same shift.
        guard let title = shift.value as? String, title.contains("#") else {
            XCTFail("check-picker-owner")
            return
        }
        command(shift)
        command(button("Вне смены"))
        viewport.waitForValue("Вне смены", in: shift)
        XCTAssertEqual(shift.value as? String, "Вне смены")
        tap(button("workspace.history.shifts"))
        let match = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label == %@", "workspace.history.shift", title
        )).firstMatch
        visible(match)
        capture("wsShiftHistory")
        command(match)
        XCTAssertTrue(match.waitForNonExistence(timeout: 8))
        reveal(shift, towardTop: true)
        viewport.waitForValue(title, in: shift)
        XCTAssertEqual(shift.value as? String, title)
    }

    func reviseTemplate() {
        tap(button("workspace.template.actions", label: "Действия с шаблоном"))
        tap(button("workspace.template.edit", label: "Изменить шаблон"))
        visible(cancel)
        XCTAssertFalse(save.isEnabled)
        // Reusing this ID with a numeric type must not reinterpret the text in v1.
        tap(button("forms.template.field." + codeID))
        chooseNumber()
        command(fieldSave)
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
        let required = app.switches["workspace.checklist.required"].firstMatch
        toggle(required, sheetBar: cancel, before: "wsRequiredBefore", after: "wsRequiredChecked")
        XCTAssertEqual(required.label, "Обязательный пункт 1 — Seal")
        commitOuter()
        startRun()
        let item = app.switches["workspace.run.item"].firstMatch
        toggle(item, towardTop: true, sheetBar: cancel, before: "wsRunBefore", after: "wsRunChecked")
        XCTAssertEqual(item.label, "Обязательный пункт 1 — Seal")
        let complete = button("workspace.run.complete")
        viewport.reveal(complete, inspect: true, sheetBar: cancel)
        XCTAssertTrue(complete.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        viewport.reveal(complete, requireEnabled: true, sheetBar: cancel)
        complete.tap()
        viewport.reveal(button("workspace.run.reopen"), requireEnabled: true, sheetBar: cancel)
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
        viewport.reveal(complete, inspect: true, sheetBar: cancel)
        XCTAssertFalse(complete.isEnabled)
        // Scrolling to the disabled action can leave only the bottom of
        // the switch exposed under the toolbar at accessibility sizes.
        // Restore its full frame for both the first and repeated runs.
        viewport.reveal(item, up: true, centered: true, requireEnabled: true, sheetBar: cancel)
        XCTAssertEqual(item.value as? String, "0")
    }

    func checkHistory() {
        visible(button("workspace.new"))
        reveal(row("808"))
        let old = row("Q52")
        tap(old)
        visible(cancel)
        tap(button("workspace.record.form"))
        reveal(button("forms.check"))
        XCTAssertTrue(entrySave.waitForExistence(timeout: 8))
        XCTAssertFalse(entrySave.isEnabled)
        let number = answer(countID, "Count")
        reveal(number)
        XCTAssertEqual(number.value as? String, "0")
        let code = answer(codeID, "Code")
        reveal(code)
        XCTAssertEqual(code.value as? String, "Q52")
        capture("wsOld")
        command(app.buttons["forms.entry.cancel"])
        reveal(button("workspace.record.form"))
        // Code changed from text to number. A separate transfer may
        // inspect the original but must never silently coerce Q52.
        tap(button("workspace.record.migrate"))
        let warning = app.descendants(matching: .any)
            .matching(identifier: "workspace.transfer.incompatible").firstMatch
        // At accessibility sizes the final value can sit below the root
        // tab bar's cutoff. Require each full label inside the transfer sheet.
        viewport.reveal(warning, inspect: true, sheetBar: transferCancel)
        XCTAssertTrue(transferSave.waitForExistence(timeout: 8))
        XCTAssertFalse(transferSave.isEnabled)
        XCTAssertFalse(app.switches["workspace.transfer.confirm"].firstMatch.exists)
        let preserved = app.staticTexts["Q52"].firstMatch
        viewport.reveal(preserved, inspect: true, sheetBar: transferCancel)
        XCTAssertEqual(preserved.label, "Q52")
        capture("wsIncompatible")
        command(transferCancel)
        reveal(button("workspace.record.form"), towardTop: true)
        command(cancel)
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
        let review = app.alerts.firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        let prepared = review.buttons["Сохранить CSV"].firstMatch
        let dismiss = review.buttons["Отмена"].firstMatch
        visible(prepared)
        visible(dismiss)
        XCTAssertTrue(prepared.isEnabled)
        capture("wsExport")
        // Stop at the app's confirmation. Never open a system save or share destination.
        command(dismiss)
        XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        XCTAssertTrue(prepared.waitForNonExistence(timeout: 8))
        let retry = button("workspace.export")
        reveal(retry)
        XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        command(retry)
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        visible(prepared)
        XCTAssertTrue(prepared.isEnabled)
        command(dismiss)
        XCTAssertTrue(review.waitForNonExistence(timeout: 8))
        XCTAssertTrue(retry.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        reveal(search, towardTop: true)
        XCTAssertEqual(search.value as? String, "Q52")
        reveal(row("Q52"))
        XCTAssertEqual(rows.count, 1)
    }

    func repeatChecklist() {
        section("Чек-листы")
        tap(button("workspace.run.open"))
        visible(cancel)
        let item = app.switches["workspace.run.item"].firstMatch
        viewport.reveal(item, inspect: true, sheetBar: cancel)
        XCTAssertEqual(item.value as? String, "1")
        XCTAssertFalse(item.isEnabled)
        viewport.reveal(button("workspace.run.reopen"), requireEnabled: true, sheetBar: cancel)
        command(cancel)
        waitForOuterDismissal()
        startRun()
        capture("wsRepeat")
        command(cancel)
        command(button("Не сохранять"))
        waitForOuterDismissal()
        reveal(button("workspace.run.open"), towardTop: true)
        XCTAssertEqual(app.buttons.matching(identifier: "workspace.run.open").count, 1)
    }

    private var save: XCUIElement { button("editor.save") }
    private var cancel: XCUIElement { button("editor.cancel") }
    private var precisionWarning: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Слишком много знаков после запятой"
        )).firstMatch
    }

    private var fieldSave: XCUIElement { app.buttons["forms.field.save"] }
    private var entrySave: XCUIElement { app.buttons["forms.entry.save"] }
    private var transferSave: XCUIElement { app.buttons["workspace.transfer.save"] }
    private var transferCancel: XCUIElement { app.buttons["workspace.transfer.cancel"] }

    private func button(_ id: String, label: String? = nil) -> XCUIElement {
        guard let label else { return app.buttons[id].firstMatch }
        return app.buttons.matching(NSPredicate(
            format: "identifier == %@ OR label == %@", id, label
        )).firstMatch
    }

    private func input(_ id: String, label: String) -> XCUIElement {
        viewport.input(id, label: label)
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

    private func section(_ name: String, towardTop: Bool = true, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.section(name, up: towardTop, line: line)
    }

    private func enter(_ field: XCUIElement, _ text: String, towardTop: Bool = false, line: UInt = #line) {
        reveal(field, towardTop: towardTop, line: line)
        type(text, into: field)
    }

    private func type(_ text: String, into field: XCUIElement, evidence: String? = nil, beforeCheck: String? = nil) {
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 8), "check-keyboard")
        field.typeText(text)
        viewport.waitForValue(text, in: field)
        if let beforeCheck { capture(beforeCheck) }
        XCTAssertEqual(field.value as? String, text)
        let keyboard = app.keyboards.firstMatch
        if let evidence {
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8), "check-keyboard")
            let done = viewport.keyboardDone()
            let deadline = Date.now.addingTimeInterval(8)
            // The validation message and keyboard can complete layout in
            // either order. Require both to be clear in the same reading.
            func ready() -> Bool {
                let frame = field.frame
                guard !frame.isEmpty, frame.maxY <= min(done.frame.minY, keyboard.frame.minY) else { return false }
                if evidence == "wsItemReady" { return frame.minY >= save.frame.maxY }
                guard evidence == "wsInvalidWeight" else { return true }
                let warning = precisionWarning
                guard warning.exists else { return false }
                let notice = warning.frame
                return !notice.isEmpty && notice.minY >= entrySave.frame.maxY && notice.maxY <= frame.minY
            }
            while !ready() && Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
            }
            capture(evidence)
            XCTAssertTrue(ready(), "check-clearance")
            if evidence == "wsInvalidWeight" {
                let warning = precisionWarning
                XCTAssertTrue(warning.waitForExistence(timeout: 8))
                XCTAssertGreaterThan(warning.frame.height, 0)
                XCTAssertGreaterThanOrEqual(warning.frame.minY, entrySave.frame.maxY)
                XCTAssertLessThanOrEqual(warning.frame.maxY, field.frame.minY)
            }
            XCTAssertTrue(field.isHittable, "check-focus")
            XCTAssertLessThanOrEqual(field.frame.maxY, min(done.frame.minY, keyboard.frame.minY), "check-clearance")
        }
        if keyboard.exists {
            command(viewport.keyboardDone())
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
    }

    private func toggle(_ item: XCUIElement, towardTop: Bool = false, sheetBar: XCUIElement? = nil,
                        before: String? = nil, after: String? = nil, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.reveal(item, up: towardTop, centered: true, sheetBar: sheetBar, line: line)
        XCTAssertTrue(item.isEnabled && item.isHittable, line: line)
        XCTAssertEqual(item.value as? String, "0", line: line)
        if let before { capture(before) }
        // In a multi-line row the trailing edge of the label is not
        // necessarily the switch. Use its native accessibility activation.
        item.tap()
        viewport.waitForValue("1", in: item)
        if let after { capture(after) }
        XCTAssertEqual(item.value as? String, "1", "check-switch-state", line: line)
    }

    private func commitOuter() {
        command(save)
        waitForOuterDismissal()
    }

    private func waitForOuterDismissal() {
        // The save button alone also disappears during an in-flight write.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 15))
    }

    private func visible(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.visible(element, file: file, line: line)
    }

    private func command(_ action: XCUIElement, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.command(action, line: line)
    }

    private func tap(_ element: XCUIElement, towardTop: Bool = false,
                     file: StaticString = #filePath, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.reveal(element, up: towardTop, requireEnabled: true, file: file, line: line)
        element.tap()
    }

    private func reveal(_ element: XCUIElement, towardTop: Bool = false, inspect: Bool = false,
                        centered: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        print("Worktact step WorkspaceUITests.swift:\(line)")
        viewport.reveal(element, up: towardTop, inspect: inspect, centered: centered, file: file, line: line)
    }

    private func capture(_ name: String) {
        let evidence = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        evidence.name = "synthetic-" + name
        evidence.lifetime = .keepAlways
        test.add(evidence)
    }
}
