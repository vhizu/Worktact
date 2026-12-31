import XCTest

final class AboutUITests: XCTestCase {
    @MainActor
    func testFeedbackRequiresTwoChoicesWithoutSendingOrAttachingRecords() {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString, "-Editors",
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_US" : "ru_RU"]
            app.launch()
            let more = app.tabBars.buttons[english ? "More" : "Ещё"].firstMatch
            XCTAssertTrue(more.wait(for: \.isHittable, toEqual: true, timeout: 20))
            more.tap()

            func item(_ key: String) -> XCUIElement {
                app.descendants(matching: .any).matching(identifier: key).firstMatch
            }
            func reveal(_ row: XCUIElement, earlier: Bool = false, line: UInt = #line) {
                let bounds = app.frame
                for _ in 0..<18 {
                    let rect = row.waitForExistence(timeout: 1) ? row.frame : .zero
                    let bar = app.navigationBars.firstMatch
                    let top = bar.exists ? bar.frame.maxY + 4 : bounds.minY
                    let above = rect.isEmpty ? earlier : rect.minY < top
                    let tabs = app.tabBars.firstMatch
                    let bottom = tabs.exists ? tabs.frame.minY - 8 : bounds.maxY - 36
                    if !above, !rect.isEmpty, rect.maxY <= bottom, row.isHittable { return }
                    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.50))
                    let finish = start.withOffset(CGVector(dx: 0, dy: above ? 124 : -124))
                    start.press(forDuration: 0.06, thenDragTo: finish, withVelocity: .slow, thenHoldForDuration: 0.15)
                }
                XCTFail("check-reveal", line: line)
            }
            func tap(_ key: String, earlier: Bool = false, line: UInt = #line) {
                let control = item(key)
                reveal(control, earlier: earlier, line: line)
                XCTAssertGreaterThanOrEqual(control.frame.height, 44, "check-target-height", line: line)
                XCTAssertGreaterThanOrEqual(control.frame.width, 44, "check-target-width", line: line)
                control.tap()
            }
            func capture(_ key: String) {
                let shot = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                shot.name = "synthetic-" + key
                shot.lifetime = .keepAlways
                add(shot)
            }
            func choose(_ id: String, _ title: String, earlier: Bool = false) {
                tap(id, earlier: earlier)
                let row = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
                reveal(row, earlier: title == "Not selected" || title == "Не выбрано")
                XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 10))
                row.tap()
                XCTAssertTrue(item(id).waitForExistence(timeout: 10))
            }

            tap("settings.about")
            XCTAssertTrue(item("about.version").waitForExistence(timeout: 10))
            XCTAssertTrue(item("about.build").waitForExistence(timeout: 10))
            // Debug uses the fixed values in project.yml. Device packaging
            // separately verifies the workflow's per-run build number.
            XCTAssertTrue(item("about.version").value as? String == "1.0")
            XCTAssertTrue(item("about.build").value as? String == "1")
            reveal(item("about.feedback"))
            if english { capture("aboutEN") }
            else { capture("aboutRU") }
            tap("about.feedback")
            XCTAssertTrue(item("feedback.area").waitForExistence(timeout: 10))
            XCTAssertFalse(item("feedback.share").exists)
            let area = english ? "Schedule and time" : "График и время"
            let topic = english ? "An action does not work" : "Действие не выполняется"
            choose("feedback.area", area)
            XCTAssertFalse(item("feedback.share").exists)
            choose("feedback.topic", topic)
            let preview = item("feedback.preview")
            XCTAssertTrue(preview.waitForExistence(timeout: 10))
            reveal(preview)
            let expected = ["Worktact 1.0", english ? "Build 1" : "Сборка 1", area, topic]
            XCTAssertTrue(preview.label == expected.joined(separator: "\n"))
            if english { capture("feedbackEN") }
            else { capture("feedbackRU") }
            reveal(item("feedback.share"))
            XCTAssertTrue(item("feedback.share").isEnabled)

            let unset = english ? "Not selected" : "Не выбрано"
            choose("feedback.area", unset, earlier: true)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 10))
            XCTAssertFalse(item("feedback.share").exists)
            let longArea = english ? "Interface and accessibility" : "Интерфейс и доступность"
            let longTopic = english ? "The result differs from what I expected" : "Результат отличается от ожидаемого"
            choose("feedback.area", longArea)
            choose("feedback.topic", longTopic)
            XCTAssertTrue(preview.waitForExistence(timeout: 10))
            reveal(preview)
            let revised = ["Worktact 1.0", english ? "Build 1" : "Сборка 1", longArea, longTopic]
            XCTAssertTrue(preview.label == revised.joined(separator: "\n"))
            if english { capture("feedbackLongEN") }
            else { capture("feedbackLongRU") }
            choose("feedback.topic", unset, earlier: true)
            XCTAssertTrue(preview.waitForNonExistence(timeout: 10))
            XCTAssertFalse(item("feedback.share").exists)
            app.terminate()
        }
    }
}
