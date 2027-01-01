import XCTest

final class FoundationUITests: XCTestCase {
    @MainActor
    func testFirstWeekdayPersistsAndReturnsToSystemOrder() {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_GB" : "ru_RU"]
            func openWeek() {
                let more = app.tabBars.buttons[english ? "More" : "Ещё"]
                XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 15))
                more.tap()
                let entry = app.buttons["settings.week"]
                reveal(entry, in: app)
                XCTAssertEqual(entry.label, english ? "First day of the week" : "Первый день недели")
                entry.tap()
            }
            func selected(_ id: String, _ expected: Bool, up: Bool = false) {
                let button = app.buttons["calendar.week." + id]
                WorkspaceViewport(app).reveal(button, up: up, centered: id != "system")
                XCTAssertTrue(button.wait(for: \.isSelected, toEqual: expected, timeout: 10))
                checkTarget(button)
            }
            func order() -> [String] {
                let viewport = WorkspaceViewport(app)
                let preview = app.staticTexts["calendar.week.preview"]
                viewport.reveal(preview, inspect: true)
                viewport.frameJournalResult(preview)
                let labels = preview.label.components(separatedBy: " · ")
                XCTAssertEqual(Set(labels).count, 7)
                XCTAssertEqual(labels.count, 7)
                return labels
            }
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: english ? "en_GB" : "ru_RU")
            let names = calendar.standaloneWeekdaySymbols
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "check-foreground")
            openWeek()
            selected("system", true)
            let initial = order()
            if let first = initial.first, let index = names.firstIndex(of: first) {
                XCTAssertEqual(initial, (0..<7).map { names[($0 + index) % 7] })
            } else {
                XCTFail("check-reveal")
            }
            selected("4", false, up: true)
            let day = app.buttons["calendar.week.4"]
            let name = day.label
            XCTAssertEqual(name.lowercased(), english ? "wednesday" : "среда")
            day.tap()
            selected("4", true)
            relaunch(app)
            openWeek()
            selected("system", false)
            selected("4", true)
            let labels = order()
            XCTAssertEqual(labels.first, name)
            XCTAssertEqual(labels, [3, 4, 5, 6, 0, 1, 2].map { names[$0] })
            capture(app, english ? "weekStartEN" : "weekStartRU")
            selected("system", false, up: true)
            app.buttons["calendar.week.system"].tap()
            selected("system", true)
            relaunch(app)
            openWeek()
            selected("system", true)
            selected("4", false)
            XCTAssertEqual(order(), initial)
            app.terminate()
        }
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "synthetic-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func checkTarget(_ element: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        // Measure the final accessibility frame, including the sheet transition.
        var frame = element.frame
        for _ in 0..<8 where frame.width < 44 || frame.height < 44 {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
            frame = element.frame
        }
        XCTAssertGreaterThanOrEqual(frame.width, 44, "check-target-width", file: file, line: line)
        XCTAssertGreaterThanOrEqual(frame.height, 44, "check-target-height", file: file, line: line)
    }

    @MainActor
    private func checkWelcome(in app: XCUIApplication) {
        let bar = app.tabBars.firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        for key in ["create.profile", "restore.backup"] {
            let action = app.buttons[key]
            XCTAssertTrue(action.waitForExistence(timeout: 5))
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 5))
            checkTarget(action)
            XCTAssertTrue(action.isHittable)
            XCTAssertLessThanOrEqual(action.frame.maxY, bar.frame.minY)
        }
    }

    @MainActor
    private func reveal(_ element: XCUIElement, in app: XCUIApplication, check: String = "check-reveal",
                        file: StaticString = #filePath, line: UInt = #line) {
        // A full-speed swipe can skip a whole section on SE, especially
        // when the next row is taller than the visible area of the form.
        let bounds = app.frame
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.32))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        for _ in 0..<12 {
            let exists = element.waitForExistence(timeout: 1)
            if exists, element.isHittable { return }
            let rect = exists ? element.frame : .zero
            let above = !rect.isEmpty && rect.midY < bounds.midY
            let from = above ? top : bottom
            from.press(forDuration: 0.05, thenDragTo: above ? bottom : top,
                       withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(element.isHittable, check, file: file, line: line)
    }

    @MainActor
    private func relaunch(_ app: XCUIApplication) {
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "check-terminated")
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "check-foreground")
    }

    @MainActor
    private func switchModule(_ id: String, tab: String, enabled: Bool, in app: XCUIApplication) {
        let screen = app.tabBars.buttons[tab]
        let control = app.switches["module." + id].firstMatch
        if enabled {
            reveal(control, in: app)
        } else {
            for _ in 0..<4 {
                if control.waitForExistence(timeout: 1), control.isHittable { break }
                app.swipeDown()
            }
            XCTAssertTrue(control.isHittable)
        }
        XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        XCTAssertEqual(screen.exists, !enabled)
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        if enabled {
            XCTAssertTrue(screen.waitForExistence(timeout: 6))
        } else {
            XCTAssertTrue(screen.waitForNonExistence(timeout: 6))
        }
    }

    @MainActor
    private func enterSampleName(in app: XCUIApplication) {
        let field = openNameField(in: app)
        field.typeText("Sample")
        WorkspaceViewport(app).waitForValue("Sample", in: field)
        XCTAssertEqual(field.value as? String, "Sample")
    }

    @MainActor
    private func openNameField(in app: XCUIApplication, id: String? = nil) -> XCUIElement {
        let field = app.descendants(matching: .any).matching(NSPredicate(
            format: "%K == %@ AND (elementType == %d OR elementType == %d)",
            id == nil ? "label" : "identifier", id ?? "Название",
            XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue
        )).firstMatch
        if id != nil { reveal(field, in: app) }
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-editor-focus")
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 12), "check-editor-keyboard")
        if id != nil {
            // The editor moves the focused field when the keyboard appears.
            // Wait for its actual position before sending text to the control.
            let done = WorkspaceViewport(app).keyboardDone()
            let deadline = Date.now.addingTimeInterval(8)
            while field.frame.maxY > min(done.frame.minY, keyboard.frame.minY) && Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
            }
            XCTAssertTrue(field.isHittable, "check-editor-focus")
            XCTAssertLessThanOrEqual(field.frame.maxY, min(done.frame.minY, keyboard.frame.minY), "check-editor-clearance")
        }
        return field
    }

    @MainActor
    func testDismissDraftAndChangeAppearance() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let create = app.buttons["create.profile"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        XCTAssertTrue(create.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-create")
        reveal(create, in: app)
        create.tap()
        let field = openNameField(in: app)
        field.typeText("Draft")
        WorkspaceViewport(app).waitForValue("Draft", in: field)
        XCTAssertEqual(field.value as? String, "Draft")
        XCTAssertTrue(app.buttons["editor.save"].wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-draft")
        tapAction("editor.cancel", in: app)
        let discard = app.buttons["Не сохранять"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        let resume = app.buttons["Продолжить редактирование"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        func checkExit(_ option: XCUIElement, line: UInt = #line) {
            XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 8), line: line)
            checkTarget(option, line: line)
            XCTAssertTrue(app.frame.contains(option.frame), line: line)
        }
        checkExit(app.buttons["editor.exit.save"].firstMatch)
        checkExit(resume)
        checkExit(discard)
        capture(app, "discard")
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-resume")
        resume.tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 8), "check-resumed")
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Draft")
        tapAction("editor.cancel", in: app)
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        XCTAssertTrue(discard.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-discard")
        discard.tap()
        XCTAssertTrue(app.buttons["editor.cancel"].waitForNonExistence(timeout: 10), "check-dismissed")
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["profiles.menu"].exists)
        app.tabBars.buttons["Ещё"].tap()
        let appearance = app.buttons["settings.appearance"]
        reveal(appearance, in: app)
        XCTAssertTrue(appearance.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-appearance")
        appearance.tap()
        for key in ["dark", "light", "system"] {
            let option = app.buttons["theme." + key]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertTrue(option.wait(for: \.isSelected, toEqual: true, timeout: 5))
            capture(app, key)
            if key == "dark" {
                // Preserve the transition frame. Also inspect an independent
                // cold launch into the same store with the saved appearance.
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "check-terminated")
                app.launch()
                XCTAssertTrue(create.waitForExistence(timeout: 25))
                XCTAssertFalse(app.buttons["profiles.menu"].exists)
                let more = app.tabBars.buttons["Ещё"].firstMatch
                XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 12))
                more.tap()
                XCTAssertTrue(more.wait(for: \.isSelected, toEqual: true, timeout: 12))
                reveal(appearance, in: app)
                XCTAssertTrue(appearance.wait(for: \.isHittable, toEqual: true, timeout: 8))
                appearance.tap()
                let restored = app.buttons["theme.dark"].firstMatch
                XCTAssertTrue(restored.waitForExistence(timeout: 10))
                XCTAssertTrue(restored.wait(for: \.isSelected, toEqual: true, timeout: 8))
                XCTAssertTrue(more.isSelected)
                capture(app, "darkRestored")
            }
        }
    }

    @MainActor
    func testSaveOnExitPersistsTheDraftAcrossRelaunch() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        tapAction("create.profile", in: app)
        let name = openNameField(in: app)
        name.typeText(" ")
        WorkspaceViewport(app).waitForValue(" ", in: name)
        XCTAssertEqual(name.value as? String, " ")
        XCTAssertFalse(app.buttons["editor.save"].isEnabled)
        tapAction("editor.cancel", in: app)
        let save = app.buttons["editor.exit.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        let resume = app.buttons["Продолжить редактирование"].firstMatch
        XCTAssertTrue(resume.wait(for: \.isHittable, toEqual: true, timeout: 8))
        let issue = app.staticTexts["editor.exit.issue"].firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 8))
        XCTAssertEqual(issue.label, "Введите название")
        capture(app, "exitInvalid")
        resume.tap()
        XCTAssertTrue(resume.waitForNonExistence(timeout: 8))
        let resumed = openNameField(in: app)
        XCTAssertEqual(resumed.value as? String, " ")
        resumed.typeText(XCUIKeyboardKey.delete.rawValue)
        resumed.typeText("Sample")
        WorkspaceViewport(app).waitForValue("Sample", in: resumed)
        XCTAssertEqual(resumed.value as? String, "Sample")
        XCTAssertTrue(app.buttons["editor.save"].wait(for: \.isEnabled, toEqual: true, timeout: 8))
        tapAction("editor.cancel", in: app)
        XCTAssertTrue(save.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(save.label, "Сохранить")
        XCTAssertTrue(app.buttons["Не сохранять"].exists)
        XCTAssertTrue(app.buttons["Продолжить редактирование"].exists)
        save.tap()
        XCTAssertTrue(app.buttons["editor.cancel"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["profiles.menu"].waitForExistence(timeout: 15))
        relaunch(app)
        XCTAssertTrue(app.buttons["profiles.menu"].waitForExistence(timeout: 15))
        let profile = app.buttons["profiles.menu"].firstMatch
        XCTAssertTrue(profile.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-profile-ready")
        XCTAssertTrue(profile.label.contains("Sample"))
        capture(app, "exitRestored")
    }

    @MainActor
    func testEnglishAndCardControls() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_GB"]
        app.launch()
        let create = app.buttons["create.profile"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        XCTAssertEqual(create.label, "Create profile")
        checkTarget(create)
        checkWelcome(in: app)
        capture(app, "english")
        app.tabBars.buttons["More"].tap()
        let cards = app.buttons["settings.cards"]
        reveal(cards, in: app)
        XCTAssertEqual(cards.label, "Today cards")
        cards.tap()
        let down = app.buttons["move.down.progress"]
        XCTAssertTrue(down.waitForExistence(timeout: 5))
        XCTAssertEqual(down.label, "Move down — Shift progress")
        let up = app.buttons["move.up.progress"]
        XCTAssertEqual(up.label, "Move up — Shift progress")
        XCTAssertFalse(up.isEnabled)
        XCTAssertTrue(down.isEnabled)
        checkTarget(down)
        down.tap()
        XCTAssertTrue(up.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        XCTAssertTrue(down.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        XCTAssertFalse(app.buttons["move.up.rest"].isEnabled)
        XCTAssertEqual(app.buttons["move.up.rest"].label, "Move up — Breaks")
        XCTAssertEqual(app.buttons["move.down.rest"].label, "Move down — Breaks")
        capture(app, "cards")
        let last = app.buttons["move.down.mascot"]
        if !last.exists { app.swipeUp() }
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertFalse(last.isEnabled)
    }

    @MainActor
    private func syntheticProfile() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let create = app.buttons["create.profile"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        checkWelcome(in: app)
        create.tap()
        enterSampleName(in: app)
        let save = app.buttons["editor.save"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        save.tap()
        XCTAssertTrue(app.buttons["profiles.menu"].waitForExistence(timeout: 15))
        return app
    }

    @MainActor
    private func tapAction(_ name: String, in app: XCUIApplication, check: String = "check-reveal") {
        let button = app.buttons[name].firstMatch
        reveal(button, in: app, check: check)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 10), check)
        button.tap()
    }

    @MainActor
    private func exposeShift(_ row: XCUIElement, in app: XCUIApplication) {
        // A small visible edge can be hittable under the translucent navigation
        // bar even though the center of the row is covered. Scroll the actual
        // list into view, leaving a full tap target clear of both system bars.
        let bounds = app.frame
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.34))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.63))
        for _ in 0..<12 {
            let rect = row.frame
            let above = rect.isEmpty || rect.midY < bounds.minY + bounds.height * 0.29
            if !above, rect.midY < bounds.minY + bounds.height * 0.75, row.isHittable {
                checkTarget(row)
                return
            }
            let start = above ? upper : lower
            start.press(forDuration: 0.05, thenDragTo: above ? lower : upper,
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("check-choice-viewport")
    }

    @MainActor
    private func checkOwner(_ action: XCUIElement, _ expected: String, excluding other: String,
                            line: UInt = #line) {
        XCTAssertTrue(action.waitForExistence(timeout: 10), line: line)
        let label = action.label + " " + (action.value as? String ?? "")
        XCTAssertTrue(label.contains(expected), "check-action-owner", line: line)
        XCTAssertFalse(label.contains(other), "check-action-owner", line: line)
    }

    @MainActor
    func testNumberedOwnersStayDistinctWhenProgressIsHidden() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-OverlappingSamples",
                               "-NumberedOwners", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        let rows = app.buttons.matching(identifier: "shift.select")
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 25))
        XCTAssertEqual(rows.count, 3)
        let labels = (0..<3).map { rows.element(boundBy: $0).label }
        for (index, label) in labels.enumerated() {
            XCTAssertTrue(label.hasPrefix("№ " + String(index + 1) + " · "), "check-action-owner")
        }
        let duplicate = labels.filter { $0.hasSuffix("· Sample") }
        XCTAssertEqual(duplicate.count, 2)
        XCTAssertEqual(labels.filter { $0.hasSuffix("· Sample · № 1") }.count, 1)
        func showEntireAction(_ action: XCUIElement) {
            reveal(action, in: app)
            checkTarget(action)
            for _ in 0..<12 {
                let bar = app.navigationBars.firstMatch
                let top = bar.exists ? bar.frame.maxY : app.frame.minY + 64
                let bottom = app.tabBars.firstMatch.frame.minY
                let frame = action.frame
                if frame.minY >= top, frame.maxY <= bottom, action.isHittable { return }
                let down = frame.minY < top
                let middle = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: 0.53))
                let target = app.coordinate(withNormalizedOffset: CGVector(dx: 0.48, dy: down ? 0.68 : 0.38))
                middle.press(forDuration: 0.06, thenDragTo: target, withVelocity: .slow, thenHoldForDuration: 0.12)
            }
            XCTFail("check-choice-viewport")
        }

        func choose(_ label: String) {
            let row = rows.matching(NSPredicate(format: "label == %@", label)).firstMatch
            exposeShift(row, in: app)
            row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            XCTAssertTrue(row.wait(for: \.isSelected, toEqual: true, timeout: 15), "check-action-owner")
        }

        XCTAssertFalse(app.buttons["shift.break.start"].exists)
        let start = app.buttons["shift.break.start"]
        let end = app.buttons["shift.break.end"]
        guard let literal = labels.first(where: { $0.hasSuffix("· Sample · № 1") }) else {
            XCTFail("check-action-owner")
            return
        }
        choose(literal)
        checkOwner(start, literal, excluding: duplicate[0])
        showEntireAction(start)
        capture(app, "numberedLiteral")
        choose(duplicate[0])
        capture(app, "numberedChoice")
        showEntireAction(start)
        checkOwner(start, duplicate[0], excluding: duplicate[1])
        checkOwner(app.buttons["shift.finish"], duplicate[0], excluding: duplicate[1])
        tapAction("shift.break.start", in: app)
        showEntireAction(end)
        checkOwner(end, duplicate[0], excluding: duplicate[1])
        capture(app, "numberedRest")
        let finish = reviewFinish(in: app, owner: duplicate[0], resting: true)
        capture(app, "finishRest")
        finish.cancel.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 8))
        showEntireAction(end)
        checkOwner(end, duplicate[0], excluding: duplicate[1])
        XCTAssertFalse(start.exists)
        relaunch(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 25))
        XCTAssertEqual((0..<3).map { rows.element(boundBy: $0).label }, labels)
        choose(duplicate[1])
        checkOwner(start, duplicate[1], excluding: duplicate[0])
        XCTAssertFalse(end.exists)
        choose(duplicate[0])
        checkOwner(end, duplicate[0], excluding: duplicate[1])
        showEntireAction(end)
        tapAction("shift.break.end", in: app)
        XCTAssertTrue(end.waitForNonExistence(timeout: 15))
        showEntireAction(start)
        checkOwner(start, duplicate[0], excluding: duplicate[1])
        capture(app, "numberedResumed")
        relaunch(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 25))
        XCTAssertEqual((0..<3).map { rows.element(boundBy: $0).label }, labels)
        choose(duplicate[0])
        checkOwner(start, duplicate[0], excluding: duplicate[1])
        XCTAssertFalse(end.exists)

        func verifyEntry(_ index: Int, evidence: String) {
            let action = app.buttons["today.entry.new"].firstMatch
            showEntireAction(action)
            checkOwner(action, duplicate[index], excluding: duplicate[1 - index])
            let heading = app.staticTexts["today.entry.owner"].firstMatch
            XCTAssertTrue(heading.waitForExistence(timeout: 8), "check-action-owner")
            XCTAssertEqual(heading.label, duplicate[index], "check-action-owner")
            XCTAssertGreaterThanOrEqual(heading.frame.minY, app.navigationBars.firstMatch.frame.maxY)
            capture(app, evidence)
        }
        verifyEntry(0, evidence: "numberedEntryFirst")
        relaunch(app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 25))
        choose(duplicate[1])
        verifyEntry(1, evidence: "numberedEntrySecond")
    }

    @MainActor
    func testConcurrentWorkNeedsExplicitTarget() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-OverlappingSamples",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let choices = app.buttons.matching(identifier: "shift.select")
        let first = choices.matching(NSPredicate(format: "label == %@", "Sample A")).firstMatch
        let second = choices.matching(NSPredicate(format: "label == %@", "Sample B")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        XCTAssertEqual(choices.count, 2)
        XCTAssertFalse(app.buttons["shift.break.start"].exists)
        XCTAssertFalse(app.buttons["shift.finish"].exists)
        capture(app, "multiple")
        exposeShift(first, in: app)
        first.tap()
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 15), "check-select-a")
        XCTAssertFalse(second.isSelected)
        capture(app, "targetA")
        let start = app.buttons["shift.break.start"]
        reveal(start, in: app)
        checkOwner(start, "Sample A", excluding: "Sample B")
        capture(app, "actionA")
        tapAction("shift.break.start", in: app)
        let stop = app.buttons["shift.break.end"]
        XCTAssertTrue(stop.waitForExistence(timeout: 20), "check-break-a")
        reveal(stop, in: app)
        checkOwner(stop, "Sample A", excluding: "Sample B")
        checkOwner(app.buttons["shift.details"], "Sample A", excluding: "Sample B")
        checkOwner(app.buttons["shift.finish"], "Sample A", excluding: "Sample B")
        capture(app, "restTarget")
        exposeShift(second, in: app)
        XCTAssertTrue(second.wait(for: \.isEnabled, toEqual: true, timeout: 10), "check-ready-b")
        capture(app, "readyB")
        second.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let switched = second.wait(for: \.isSelected, toEqual: true, timeout: 15)
        capture(app, "afterB")
        XCTAssertTrue(switched, "check-select-b")
        XCTAssertFalse(first.isSelected)
        XCTAssertTrue(app.buttons["shift.break.start"].waitForExistence(timeout: 15), "check-work-b")
        XCTAssertFalse(app.buttons["shift.break.end"].exists)
        capture(app, "selected")
        checkOwner(start, "Sample B", excluding: "Sample A")
        checkOwner(app.buttons["shift.finish"], "Sample B", excluding: "Sample A")
        exposeShift(first, in: app)
        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        XCTAssertTrue(first.wait(for: \.isSelected, toEqual: true, timeout: 15), "check-return-a")
        XCTAssertTrue(stop.waitForExistence(timeout: 15), "check-rest-a")
        XCTAssertFalse(second.isSelected)
        XCTAssertFalse(app.buttons["shift.break.start"].exists)
        checkOwner(stop, "Sample A", excluding: "Sample B")
        capture(app, "returnedA")
    }

    @MainActor
    private func reviewFinish(in app: XCUIApplication, owner: String, resting: Bool)
        -> (confirm: XCUIElement, cancel: XCUIElement) {
        tapAction("shift.finish", in: app)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        let title = resting ? "Завершить смену с открытым перерывом?" : "Завершить смену?"
        XCTAssertTrue(alert.staticTexts[title].firstMatch.exists)
        let message = alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", owner)).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 8), "check-action-owner")
        XCTAssertTrue(message.label.contains("Время окончания зафиксировано при нажатии кнопки."))
        if resting {
            let text = message.label
            XCTAssertTrue(text.contains("Время окончания перерыва нужно будет указать вручную."))
            let preceding = text.components(separatedBy: "Время окончания зафиксировано при нажатии кнопки.")
            XCTAssertTrue(preceding.first?.contains("До этого итог рабочих часов не определён.") == true)
        }
        let confirm = alert.buttons.matching(NSPredicate(
            format: "identifier == %@ OR (label == %@ AND identifier != %@)",
            "shift.confirm", "Завершить смену", "shift.finish")).firstMatch
        let cancel = alert.buttons["Отмена"].firstMatch
        for action in [confirm, cancel] {
            XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertTrue(action.isEnabled)
            XCTAssertTrue(app.frame.contains(action.frame))
            XCTAssertGreaterThanOrEqual(action.frame.height, 44, "check-target-height")
        }
        return (confirm, cancel)
    }

    @MainActor
    func testManualWorkRestRestartAndEnd() {
        let app = syntheticProfile()
        XCTAssertFalse(app.tabBars.buttons["График"].exists)
        tapAction("shift.start", in: app)
        XCTAssertTrue(app.buttons["shift.break.start"].waitForExistence(timeout: 12))
        capture(app, "active")
        tapAction("shift.break.start", in: app)
        XCTAssertTrue(app.buttons["shift.break.end"].waitForExistence(timeout: 12))
        relaunch(app)
        XCTAssertTrue(app.buttons["shift.break.end"].waitForExistence(timeout: 15))
        capture(app, "break")
        tapAction("shift.break.end", in: app)
        XCTAssertTrue(app.buttons["shift.break.start"].waitForExistence(timeout: 12))
        let first = reviewFinish(in: app, owner: "Sample", resting: false)
        capture(app, "finish")
        first.cancel.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 8))
        XCTAssertTrue(app.buttons["shift.break.start"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.buttons["shift.summary"].exists)
        let second = reviewFinish(in: app, owner: "Sample", resting: false)
        capture(app, "finishAgain")
        second.confirm.tap()
        XCTAssertTrue(app.buttons["shift.summary"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["shift.break.end"].exists)
        app.swipeDown()
        capture(app, "completed")
        tapAction("shift.summary", in: app)
        XCTAssertTrue(app.buttons["shift.close"].waitForExistence(timeout: 10))
        capture(app, "totals")
        reveal(app.buttons["shift.break.add"], in: app)
        capture(app, "summary")
        app.buttons["shift.close"].tap()
        tapAction("work.history", in: app)
        let record = app.buttons["history.shift"].firstMatch
        reveal(record, in: app)
        capture(app, "history")
        record.tap()
        reveal(app.buttons["shift.correct"], in: app)
        app.buttons["shift.correct"].tap()
        let save = app.buttons["shift.editor.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        XCTAssertFalse(save.isEnabled)
        capture(app, "correction")
    }

    @MainActor
    func testSplitTypeOnSecondDayAndExplicitConsent() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-EmptyCalendar",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let schedule = app.tabBars.buttons["График"]
        XCTAssertTrue(schedule.waitForExistence(timeout: 20))
        schedule.tap()
        tapAction("calendar.builder", in: app)
        tapAction("builder.addDay", in: app)
        let day = app.buttons["builder.day.1"].firstMatch
        reveal(day, in: app)
        XCTAssertTrue(day.wait(for: \.isSelected, toEqual: true, timeout: 8), "check-selected-day")
        capture(app, "custom")
        tapAction("builder.newType", in: app, check: "check-type-create")
        let save = app.buttons["editor.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        let field = openNameField(in: app, id: "builder.type.name")
        field.typeText("Split")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        capture(app, "typeInput")
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = WorkspaceViewport(app).keyboardDone()
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-type-done")
            XCTAssertLessThanOrEqual(field.frame.maxY, done.frame.minY, "check-type-clearance")
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8), "check-type-keyboard")
        }
        XCTAssertEqual(field.value as? String, "Split")
        let addPeriod = app.buttons["builder.type.addPeriod"].firstMatch
        let viewport = WorkspaceViewport(app)
        let firstRange = app.descendants(matching: .any)["builder.type.range.0"].firstMatch
        viewport.reveal(firstRange, inspect: true, sheetBar: save)
        let originalHours = firstRange.label
        XCTAssertFalse(originalHours.isEmpty)
        viewport.reveal(addPeriod, requireEnabled: true, sheetBar: save)
        XCTAssertTrue(addPeriod.isEnabled)
        capture(app, "typeBase")
        addPeriod.tap()
        let offset = app.textFields["builder.type.offset.1"].firstMatch
        viewport.reveal(offset, requireEnabled: true, sheetBar: save)
        XCTAssertEqual(offset.value as? String, "0")
        capture(app, "split")
        let removeSecond = app.buttons["builder.type.remove.1"].firstMatch
        let secondRange = app.descendants(matching: .any)["builder.type.range.1"].firstMatch
        viewport.reveal(secondRange, inspect: true, sheetBar: save)
        XCTAssertFalse(secondRange.label.isEmpty)
        XCTAssertNotEqual(secondRange.label, originalHours)
        viewport.reveal(removeSecond, requireEnabled: true, sheetBar: save)
        XCTAssertEqual(removeSecond.label, "Убрать интервал 2")
        removeSecond.tap()
        let alert = app.alerts.firstMatch
        let question = alert.staticTexts["Убрать интервал 2?"].firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 8))
        capture(app, "splitRemove")
        viewport.command(alert.buttons["Отмена"].firstMatch)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        viewport.reveal(offset, up: true, requireEnabled: true, sheetBar: save)
        XCTAssertEqual(offset.value as? String, "0")
        viewport.reveal(removeSecond, requireEnabled: true, sheetBar: save)
        removeSecond.tap()
        XCTAssertTrue(question.waitForExistence(timeout: 8))
        let remove = alert.buttons["Убрать"].firstMatch
        XCTAssertTrue(remove.wait(for: \.isHittable, toEqual: true, timeout: 8))
        remove.tap()
        XCTAssertTrue(question.waitForNonExistence(timeout: 8))
        XCTAssertTrue(offset.waitForNonExistence(timeout: 8))
        let remaining = app.textFields["builder.type.offset.0"].firstMatch
        viewport.reveal(remaining, up: true, requireEnabled: true, sheetBar: save)
        XCTAssertEqual(remaining.value as? String, "0")
        viewport.reveal(firstRange, inspect: true, sheetBar: save)
        XCTAssertEqual(firstRange.label, originalHours)
        capture(app, "splitRemaining")
        viewport.reveal(addPeriod, requireEnabled: true, sheetBar: save)
        addPeriod.tap()
        viewport.reveal(offset, requireEnabled: true, sheetBar: save)
        XCTAssertEqual(offset.value as? String, "0")
        XCTAssertTrue(save.isEnabled)
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 10))
        tapAction("builder.save", in: app)
        let confirm = app.buttons["builder.confirm"].firstMatch
        reveal(confirm, in: app)
        XCTAssertTrue(confirm.isEnabled)
        capture(app, "apply")
        viewport.reveal(confirm, requireEnabled: true, sheetBar: app.buttons["builder.review.back"].firstMatch)
        XCTAssertEqual(confirm.label, "Применить график")
        capture(app, "applyControl")
        confirm.tap()
        XCTAssertTrue(app.buttons["builder.save"].waitForNonExistence(timeout: 15))
        tapAction("calendar.auto", in: app)
        let toggle = app.switches["auto.confirm"].firstMatch
        reveal(toggle, in: app)
        XCTAssertFalse(save.isEnabled)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        capture(app, "consent")
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 12))
        relaunch(app)
        XCTAssertTrue(app.buttons["profiles.menu"].waitForExistence(timeout: 18))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Split"))
            .firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["shift.finish"].exists)
        capture(app, "upcoming")
        let parts = app.descendants(matching: .any).matching(identifier: "shift.upcoming.part")
        let later = parts.element(boundBy: 1)
        XCTAssertTrue(later.waitForExistence(timeout: 8))
        XCTAssertEqual(parts.count, 2)
        reveal(app.buttons["work.history"].firstMatch, in: app)
        reveal(later, in: app)
        XCTAssertTrue(later.label.contains("Split"))
        capture(app, "intervals")
        schedule.tap()
        tapAction("calendar.auto", in: app)
        reveal(app.switches["auto.disable"].firstMatch, in: app)
        XCTAssertFalse(app.switches["auto.confirm"].exists)
    }

    @MainActor
    func testScheduleDraftReviewApplyAndRelaunch() {
        let app = syntheticProfile()
        app.tabBars.buttons["Ещё"].tap()
        switchModule("schedule", tab: "График", enabled: true, in: app)
        app.tabBars.buttons["График"].tap()
        tapAction("calendar.builder", in: app)
        tapAction("builder.example.22", in: app)
        let save = app.buttons["builder.save"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        capture(app, "builder")
        reveal(app.staticTexts["builder.preview.heading"].firstMatch, in: app)
        let previewDay = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "builder.preview.day.")).firstMatch
        reveal(previewDay, in: app)
        capture(app, "projection")
        save.tap()
        let confirm = app.buttons["builder.confirm"].firstMatch
        for _ in 0..<9 {
            if confirm.waitForExistence(timeout: 1), confirm.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(confirm.isHittable)
        XCTAssertTrue(confirm.isEnabled)
        capture(app, "review")
        WorkspaceViewport(app).reveal(confirm, requireEnabled: true, sheetBar: app.buttons["builder.review.back"].firstMatch)
        XCTAssertEqual(confirm.label, "Применить график")
        capture(app, "reviewControl")
        confirm.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: 12))
        XCTAssertTrue(app.buttons["calendar.builder"].waitForExistence(timeout: 12))
        relaunch(app)
        XCTAssertTrue(app.tabBars.buttons["График"].waitForExistence(timeout: 15))
        app.tabBars.buttons["График"].tap()
        XCTAssertTrue(app.buttons["calendar.builder"].wait(for: \.isEnabled, toEqual: true, timeout: 12))
        capture(app, "calendar")
        let days = app.buttons["calendar.days"].firstMatch
        let compact = app.frame.width <= 375
        if compact {
            reveal(days, in: app, check: "check-month-picker")
            days.tap()
            let secondDay = app.buttons["calendar.day.2"].firstMatch
            reveal(secondDay, in: app, check: "check-month-day")
            checkTarget(secondDay)
        } else {
            reveal(app.buttons["calendar.extra"], in: app)
        }
        capture(app, "monthDetail")
        if compact {
            reveal(days, in: app, check: "check-month-picker")
            days.tap()
        }
        reveal(app.buttons["calendar.extra"], in: app)

        // Every date in the next month is covered by the saved 2/2 cycle,
        // including when this run starts on the last day of a month.
        app.swipeDown()
        let nextMonth = app.buttons["calendar.next"].firstMatch
        reveal(nextMonth, in: app, check: "check-next-month")
        nextMonth.tap()
        if compact {
            reveal(days, in: app, check: "check-month-picker")
            days.tap()
        }
        let sample = (1...4).map { app.buttons["calendar.day." + String($0)].firstMatch }
        reveal(sample[1], in: app, check: "check-next-days")
        let labels = sample.map { $0.label + " " + ($0.value as? String ?? "") }
        XCTAssertTrue(labels.contains { $0.contains("Выходной") }, "check-rest-date")
        XCTAssertTrue(labels.contains { $0.contains("Дневная") }, "check-work-date")
        capture(app, "cycleMonth")
    }

    @MainActor
    func testUnencryptedBackupWarnsBeforeChoosingADestination() {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-Editors",
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_US" : "ru_RU"]
            app.launch()
            let more = app.tabBars.buttons[english ? "More" : "Ещё"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 20))
            more.tap()
            tapAction("settings.backup", in: app)
            let export = app.buttons["backup.export"].firstMatch
            XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 10))
            export.tap()
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 10))
            let title = english ? "Export an unencrypted file?" : "Экспортировать файл без шифрования?"
            let warning = english
                ? "The file includes all profiles, finances, work records and photos, even from disabled modules."
                : "В файл войдут все профили, финансы, рабочие записи и фото, даже из отключённых разделов."
            XCTAssertTrue(alert.staticTexts[title].firstMatch.exists)
            XCTAssertTrue(alert.staticTexts[warning].firstMatch.exists)
            let location = alert.buttons[english ? "Choose location" : "Выбрать место"].firstMatch
            let cancel = alert.buttons[english ? "Cancel" : "Отмена"].firstMatch
            XCTAssertTrue(location.wait(for: \.isHittable, toEqual: true, timeout: 8))
            XCTAssertTrue(cancel.isHittable)
            if english { capture(app, "backupWarningEN") }
            else { capture(app, "backupWarningRU") }
            cancel.tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 8))
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "check-terminated")
        }
    }

    @MainActor
    func testTemporaryEditorsAreIsolatedFromSavedRecords() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-Editors",
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let earnings = app.tabBars.buttons["Заработок"]
        XCTAssertTrue(earnings.waitForExistence(timeout: 20), "check-trial-profile")
        earnings.tap()
        tapAction("preview.earnings", in: app)
        let close = app.buttons["editor.cancel"].firstMatch
        let save = app.buttons["editor.save"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10), "check-trial-pay")
        XCTAssertFalse(save.exists)
        let menu = app.buttons["pay.system"].firstMatch
        reveal(menu, in: app)
        capture(app, "payRules")
        menu.tap()
        let option = app.buttons["Почасовая"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 8), "check-trial-method")
        option.tap()
        let rate = openNameField(in: app, id: "pay.base.name")
        rate.typeText("Rate")
        WorkspaceViewport(app).waitForValue("Rate", in: rate)
        XCTAssertEqual(rate.value as? String, "Rate")
        let inputKeyboard = app.keyboards.firstMatch
        if inputKeyboard.exists {
            let edge = inputKeyboard.frame.minY - 8
            let deadline = Date.now.addingTimeInterval(6)
            while rate.frame.maxY > edge && Date.now < deadline {
                RunLoop.current.run(until: Date.now.addingTimeInterval(0.1))
            }
            XCTAssertTrue(rate.isHittable && rate.frame.maxY <= edge, "check-pay-keyboard")
            let done = WorkspaceViewport(app).keyboardDone()
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-pay-done")
            XCTAssertLessThanOrEqual(rate.frame.maxY, done.frame.minY, "check-pay-clearance")
        }
        capture(app, "payInput")
        XCTAssertFalse(save.exists)
        close.tap()
        let discard = app.buttons["Не сохранять"].firstMatch
        XCTAssertTrue(discard.wait(for: \.isHittable, toEqual: true, timeout: 8), "check-trial-discard")
        XCTAssertFalse(app.buttons["editor.exit.save"].exists)
        XCTAssertTrue(app.buttons["Продолжить редактирование"].isHittable)
        capture(app, "exitTrial")
        discard.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        app.tabBars.buttons["Работа"].tap()
        tapAction("preview.workspace", in: app)
        XCTAssertTrue(close.waitForExistence(timeout: 10), "check-trial-forms")
        XCTAssertFalse(save.exists)
        capture(app, "template")
        tapAction("forms.template.add", in: app)
        let fieldSave = app.buttons["forms.field.save"]
        XCTAssertTrue(fieldSave.waitForExistence(timeout: 10), "check-trial-field")
        XCTAssertFalse(fieldSave.isEnabled)
        capture(app, "field")
    }

    @MainActor
    func testProfileAndAdaptiveNavigation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let scenario = UUID().uuidString
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", scenario,
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        let create = app.buttons["create.profile"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        checkWelcome(in: app)
        capture(app, "welcome")
        reveal(create, in: app)
        create.tap()
        enterSampleName(in: app)
        capture(app, "editor")
        let save = app.buttons["editor.save"]
        XCTAssertEqual(save.label, "Сохранить")
        save.tap()
        let menu = app.buttons["profiles.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        checkTarget(menu)
        capture(app, "today")
        app.tabBars.buttons["Ещё"].tap()
        capture(app, "modules")
        for (id, name) in [("schedule","График"), ("earnings","Заработок"), ("workspace","Работа")] {
            switchModule(id, tab: name, enabled: true, in: app)
        }
        let tab = app.tabBars.buttons["График"]
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        capture(app, "settings")
        relaunch(app)
        let restored = app.buttons["profiles.menu"]
        XCTAssertTrue(restored.waitForExistence(timeout: 18), "check-profile")
        XCTAssertTrue(restored.wait(for: \.isEnabled, toEqual: true, timeout: 8), "check-profile-ready")
        XCTAssertTrue(restored.label.contains("Sample"))
        for (name, screen) in [("График","schedule"), ("Заработок","earnings"), ("Работа","workspace")] {
            let item = app.tabBars.buttons[name]
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            item.tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 4))
            capture(app, screen)
        }
        app.tabBars.buttons["Ещё"].tap()
        XCTAssertTrue(app.navigationBars["Ещё"].waitForExistence(timeout: 6))
        switchModule("schedule", tab: "График", enabled: false, in: app)
        XCTAssertTrue(tab.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Сегодня"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
    }
}
