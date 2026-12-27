import XCTest

private extension XCTestCase {
    @MainActor
    func beginFinanceJourney() throws -> FinanceFlow {
        continueAfterFailure = false
        let app = XCUIApplication()
        try openPayHome(app, restarting: false)
        let flow = FinanceFlow(app: app, test: self)
        flow.checkEvents(0)
        return flow
    }
}

final class FinanceFutureUITests: XCTestCase {
    @MainActor
    func testFinanceFutureReplacementAndWithdrawalHaveSeparateReviews() throws {
        let ui = try beginFinanceJourney()
        ui.open("pay.period")
        ui.choose("pay.period.kind", "Через заданное число дней")
        _ = ui.selectToday()
        ui.enter("30", label: "Длительность в днях")
        ui.tapLabel("При завершении периода")
        ui.turnOn("pay.period.confirm")
        ui.commit(events: 1)

        ui.open("pay.rules")
        ui.choose("pay.system", "Оклад")
        ui.base("Future salary", rate: "3000", field: "Оклад за полный период")
        ui.choose("pay.component.basis", "Один раз за период")
        ui.rounding()
        ui.confirmVersion()
        ui.commit(events: 2)

        let original = try ui.openPlanned("pay.future.edit.")
        ui.choose("pay.system", "Почасовая")
        ui.dialog("Заменить")
        ui.base("Revised hourly", rate: "10", field: "Ставка за оплачиваемый час")
        ui.money("pay.estimate.net", "120.00")
        ui.confirmVersion(blocked: true)
        ui.tap("pay.future.review")
        ui.money("pay.future.before", "3000")
        ui.money("pay.future.after", "0")
        XCTAssertFalse(ui.save.isEnabled)
        ui.capture("financeFutureReplacement")
        ui.turnOn("pay.future.confirm")
        ui.commit(events: 3)

        try openPayHome(ui.app, restarting: true)
        ui.money("pay.total.forecast", "0")
        ui.checkEvents(3)
        let replacement = try ui.openPlanned("pay.future.withdraw.")
        XCTAssertNotEqual(original, replacement)
        ui.tap("pay.future.review")
        ui.money("pay.future.before", "0")
        ui.expectUnknown("pay.future.after")
        ui.capture("financeFutureWithdrawal")
        ui.turnOn("pay.future.availability")
        ui.turnOn("pay.future.incomplete")
        XCTAssertFalse(ui.save.isEnabled)
        ui.turnOn("pay.future.confirm")
        ui.commit(events: 4)

        try openPayHome(ui.app, restarting: true)
        ui.expectUnknown("pay.total.forecast")
        ui.checkEvents(4)
        ui.tap("pay.history.rules")
        ui.findLabel("Отзыв версии")
        ui.findLabel("Revised hourly")
        ui.findLabel("Future salary")
    }
}

final class FinanceUITests: XCTestCase {
    @MainActor
    func testFinanceNightTrialAndUnpaidBreakDoNotPost() throws {
        let ui = try beginFinanceJourney()
        ui.open("preview.earnings", trial: true)
        ui.choose("pay.system", "Почасовая")
        ui.capture("financeBasis")
        ui.base("Trial", rate: "350", field: "Ставка за оплачиваемый час")
        ui.capture("financeSetup")
        ui.rounding()
        ui.capture("financeRounding")
        ui.add("Добавить надбавку", "Процент от часовой ставки")
        ui.enter("Night", id: "pay.addition.name")
        ui.enter("20", label: "Процент")
        ui.choose("pay.component.source", "Trial · 350 RUB")
        ui.turnOn("Ночные часы")
        ui.enter("22:00", label: "Начало ночи")
        ui.enter("06:00", label: "Конец ночи")
        ui.tapButton("Работа и перерывы")
        ui.tap("pay.sample.overnight")
        ui.money("pay.estimate.net", "4760.00")
        ui.capture("financeNight")
        ui.money("pay.estimate.base", "4200.00")
        ui.money("pay.estimate.gross", "4760.00")
        ui.money("pay.estimate.deducted", "0.00")

        // The editor inserts a 30-minute break halfway through the example, inside the night band.
        ui.tapButton("Добавить перерыв", up: true)
        ui.choose("pay.sample.breakPaid", "Не оплачивается")
        ui.money("pay.estimate.net", "4550.00")
        ui.capture("financeUnpaid")
        ui.money("pay.estimate.base", "4025.00")
        ui.money("pay.estimate.gross", "4550.00")
        XCTAssertFalse(ui.save.exists)
        ui.discard()
        ui.checkEvents(0, up: true)
        try openPayHome(ui.app, restarting: true)
        ui.checkEvents(0)
        ui.capture("financeDiscard")
    }
}

