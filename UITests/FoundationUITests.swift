import XCTest

final class FoundationUITests: XCTestCase {
    @MainActor
    func testProfileAndAdaptiveNavigation() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        let scenario = UUID().uuidString
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", scenario,
                               "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = "synthetic-" + name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let create = app.buttons["create.profile"]
        XCTAssertTrue(create.waitForExistence(timeout: 15))
        capture("welcome")
        create.tap()
        let field = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ AND (elementType == %d OR elementType == %d)",
            "Название", XCUIElement.ElementType.textField.rawValue, XCUIElement.ElementType.textView.rawValue)).firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("Sample")
        capture("editor")
        app.buttons["Сохранить"].tap()
        let menu = app.buttons["profiles.menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 8))
        capture("today")
        app.tabBars.buttons["Ещё"].tap()
        for id in ["schedule", "earnings", "workspace"] {
            let toggle = app.switches["module." + id].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            toggle.tap()
        }
        let tab = app.tabBars.buttons["График"]
        XCTAssertTrue(tab.waitForExistence(timeout: 6))
        capture("settings")
        app.terminate()
        app.launch()
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        XCTAssertTrue(menu.label.contains("Sample"))
        for name in ["График", "Заработок", "Работа"] {
            let item = app.tabBars.buttons[name]
            XCTAssertTrue(item.waitForExistence(timeout: 4))
            item.tap()
            XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 4))
        }
        app.tabBars.buttons["Ещё"].tap()
        app.switches["module.schedule"].firstMatch.tap()
        XCTAssertTrue(tab.waitForNonExistence(timeout: 5))
        app.tabBars.buttons["Сегодня"].tap()
        XCTAssertTrue(menu.waitForExistence(timeout: 5))
    }
}
