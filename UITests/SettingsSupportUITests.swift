import XCTest

/// Deliberately stop before invoking a system activity or opening Settings.
final class SettingsSupportUITests: XCTestCase {
    @MainActor
    func testReviewAndDiscardFeedback() throws {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_US" : "ru_RU"]
            app.launch()
            let viewport = WorkspaceViewport(app)
            let sample = "Sample 42"
            let suffix = english ? "EN" : "RU"
            @MainActor func capture(_ name: String) {
                let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                image.name = "synthetic-" + name + suffix
                image.lifetime = .keepAlways
                add(image)
            }
            @MainActor func press(_ key: String) {
                let target = app.buttons[key].firstMatch
                if key != "feedback.close" { viewport.reveal(target) }
                viewport.visible(target)
                XCTAssertTrue(target.isEnabled)
                target.tap()
            }
            let more = app.tabBars.buttons[english ? "More" : "Ещё"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 15))
            more.tap()
            press("settings.about")
            let version = app.descendants(matching: .any)["about.version"].firstMatch
            XCTAssertTrue(version.waitForExistence(timeout: 8))
            XCTAssertEqual(try XCTUnwrap(version.value as? String), "1.0")
            let build = app.descendants(matching: .any)["about.build"].firstMatch
            XCTAssertTrue(build.waitForExistence(timeout: 8))
            let buildValue = try XCTUnwrap(build.value as? String)
            XCTAssertGreaterThan(try XCTUnwrap(Int(buildValue)), 0)
            XCTAssertTrue(buildValue == "1")
            viewport.reveal(app.buttons["about.history"].firstMatch)
            capture("supportAbout")
            press("about.history")
            let detail = app.descendants(matching: .any)["history.profiles"].firstMatch
            XCTAssertTrue(detail.waitForExistence(timeout: 8))
            XCTAssertEqual(detail.label, english ? "Work profiles with separate schedules" : "Рабочие профили с отдельными графиками")
            capture("supportHistory")
            let history = app.navigationBars[english ? "Version history" : "История обновлений"].firstMatch
            viewport.command(history.buttons.firstMatch)
            press("about.write")
            let editor = app.textViews["feedback.draft"].firstMatch
            viewport.reveal(editor)
            XCTAssertFalse(app.buttons["feedback.share"].exists)
            XCTAssertFalse(app.buttons["feedback.message.share"].exists)
            XCTAssertFalse(app.buttons["feedback.review"].exists)
            let hint = app.staticTexts["feedback.hint"].firstMatch
            viewport.reveal(hint, inspect: true, sheetBar: app.buttons["feedback.close"].firstMatch)
            XCTAssertEqual(hint.label, english
                ? "Enter up to 2,000 characters. You can review your feedback before sharing it."
                : "Введите до 2 000 знаков. Перед отправкой можно проверить текст.")
            viewport.reveal(editor)
            editor.tap()
            let keyboard = app.keyboards.firstMatch
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
            editor.typeText(" ")
            viewport.waitForValue(" ", in: editor)
            XCTAssertEqual(editor.value as? String, " ")
            let done = app.buttons["feedback.done"].firstMatch
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
            let error = app.descendants(matching: .any)["feedback.invalid"].firstMatch
            viewport.reveal(error, inspect: true, sheetBar: app.buttons["feedback.close"].firstMatch)
            XCTAssertTrue(error.label.contains(english
                ? "Check your text. Use up to 2,000 characters. Include visible text and remove control codes or very long character sequences."
                : "Проверьте текст. Нужны видимые символы, до 2 000 знаков, без управляющих кодов и слишком длинных последовательностей."))
            XCTAssertFalse(app.buttons["feedback.review"].exists)
            XCTAssertFalse(hint.exists)
            viewport.reveal(editor, up: true)
            editor.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
            editor.typeText(XCUIKeyboardKey.delete.rawValue)
            viewport.waitForValue("", in: editor)
            XCTAssertEqual(editor.value as? String, "")
            XCTAssertTrue(error.waitForNonExistence(timeout: 8))
            editor.typeText(sample)
            viewport.waitForValue(sample, in: editor)
            XCTAssertEqual(editor.value as? String, sample)
            XCTAssertTrue(done.waitForExistence(timeout: 8))
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
            press("feedback.close")
            let alert = app.alerts.firstMatch
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons[english ? "Continue editing" : "Продолжить редактирование"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
            XCTAssertEqual(editor.value as? String, sample)
            press("feedback.review")
            let output = app.staticTexts["feedback.text"].firstMatch
            XCTAssertTrue(output.waitForExistence(timeout: 8))
            XCTAssertTrue(output.label == sample)
            let share = app.buttons["feedback.message.share"].firstMatch
            let review = app.navigationBars[english ? "Review feedback" : "Проверить отзыв"].firstMatch
            @MainActor func showShare(line: UInt = #line) {
                XCTAssertTrue(review.waitForExistence(timeout: 10), line: line)
                let bounds = app.frame
                let lower = bounds.maxY - (bounds.height < 750 ? 8 : 36)
                for attempt in 0...24 {
                    let rect = share.waitForExistence(timeout: 0.4) ? share.frame : .zero
                    let top = review.frame.maxY
                    if !rect.isEmpty, rect.minY >= top, rect.maxY <= lower, share.isHittable {
                        XCTAssertTrue(share.isEnabled, line: line)
                        XCTAssertGreaterThanOrEqual(rect.width, 44, "check-target-width", line: line)
                        XCTAssertGreaterThanOrEqual(rect.height, 44, "check-target-height", line: line)
                        return
                    }
                    if attempt == 24 { break }
                    let up = !rect.isEmpty && rect.minY < top
                    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: up ? 0.3 : 0.65))
                    let end = start.withOffset(CGVector(dx: 0, dy: bounds.height * (up ? 0.3 : -0.3)))
                    start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
                }
                XCTFail("check-reveal", line: line)
            }
            viewport.reveal(share)
            viewport.visible(share)
            showShare()
            XCTAssertTrue(output.frame.minY >= review.frame.maxY && output.frame.maxY <= share.frame.minY)
            capture("supportReview")
            viewport.command(review.buttons.firstMatch)
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
            XCTAssertTrue(editor.value as? String == sample)
            press("feedback.close")
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons[english ? "Delete" : "Удалить"].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
            press("about.write")
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
            XCTAssertEqual(try XCTUnwrap(editor.value as? String), "")
            XCTAssertFalse(app.buttons["feedback.review"].exists)
            press("feedback.close")
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
            XCTAssertFalse(alert.exists)

            // Require a real scroll, a reachable action and an exact round trip
            // to the editor, without opening system sharing or a recipient list.
            press("about.write")
            viewport.reveal(editor)
            editor.tap()
            XCTAssertTrue(keyboard.waitForExistence(timeout: 8))
            let long = (1...48).map { "Row \($0)" }.joined(separator: "\n")
            editor.typeText(long)
            viewport.waitForValue(long, in: editor)
            XCTAssertTrue(editor.value as? String == long)
            viewport.command(done)
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
            press("feedback.review")
            XCTAssertTrue(review.waitForExistence(timeout: 10))
            XCTAssertTrue(output.waitForExistence(timeout: 8))
            XCTAssertTrue(output.label == long)
            let firstFrame = output.frame
            let lineSpace = max(44, (firstFrame.height / 48).rounded(.up) + 6)
            let bottom = app.frame.maxY - (app.frame.height < 750 ? 8 : 36)
            XCTAssertGreaterThanOrEqual(firstFrame.minY, review.frame.maxY)
            XCTAssertLessThanOrEqual(firstFrame.minY + lineSpace, bottom)
            XCTAssertGreaterThan(firstFrame.maxY, app.frame.maxY)
            capture("supportLongTop")
            // Large text and the explanatory footer can put the last line
            // and the action on different screens. Verify each independently.
            var reachedEnd = false
            for attempt in 0...24 {
                let lastFrame = output.frame
                let top = review.frame.maxY
                if !lastFrame.isEmpty, lastFrame.maxY - lineSpace >= top, lastFrame.maxY <= bottom {
                    XCTAssertTrue(output.label == long)
                    capture("supportLongEnd")
                    reachedEnd = true
                    break
                }
                if attempt == 24 { break }
                let earlier = lastFrame.maxY - lineSpace < top
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: earlier ? 0.3 : 0.65))
                let end = start.withOffset(CGVector(dx: 0, dy: app.frame.height * (earlier ? 0.3 : -0.3)))
                start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
            }
            XCTAssertTrue(reachedEnd, "check-reveal")
            showShare()
            viewport.visible(share)
            capture("supportLongAction")
            viewport.command(review.buttons.firstMatch)
            XCTAssertTrue(editor.waitForExistence(timeout: 8))
            XCTAssertTrue(editor.value as? String == long)
            press("feedback.close")
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons[english ? "Delete" : "Удалить"].tap()
            XCTAssertTrue(editor.waitForNonExistence(timeout: 8))
            app.terminate()
        }
    }
    @MainActor
    func testRegionalSettingsAndCardPreview() throws {
        continueAfterFailure = false
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                                   "-AppleLanguages", english ? "(en)" : "(ru)",
                                   "-AppleLocale", english ? "en_US" : "ru_RU"]
            app.launch()
            let more = app.tabBars.buttons[english ? "More" : "Ещё"].firstMatch
            XCTAssertTrue(more.waitForExistence(timeout: 15))
            more.tap()
            let viewport = WorkspaceViewport(app)
            @MainActor func press(_ key: String, up: Bool = false) {
                let target = app.buttons[key].firstMatch
                viewport.reveal(target, up: up, inspect: true)
                viewport.command(target)
            }
            @MainActor func capture(_ name: String) {
                let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
                image.name = "synthetic-" + name
                image.lifetime = .keepAlways
                add(image)
            }
            press("settings.language")
            let language = app.descendants(matching: .any)["display.language"].firstMatch
            XCTAssertTrue(language.waitForExistence(timeout: 8))
            XCTAssertEqual((language.value as? String)?.lowercased(), english ? "english" : "русский")
            let weekday = app.descendants(matching: .any)["display.weekday"].firstMatch
            XCTAssertTrue(weekday.waitForExistence(timeout: 8))
            let first = try XCTUnwrap(weekday.value as? String)
            // Fresh simulators use the default weekday for each requested region.
            // SettingsPreviewTests separately covers all seven explicit overrides.
            XCTAssertEqual(first.lowercased(), english ? "sunday" : "понедельник")
            if english { capture("displayRegional") }
            press("display.week")
            let wednesday = app.buttons["calendar.week.4"].firstMatch
            viewport.reveal(wednesday, centered: true)
            viewport.command(wednesday)
            XCTAssertTrue(wednesday.wait(for: \.isSelected, toEqual: true, timeout: 10))
            let week = app.navigationBars[english ? "First day of the week" : "Первый день недели"]
            viewport.command(week.buttons.firstMatch)
            XCTAssertTrue(weekday.waitForExistence(timeout: 8))
            XCTAssertEqual((weekday.value as? String)?.lowercased(), english ? "wednesday" : "среда")
            viewport.command(app.navigationBars[english ? "Language and accessibility" : "Язык и доступность"].buttons.firstMatch)
            press("settings.appearance", up: true)
            press("appearance.preview")
            let theme = app.descendants(matching: .any)["display.theme"].firstMatch
            let accent = app.descendants(matching: .any)["display.accent"].firstMatch
            viewport.reveal(theme, inspect: true)
            XCTAssertEqual(theme.value as? String, english ? "System" : "Системная")
            viewport.reveal(accent, inspect: true)
            XCTAssertEqual(accent.value as? String, english ? "Monochrome" : "Монохром")
            let preview = app.navigationBars[english ? "Card preview" : "Предпросмотр карточек"].firstMatch
            viewport.command(preview.buttons.firstMatch)
            viewport.command(app.navigationBars[english ? "Appearance" : "Оформление"].buttons.firstMatch)
            press("settings.cards")
            let up = app.buttons["move.up.rest"].firstMatch
            viewport.reveal(up)
            XCTAssertEqual(up.label, english ? "Move up — Breaks" : "Выше — Перерывы")
            viewport.command(up)
            let down = app.buttons["move.down.rest"].firstMatch
            XCTAssertTrue(up.wait(for: \.isEnabled, toEqual: false, timeout: 8))
            XCTAssertTrue(down.wait(for: \.isEnabled, toEqual: true, timeout: 8))
            XCTAssertEqual(down.label, english ? "Move down — Breaks" : "Ниже — Перерывы")
            press("cards.preview")
            let rest = app.descendants(matching: .any)["display.card.rest"].firstMatch
            let progress = app.descendants(matching: .any)["display.card.progress"].firstMatch
            XCTAssertTrue(rest.waitForExistence(timeout: 8))
            XCTAssertTrue(progress.waitForExistence(timeout: 8))
            XCTAssertEqual(rest.label, english ? "Breaks" : "Перерывы")
            XCTAssertEqual(progress.label, english ? "Shift progress" : "Прогресс смены")
            XCTAssertLessThan(rest.frame.minY, progress.frame.minY)
            XCTAssertFalse(app.descendants(matching: .any)["display.card.income"].exists)
            if english { capture("displayOrder") }
            @MainActor func reopenPreview() {
                // Reuse this exact launch configuration and synthetic scenario.
                app.terminate()
                XCTAssertTrue(app.wait(for: .notRunning, timeout: 15))
                app.launch()
                XCTAssertTrue(more.waitForExistence(timeout: 15))
                more.tap()
                press("settings.cards")
                press("cards.preview")
                XCTAssertTrue(progress.waitForExistence(timeout: 8))
                XCTAssertTrue(rest.waitForExistence(timeout: 8))
            }
            reopenPreview()
            XCTAssertLessThan(rest.frame.minY, progress.frame.minY)
            viewport.command(preview.buttons.firstMatch)
            press("cards.reset")
            viewport.reveal(up, up: true, inspect: true)
            XCTAssertTrue(up.wait(for: \.isEnabled, toEqual: true, timeout: 10))
            reopenPreview()
            XCTAssertLessThan(progress.frame.minY, rest.frame.minY)
            app.terminate()
        }
    }
}