final class FinanceFixedUITests: XCTestCase {
    @MainActor
    func testFinanceFixedPieceAndCombinedRulesKeepTheirVersions() throws {
        let ui = try beginFinanceJourney()
        ui.open("pay.rules")
        ui.choose("pay.system", "Фиксированная сумма")
        ui.base("Fixed", rate: "350", field: "Сумма")
        ui.choose("pay.component.basis", "За смену или единицу")
        ui.enter("Shift", label: "Название единицы")
        ui.rounding()
        ui.expectIncomplete()
        ui.enter("3", label: "Число разных оплачиваемых единиц", up: true)
        ui.money("pay.estimate.net", "1050.00")
        ui.capture("financeFixed")
        ui.confirmVersion()
        ui.commit(events: 1)

        ui.open("pay.rules")
        ui.choose("pay.system", "Сдельная")
        ui.dialog("Заменить")
        ui.base("Piece", rate: "50", field: "Ставка за единицу выработки")
        ui.enter("Box", label: "Единица выработки")
        ui.expectIncomplete()
        ui.enter("2,5", label: "Выработка", up: true)
        ui.money("pay.estimate.net", "125.00")
        ui.capture("financePiece")
        ui.confirmVersion()
        ui.commit(events: 2)

        // Existing piecework becomes the first component. Neither the previous trial
        // quantity nor the previous version's confirmation can be reused.
        ui.open("pay.rules")
        ui.choose("pay.system", "Комбинированная")
        ui.add("Добавить составляющую", "Почасовая")
        ui.base("Hours", rate: "40", field: "Ставка за оплачиваемый час")
        ui.add("Добавить удержание", "Процент от суммы")
        ui.enter("Tax", id: "pay.deduction.name")
        ui.enter("10", label: "Процент")
        ui.choose("pay.component.basis", "Все начисления до удержаний")
        ui.expectIncomplete()
        ui.enter("3", label: "Выработка", up: true)
        ui.money("pay.estimate.net", "567.00")
        ui.setRule(enabled: false)
        ui.money("pay.estimate.net", "630.00")
        ui.setRule(enabled: true)
        ui.money("pay.estimate.net", "567.00")
        ui.capture("financeCombined")
        ui.money("pay.estimate.base", "630.00")
        ui.money("pay.estimate.gross", "630.00")
        ui.money("pay.estimate.deducted", "63.00")
        ui.capture("financeDeduction")
        ui.confirmVersion()
        ui.commit(events: 3)
        ui.tap("pay.history.rules")
        for name in ["Piece", "Hours", "Tax", "Fixed"] { ui.findLabel(name) }
        ui.capture("financeVersions")
    }
}

final class FinanceConflictingUITests: XCTestCase {
    @MainActor
    func testFinanceConflictingPremiumsBlockTheConfirmedVersion() throws {
        let ui = try beginFinanceJourney()
        ui.open("pay.rules")
        ui.choose("pay.system", "Почасовая")
        ui.base("Time", rate: "10", field: "Ставка за оплачиваемый час")
        ui.rounding()
        for (name, rate) in [("Extra", "1"), ("Bonus", "2")] {
            ui.add("Добавить надбавку", "Доплата за час")
            ui.enter(name, id: "pay.addition.name")
            ui.enter(rate, label: "Доплата за подходящий час")
            ui.turnOn("Все оплачиваемые часы")
        }
        ui.choose("pay.overlap", "Сообщить о конфликте")
        ui.findLabel("Устраните конфликт в примере перед сохранением.", containing: true)
        ui.capture("financeConflict")
        ui.confirmVersion(blocked: true)
        ui.choose("pay.overlap", "Сложить", up: true)
        ui.money("pay.estimate.net", "156.00")
        ui.setRule(enabled: false)
        ui.money("pay.estimate.net", "132.00")
        ui.setRule(enabled: true)
        ui.money("pay.estimate.net", "156.00")
        ui.capture("financeResolved")
        ui.money("pay.estimate.base", "120.00")
        ui.money("pay.estimate.gross", "156.00")
        ui.confirmVersion()
        ui.commit(events: 1)
    }
}

