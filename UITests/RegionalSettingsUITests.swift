import XCTest

final class RegionalSettingsUITests: XCTestCase {
    @MainActor
    func testCustomFormatsSurviveRelaunchAndResetWithoutChangingLanguageOrWeek() throws {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_US" : "ru_RU"]
            app.launch()
            let viewport = WorkspaceViewport(app)
            let sample = app.staticTexts["formats.sample"].firstMatch
            let measures = app.staticTexts["formats.measures"].firstMatch
            let reset = app.buttons["formats.reset"].firstMatch

            @MainActor func press(_ key: String, up: Bool = false) {
                let item = app.buttons[key].firstMatch
                viewport.reveal(item, up: up, centered: true)
                viewport.command(item)
                if key.hasPrefix("formats.") {
                    XCTAssertTrue(item.wait(for: \.isSelected, toEqual: true, timeout: 10))
                }
            }

            @MainActor func open() throws {
                let more = app.tabBars.buttons[english ? "More" : "Ещё"].firstMatch
                XCTAssertTrue(more.waitForExistence(timeout: 20))
                viewport.command(more)
                press("settings.language")
                let language = app.descendants(matching: .any)["display.language"].firstMatch
                let week = app.descendants(matching: .any)["display.weekday"].firstMatch
                XCTAssertTrue(language.waitForExistence(timeout: 10))
                XCTAssertEqual(try XCTUnwrap(language.value as? String).lowercased(), english ? "english" : "русский")
                XCTAssertEqual(try XCTUnwrap(week.value as? String).lowercased(), english ? "sunday" : "понедельник")
                press("display.formats")
                XCTAssertTrue(sample.waitForExistence(timeout: 10))
                viewport.reveal(measures, inspect: true)
                XCTAssertFalse(measures.label.isEmpty)
            }

            try open()
            let systemSample = sample.label
            let systemUnits = measures.label
            let systemTitle = english ? "Use iOS setting" : "Как в iOS"
            @MainActor func checkSystem(_ group: String, _ title: String) {
                let button = app.buttons["formats." + group + ".system"].firstMatch
                viewport.reveal(button, centered: true)
                XCTAssertEqual(button.label, title + " — " + systemTitle)
                XCTAssertTrue(button.isSelected)
            }
            checkSystem("date", english ? "Date order" : "Порядок даты")
            press("formats.date.yearFirst")
            checkSystem("clock", english ? "Time format" : "Формат времени")
            press(english ? "formats.clock.twentyFour" : "formats.clock.twelve")
            checkSystem("units", english ? "Measurement system" : "Система мер")
            press(english ? "formats.units.metric" : "formats.units.american")
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "check-terminated")
            app.launch()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "check-foreground")
            try open()
            XCTAssertTrue(sample.label.contains("2025-08-29"))
            XCTAssertTrue(sample.label.contains(english ? "22:52" : "10:52"))
            XCTAssertNotEqual(systemUnits, measures.label)
            let top = try app.navigationBars.firstMatch.snapshot().frame
            let bottom = try app.tabBars.firstMatch.snapshot().frame
            XCTAssertFalse(top.isEmpty || bottom.isEmpty)
            for row in [sample, measures] {
                viewport.visible(row)
                let frame = try row.snapshot().frame
                XCTAssertFalse(frame.isEmpty)
                XCTAssertTrue(viewport.bounds.contains(frame))
                XCTAssertGreaterThanOrEqual(frame.minY, top.maxY)
                XCTAssertLessThanOrEqual(frame.maxY, bottom.minY)
            }
            let picture = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
            picture.name = english ? "synthetic-formatsEN" : "synthetic-formatsRU"
            picture.lifetime = .keepAlways
            add(picture)
            viewport.reveal(reset)
            viewport.command(reset)
            XCTAssertTrue(reset.wait(for: \.isEnabled, toEqual: false, timeout: 10))
            viewport.reveal(measures, up: true, inspect: true)
            XCTAssertEqual(measures.label, systemUnits)
            viewport.reveal(sample, up: true, inspect: true)
            XCTAssertEqual(sample.label, systemSample)
            app.terminate()
        }
    }
}
