import XCTest

final class FoundationUITests: XCTestCase {
    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        attachment.name = "synthetic-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func checkTarget(_ element: XCUIElement) {
        XCTAssertGreaterThanOrEqual(element.frame.width, 44)
        XCTAssertGreaterThanOrEqual(element.frame.height, 44)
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
    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<4 {
            if element.waitForExistence(timeout: 1), element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.isHittable)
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
    private func openNameField(in app: XCUIApplication) -> XCUIElement {
        let field = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ AND (elementType == %d OR elementType == %d)",
            "Название", XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue
        )).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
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
        reveal(create, in: app)
        create.tap()
        let field = openNameField(in: app)
        field.typeText("Draft")
        app.buttons["editor.cancel"].tap()
        let discard = app.buttons["Не сохранять"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture(app, "discard")
        let resume = app.buttons["Продолжить редактирование"]
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        resume.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Draft")
        app.buttons["editor.cancel"].tap()
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.tap()
        XCTAssertTrue(create.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["profiles.menu"].exists)
        app.tabBars.buttons["Ещё"].tap()
        let appearance = app.buttons["settings.appearance"]
        reveal(appearance, in: app)
        appearance.tap()
        for key in ["dark", "light", "system"] {
            let option = app.buttons["theme." + key]
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            option.tap()
            XCTAssertTrue(option.wait(for: \.isSelected, toEqual: true, timeout: 5))
            capture(app, key)
        }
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
        let cards = app.buttons["Today cards"]
        reveal(cards, in: app)
        cards.tap()
        let down = app.buttons["move.down.progress"]
        XCTAssertTrue(down.waitForExistence(timeout: 5))
        XCTAssertEqual(down.label, "Move down")
        let up = app.buttons["move.up.progress"]
        XCTAssertFalse(up.isEnabled)
        XCTAssertTrue(down.isEnabled)
        checkTarget(down)
        down.tap()
        XCTAssertTrue(up.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        XCTAssertTrue(down.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        XCTAssertFalse(app.buttons["move.up.rest"].isEnabled)
        capture(app, "cards")
        let last = app.buttons["move.down.mascot"]
        if !last.exists { app.swipeUp() }
        XCTAssertTrue(last.waitForExistence(timeout: 5))
        XCTAssertFalse(last.isEnabled)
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
        openNameField(in: app).typeText("Sample")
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
        app.terminate()
        app.launch()
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertTrue(menu.label.contains("Sample"))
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