final class FinanceCalendarUITests: XCTestCase {
    @MainActor
    func testFinanceCalendarPaymentAndFutureSalarySurviveRestart() throws {
        let ui = try beginFinanceJourney()
        ui.open("pay.period")
        ui.choose("pay.period.kind", "Через заданное число дней")
        let anchor = ui.selectToday()
        ui.enter("30", label: "Длительность в днях")
        ui.tapLabel("При завершении периода")
        ui.turnOn("pay.period.confirm")
        ui.capture("financePeriod")
        ui.commit(events: 1)

        ui.open("pay.rules")
        ui.choose("pay.system", "Почасовая")
        ui.base("Hourly", rate: "10", field: "Ставка за оплачиваемый час")
        ui.rounding()
        ui.money("pay.estimate.net", "120.00")
        ui.capture("financeHourly")
        ui.confirmVersion()
        ui.commit(events: 2)
        ui.money("pay.total.forecast", "0", up: true)
        ui.money("pay.total.paid", "0", up: true)
        ui.money("pay.total.gross", "0", up: true)

        ui.open("pay.receipt")
        ui.enter("125,5", id: "posting.amount")
        ui.enter("Advance", id: "posting.note")
        ui.tap("posting.now")
        ui.tap("receipt.allocate")
        ui.selectPeriod(anchored: anchor)
        ui.enter("125,5", label: "Сумма за период")
        ui.money("posting.unallocated", "0")
        XCTAssertFalse(ui.save.isEnabled)
        ui.turnOn("posting.confirm")
        ui.capture("financeReceipt")
        ui.commit(events: 3)
        ui.checkSettlement(forecast: "0", up: true)

        ui.open("pay.rules", fromTotals: true)
        ui.choose("pay.system", "Оклад")
        ui.dialog("Заменить")
        ui.base("Salary", rate: "3000", field: "Оклад за полный период")
        ui.choose("pay.component.basis", "Один раз за период")
        ui.money("pay.estimate.net", "3000.00")
        ui.capture("financeSalary")
        ui.money("pay.future.before", "0")
        ui.money("pay.future.after", "3000")
        ui.capture("financeNewForecast")
        ui.confirmVersion(up: true)
        ui.capture("financeEffective")
        ui.commit(events: 4)
        ui.checkSettlement(forecast: "3000", up: true)

        try openPayHome(ui.app, restarting: true)
        ui.checkSettlement(forecast: "3000", up: false)
        ui.capture("financeRestored")
        ui.checkEvents(4)
        ui.tapButton("История операций")
        ui.checkNote("Advance")
        ui.capture("financeHistory")
        ui.tap("pay.history.rules")
        ui.findLabel("Salary")
        ui.findLabel("Hourly")
    }
}

@MainActor
private struct FinanceFlow {
    let app: XCUIApplication
    let test: XCTestCase
    var save: XCUIElement { app.buttons["editor.save"].firstMatch }
    private var cancel: XCUIElement { app.buttons["editor.cancel"].firstMatch }

    func capture(_ name: String) {
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = "synthetic-" + name
        image.lifetime = .keepAlways
        test.add(image)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func label(_ name: String, containing: Bool = false) -> XCUIElement {
        let match = NSPredicate(format: containing ? "label CONTAINS %@" : "label == %@", name)
        return app.descendants(matching: .any).matching(match).firstMatch
    }

    // Large text on SE can put several viewports between the editor's sections.
    // Move by less than a viewport and correct direction when a real frame appears.
    private func reveal(_ element: XCUIElement, up: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) {
        print("Worktact step FinanceUITests.swift:\(line)")
        let bounds = app.frame
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.30))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.73))
        var earlier = up
        for attempt in 0..<40 {
            if element.exists {
                let rect = element.frame
                if !rect.isEmpty {
                    if rect.midY >= bounds.minY + 86, rect.midY < bounds.maxY - 36, element.isHittable {
                        // iOS can report a row as hittable when only a narrow
                        // edge is above the floating tab bar.
                        if rect.midY < bounds.maxY - 125 || cancel.exists { return }
                        let tabs = app.tabBars.firstMatch
                        if !tabs.exists || rect.midY <= tabs.frame.minY - 8 { return }
                    }
                    earlier = rect.midY < bounds.midY
                }
            } else if attempt == 20 {
                // A newly inserted section can move the list anchor across the requested row.
                earlier.toggle()
            }
            let start = earlier ? top : bottom
            start.press(forDuration: 0.05, thenDragTo: earlier ? bottom : top,
                        withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("check-reveal FinanceUITests.swift:\(line)", file: file, line: line)
    }

    private func press(_ control: XCUIElement, up: Bool = false, line: UInt = #line) {
        reveal(control, up: up, line: line)
        XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 10), line: line)
        control.tap()
    }

    func tap(_ key: String, up: Bool = false, line: UInt = #line) { press(item(key), up: up, line: line) }
    func tapButton(_ title: String, up: Bool = false, line: UInt = #line) { press(app.buttons[title].firstMatch, up: up, line: line) }
    func tapLabel(_ title: String, line: UInt = #line) { press(label(title), line: line) }
    func findLabel(_ title: String, containing: Bool = false) { reveal(label(title, containing: containing)) }

    func dialog(_ title: String) {
        let action = app.buttons[title].firstMatch
        XCTAssertTrue(action.wait(for: \.isHittable, toEqual: true, timeout: 8))
        action.tap()
    }

    func choose(_ control: String, _ option: String, up: Bool = false, line: UInt = #line) {
        if control == "pay.system" {
            tapButton(control, up: up, line: line)
        } else {
            tap(control, up: up, line: line)
        }
        let target = label(option)
        XCTAssertTrue(target.wait(for: \.isHittable, toEqual: true, timeout: 8))
        target.tap()
    }

    func add(_ title: String, _ kind: String) {
        tapButton(title)
        dialog(kind)
    }

    func turnOn(_ key: String, line: UInt = #line) {
        toggle(key, enabled: true, up: false, line: line)
    }

    func setRule(enabled: Bool) {
        // Only the expanded supplemental component has this switch.
        toggle("Применять правило", enabled: enabled, up: true)
    }

    private func toggle(_ key: String, enabled: Bool, up: Bool, line: UInt = #line) {
        let toggle = app.switches[key].firstMatch
        reveal(toggle, up: up, line: line)
        XCTAssertTrue(toggle.isEnabled)
        XCTAssertEqual(toggle.value as? String, enabled ? "0" : "1")
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertTrue(until { toggle.exists && toggle.value as? String == (enabled ? "1" : "0") })
    }

    func enter(_ text: String, id: String, line: UInt = #line) {
        type(text, matching: "identifier", key: id, up: false, line: line)
    }

    func enter(_ text: String, label: String, up: Bool = false, line: UInt = #line) {
        type(text, matching: "label", key: label, up: up, line: line)
    }

    private func type(_ text: String, matching property: String, key: String, up: Bool, line: UInt) {
        let selector = NSPredicate(format: "%K == %@ AND (elementType == %d OR elementType == %d)",
                                   property, key, XCUIElement.ElementType.textField.rawValue,
                                   XCUIElement.ElementType.textView.rawValue)
        let field = app.descendants(matching: .any).matching(selector).firstMatch
        press(field, up: up, line: line)
        field.typeText(text)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            let done = app.buttons["editor.keyboard.done"].firstMatch
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
        XCTAssertEqual(field.value as? String, text)
    }

    func open(_ action: String, trial: Bool = false, fromTotals: Bool = false, line: UInt = #line) {
        // checkEvents positions the history count below rules and periods.
        let up = !fromTotals && (action == "pay.rules" || action == "pay.period")
        tapButton(action, up: up, line: line)
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        if trial {
            XCTAssertFalse(save.exists)
        } else {
            XCTAssertTrue(save.waitForExistence(timeout: 8))
            XCTAssertFalse(save.isEnabled)
        }
    }

    func openPlanned(_ prefix: String) throws -> UUID {
        tap("pay.future")
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        reveal(action)
        let id = try XCTUnwrap(UUID(uuidString: String(action.identifier.dropFirst(prefix.count))))
        press(action)
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        return id
    }

    func expectUnknown(_ key: String) {
        let node = item(key)
        reveal(node)
        XCTAssertTrue(until { node.exists && content(node).contains("Недостаточно данных") })
        XCTAssertFalse(content(node).contains("RUB") || content(node).contains("₽"))
    }

    func base(_ name: String, rate: String, field: String, line: UInt = #line) {
        // The base editor is the only expanded component at this step.
        // Match the native multiline text control as in the keyboard test.
        enter(name, label: "Название", line: line)
        enter(rate, label: field, line: line)
    }

    func rounding() {
        tapButton("Округление")
        choose("pay.rounding.mode", "Ближайшее, половины к чётному")
        choose("pay.rounding.scale", "2")
    }

    func confirmVersion(blocked: Bool = false, up: Bool = false) {
        let effective = item("pay.effective")
        reveal(effective, up: up)
        XCTAssertTrue(effective.isEnabled)
        XCTAssertFalse(save.isEnabled)
        turnOn("pay.confirmEffective")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: !blocked, timeout: 10))
    }

    func discard() {
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        dialog("Не сохранять")
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
    }

    func commit(events: Int) {
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(save.isHittable)
        save.tap()
        // The Save button alone can vanish while the write is still in progress.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 15))
        checkEvents(events)
    }

    private func until(_ ready: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(8)
        while Date.now < deadline {
            if ready() { return true }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.12))
        }
        return ready()
    }

    private func content(_ node: XCUIElement) -> String {
        node.label + " " + (node.value as? String ?? "")
    }

    func checkEvents(_ count: Int, up: Bool = false) {
        let node = item("pay.history.count")
        reveal(node, up: up)
        XCTAssertTrue(until { node.exists && content(node).filter(\.isNumber) == String(count) })
    }

    func expectIncomplete() {
        let node = item("pay.estimate.net")
        reveal(node)
        XCTAssertTrue(until { node.exists && content(node).contains("Неполные данные") })
        XCTAssertFalse(content(node).contains("RUB"))
    }

    func money(_ key: String, _ expected: String, up: Bool = false,
               file: StaticString = #filePath, line: UInt = #line) {
        let node = item(key)
        reveal(node, up: up, file: file, line: line)
        // Match the entire signed amount, including all digits and the currency.
        // PayCheck uses a fixed scale. The statement drops insignificant zeros.
        XCTAssertTrue(until {
            guard node.exists else { return false }
            let text = content(node).filter { !$0.isWhitespace }
                .replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "₽", with: "RUB")
            guard let range = text.range(of: #"[-+−]?[0-9]+(?:\.[0-9]+)?RUB"#, options: .regularExpression)
            else { return false }
            return String(text[range]) == expected + "RUB"
        }, key, file: file, line: line)
    }

    func checkSettlement(forecast: String, up: Bool) {
        let amounts = [("pay.total.gross", "0"), ("pay.total.paid", "125.5"),
                       ("pay.total.overpaid", "125.5"), ("pay.total.forecast", forecast)]
        for (key, value) in up ? Array(amounts.reversed()) : amounts {
            money(key, value, up: up)
        }
    }

    func selectToday() -> DateInterval {
        let control = item("pay.period.anchor")
        reveal(control)
        let before = Date.now
        control.tap()
        return DateInterval(start: before, end: .now)
    }

    func selectPeriod(anchored window: DateInterval) {
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "ru_RU"),
                                     calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
        // If the tap straddled midnight, exactly one UTC date can anchor this 30-day schedule.
        let choices = [window.start, window.end].map { start in
            start.formatted(style) + " – " + start.addingTimeInterval(29 * 86_400).formatted(style)
        }
        tap("posting.period")
        let current = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", choices as NSArray)).firstMatch
        XCTAssertTrue(current.wait(for: \.isHittable, toEqual: true, timeout: 8))
        current.tap()
    }

    func checkNote(_ note: String) {
        let row = item("pay.history.note")
        reveal(row)
        XCTAssertEqual(row.label, note)
    }
}
