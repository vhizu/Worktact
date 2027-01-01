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

final class FinanceLanguageUITests: XCTestCase {
    @MainActor
    func testUnavailableForecastKeepsItsLocalizedStatusInBothLanguages() throws {
        continueAfterFailure = false
        for english in [false, true] {
            // Use a new proxy as well as a new store when changing the
            // language. Never reuse an element from the previous launch.
            let app = XCUIApplication()
            try openPayHome(app, restarting: false, production: true, english: english)
            let ui = FinanceFlow(app: app, test: self)
            ui.checkMissingForecast(english: english)
            app.terminate()
            XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "check-terminated")
        }
    }
}

final class FinanceProductionUITests: XCTestCase {
    @MainActor
    func testHourlyShiftShowsItsOwnTimedAmount() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               "-PayScenario", "-HourlyScenario", "-AppleLanguages", "(ru)", "-AppleLocale", "ru_RU"]
        app.launch()
        XCTAssertTrue(app.buttons["shift.break.start"].firstMatch.waitForExistence(timeout: 20), "check-work-active")
        FinanceFlow(app: app, test: self).checkHourlyShift()
    }

    @MainActor
    func testProductionConsentDistinguishesUnknownActualAndFutureBeforeOnePosting() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        try openPayHome(app, restarting: false, production: true)
        let ui = FinanceFlow(app: app, test: self)
        ui.open("pay.inputs")
        ui.enter("3", label: "Фактическая выработка")
        ui.enter("2", label: "Ожидаемая дополнительная выработка")
        XCTAssertFalse(ui.save.isEnabled)
        let start = Date.now
        ui.tap("pay.inputs.calculate")
        ui.reviewInstant(since: start)
        ui.findLabel("До изменения")
        ui.expectUnknown("pay.inputs.before.gross")
        ui.captureResult("financeInputsBefore", row: "pay.inputs.before.gross")
        ui.expectUnknown("pay.inputs.before.forecast")
        ui.expectUnknown("pay.inputs.before.forecastNet")
        ui.findLabel("После изменения")
        ui.money("pay.inputs.after.gross", "15")
        ui.money("pay.inputs.after.deductions", "1.5")
        ui.money("pay.inputs.after.net", "13.5")
        ui.captureResult("financeInputsActual", row: "pay.inputs.after.net")
        ui.money("pay.inputs.after.forecast", "25")
        ui.checkGrossCaption()
        ui.capture("financeInputsAfter")
        ui.money("pay.inputs.after.forecastDeductions", "2.5")
        ui.money("pay.inputs.after.forecastNet", "22.5")
        ui.captureResult("financeInputsNet", row: "pay.inputs.after.forecastNet")
        XCTAssertFalse(ui.save.isEnabled)
        ui.turnOn("pay.inputs.confirm")
        XCTAssertTrue(ui.save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        ui.changeAccrualAfterConfirmation()
        XCTAssertFalse(ui.save.isEnabled)
        ui.capture("financeInputsReset")
        ui.turnOn("pay.inputs.confirm")
        XCTAssertTrue(ui.save.wait(for: \.isEnabled, toEqual: true, timeout: 8))
        ui.capture("financeInputsConsent")
        ui.commit(events: 3)
        try openPayHome(app, restarting: true)
        ui.money("pay.total.gross", "15")
        ui.money("pay.total.forecast", "25")
        ui.money("pay.total.forecastDeductions", "2.5")
        ui.money("pay.total.forecastNet", "22.5")
        ui.checkEvents(3)
        ui.checkTodayPrivacy()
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
        ui.captureResult("financeFutureReplacement", row: "pay.future.after")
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
        ui.captureResult("financeFutureWithdrawal", row: "pay.future.after")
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
        ui.captureRounding()
        ui.capturePayGuidance()
        ui.add("Добавить надбавку", "Процент от часовой ставки", afterGuidance: true)
        ui.enter("Night", id: "pay.addition.name")
        ui.enter("20", label: "Процент")
        ui.choose("pay.component.source", "Trial · 350 RUB")
        ui.turnOn("Ночные часы")
        ui.enter("22:00", label: "Начало ночи")
        ui.enter("06:00", label: "Конец ночи")
        ui.tapButton("pay.sample.work")
        ui.selectOvernight()
        ui.money("pay.estimate.net", "4760.00")
        ui.captureResult("financeNight", row: "pay.estimate.net")
        ui.money("pay.estimate.base", "4200.00")
        ui.money("pay.estimate.gross", "4760.00")
        ui.money("pay.estimate.deducted", "0.00")

        // The editor inserts a 30-minute break halfway through the example, inside the night band.
        ui.addSampleBreak()
        ui.selectUnpaidBreak()
        ui.money("pay.estimate.net", "4550.00")
        ui.captureResult("financeUnpaid", row: "pay.estimate.net")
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
        ui.enterSampleQuantity("3", label: "Число разных оплачиваемых единиц", up: true)
        ui.money("pay.estimate.net", "1050.00")
        ui.captureResult("financeFixed", row: "pay.estimate.net")
        ui.confirmVersion()
        ui.commit(events: 1)

        ui.open("pay.rules")
        ui.changeRoundingInDraft()
        ui.choose("pay.system", "Сдельная", up: true)
        ui.cancelReplacement()
        ui.verifyRetainedBase("Fixed")
        ui.choose("pay.system", "Сдельная", up: true)
        ui.dialog("Заменить")
        ui.checkNewBase("Сдельная", screen: "financePieceSelected")
        ui.base("Piece", rate: "50", field: "Ставка за единицу выработки")
        ui.enter("Box", label: "Единица выработки")
        ui.expectIncomplete()
        ui.enterSampleQuantity("2,5", label: "Выработка", up: true)
        ui.money("pay.estimate.net", "125.00")
        ui.captureResult("financePiece", row: "pay.estimate.net")
        ui.tapButton("Тот же пример по исходным правилам")
        ui.findLabel("Только для сравнения с исходными правилами")
        ui.enterSampleQuantity("3", label: "Число разных оплачиваемых единиц — Только для сравнения с исходными правилами — Shift")
        ui.money("pay.original.net", "1050.00", caption: "На руки по исходным правилам")
        ui.captureResult("financeComparison", row: "pay.original.net")
        ui.money("pay.estimate.net", "125.00", up: true, caption: "Ожидаемая сумма на руки")
        ui.tapButton("Тот же пример по исходным правилам")
        ui.confirmVersion()
        ui.commit(events: 2)

        // Existing piecework becomes the first component. Neither the previous trial
        // quantity nor the previous version's confirmation can be reused.
        ui.open("pay.rules")
        ui.choose("pay.system", "Комбинированная")
        ui.verifySystem("Комбинированная")
        ui.add("Добавить составляющую", "Почасовая")
        ui.checkNewBase(screen: "financeHoursSelected")
        ui.base("Hours", rate: "40", field: "Ставка за оплачиваемый час")
        ui.add("Добавить удержание", "Процент от суммы")
        ui.enter("Tax", id: "pay.deduction.name")
        ui.enter("10", label: "Процент")
        ui.choose("pay.component.basis", "Все начисления до удержаний")
        ui.expectIncomplete()
        ui.enterSampleQuantity("3", label: "Выработка", up: true)
        ui.money("pay.estimate.net", "567.00")
        ui.setRule(.deduction, enabled: false)
        ui.money("pay.estimate.net", "630.00")
        ui.setRule(.deduction, enabled: true)
        ui.money("pay.estimate.net", "567.00")
        ui.captureResult("financeCombined", row: "pay.estimate.net")
        ui.money("pay.estimate.base", "630.00")
        ui.money("pay.estimate.gross", "630.00")
        ui.money("pay.estimate.deducted", "63.00")
        ui.captureResult("financeDeduction", row: "pay.estimate.deducted")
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
        ui.checkNewBase("Почасовая", screen: "financeTimeSelected")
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
        ui.confirmVersion(blocked: true)
        ui.captureBlockedConflict()
        ui.choose("pay.overlap", "Сложить", up: true)
        ui.money("pay.estimate.net", "156.00")
        ui.setRule(.addition, enabled: false)
        ui.money("pay.estimate.net", "132.00")
        ui.setRule(.addition, enabled: true)
        ui.money("pay.estimate.net", "156.00")
        ui.captureResult("financeResolved", row: "pay.estimate.net")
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
        ui.captureResult("financeHourly", row: "pay.estimate.net")
        ui.confirmVersion()
        ui.commit(events: 2)
        ui.money("pay.total.paid", "0", up: true)
        ui.money("pay.total.forecast", "0", up: true)
        ui.money("pay.total.gross", "0", up: true)

        ui.open("pay.receipt")
        ui.enter("125,5", id: "posting.amount")
        ui.capture("financeReceiptAmount")
        ui.enter("Advance", id: "posting.note")
        ui.tap("posting.now")
        ui.tap("receipt.allocate")
        ui.selectPeriod(anchored: anchor)
        ui.enter("125,5", label: "Сумма за период")
        ui.cancelAllocationRemoval()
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
        ui.captureResult("financeSalary", row: "pay.estimate.net")
        ui.money("pay.future.before", "0")
        ui.money("pay.future.after", "3000")
        ui.captureResult("financeNewForecast", row: "pay.future.after")
        ui.confirmVersion(fromComparison: true)
        ui.capture("financeEffective")
        ui.commit(events: 4)
        ui.checkSettlement(forecast: "3000", up: true)

        try openPayHome(ui.app, restarting: true)
        ui.checkSettlement(forecast: "3000", up: false)
        ui.capture("financeRestored")
        ui.checkBalanceExplanation()
        ui.cancelReportExport("Табель и заработок в CSV")
        ui.cancelReportExport("Табель и заработок в PDF")
        ui.checkEvents(4)
        ui.tapButton("История операций")
        ui.checkReceiptHistory(note: "Advance", allocated: "125.5")
        ui.capture("financeHistory")
        ui.tap("pay.history.rules")
        ui.findLabel("Salary")
        ui.findLabel("Hourly")
    }
}

@MainActor
private final class FinanceFlow {
    let app: XCUIApplication
    private unowned let test: XCTestCase
    private let bounds: CGRect
    private var editing = false
    var save: XCUIElement { app.buttons["editor.save"].firstMatch }
    private var cancel: XCUIElement { app.buttons["editor.cancel"].firstMatch }

    init(app: XCUIApplication, test: XCTestCase) {
        self.app = app
        self.test = test
        bounds = app.frame
    }

    func capture(_ name: String) {
        let image = XCTAttachment(data: app.screenshot().pngRepresentation, uniformTypeIdentifier: "public.png")
        image.name = "synthetic-" + name
        image.lifetime = .keepAlways
        test.add(image)
    }

    func captureResult(_ name: String, row: String) {
        // A hittable row may still have its last line below the sheet.
        // Include the entire result before taking the required screenshot.
        frameForEvidence(item(row), lastRow: true)
        capture(name)
    }

    private func item(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func label(_ name: String, containing: Bool = false) -> XCUIElement {
        let match = NSPredicate(format: containing ? "label CONTAINS %@" : "label == %@", name)
        return app.descendants(matching: .any).matching(match).firstMatch
    }

    // Keep the row's label, value and geometry from the same AX transaction.
    // Never reuse a snapshot across a tap, a drag or an editor transition.
    private struct Reading {
        let frame: CGRect
        let text: String
        let value: String?
        let enabled: Bool
        let identifier: String

        @MainActor init?(_ element: XCUIElement) {
            guard element.exists, let row = try? element.snapshot() else { return nil }
            frame = row.frame
            let current = row.value as? String
            value = current
            text = row.label + " " + (current ?? "")
            enabled = row.isEnabled
            identifier = row.identifier
        }
    }

    // A lazy Form may not have materialized the requested row. Compare visible
    // landmarks only when the initial drags did not find it. Never log UI text.
    private func landmarks() -> [String] {
        guard let screen = try? app.snapshot() else { return [] }
        var pending = screen.children
        var visible = [String]()
        while let element = pending.popLast() {
            pending.append(contentsOf: element.children)
            let rect = element.frame
            guard !rect.isEmpty, bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  rect.midY > bounds.minY + 90, rect.midY < bounds.maxY - 110,
                  !element.label.isEmpty || !element.identifier.isEmpty else { continue }
            visible.append("\(rect.midY.rounded()) \(element.identifier) \(element.label)")
        }
        return visible
    }

    @discardableResult
    private func reveal(_ element: XCUIElement, up: Bool = false, nearby: Bool = false,
                        file: StaticString = #filePath, line: UInt = #line) -> Reading? {
        print("Worktact step FinanceUITests.swift:\(line)")
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.23))
        let bottom = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.78))
        var earlier = up
        var previous = [String]()
        var turned = false
        var reason = "check-row-missing"
        for attempt in 0..<40 {
            reason = "check-row-missing"
            var knownY: CGFloat?
            if let row = Reading(element), !row.frame.isEmpty {
                knownY = row.frame.midY
                reason = "check-row-covered"
                let y = row.frame.midY
                if y >= bounds.minY + 86, y < bounds.maxY - 36, element.isHittable {
                    // Hittable can mean only the top edge cleared the floating tab bar.
                    if editing || y < bounds.maxY - 125 { return row }
                    let tabs = app.tabBars.firstMatch
                    if !tabs.exists || y <= tabs.frame.minY - 8 { return row }
                }
                earlier = y < bounds.midY
                previous.removeAll()
            } else if element.exists {
                // During a transition a live row can temporarily lose its
                // snapshot. Do not pan away from it on the first failed read.
                reason = "check-row-snapshot"
                if attempt.isMultiple(of: 2) {
                    RunLoop.current.run(until: Date.now.addingTimeInterval(0.15))
                    continue
                }
            } else if !turned && (attempt == 20 || (attempt > 0 && attempt.isMultiple(of: 3))) {
                let current = landmarks()
                if attempt == 20 || (!current.isEmpty && current == previous) {
                    // A newly expanded section may leave the insertion above
                    // the viewport. Reverse at the edge instead of dragging
                    // against the same end of the form twenty times.
                    earlier.toggle()
                    turned = true
                } else {
                    previous = current
                }
            }
            if let y = knownY {
                // Move a clipped row towards the middle without skipping it
                // or dragging past the opposite edge of a small screen.
                let distance = min(bounds.height * 0.36, max(70, abs(y - bounds.midY) * 0.65))
                let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.28, dy: earlier ? 0.32 : 0.68))
                let end = start.withOffset(CGVector(dx: 0, dy: earlier ? distance : -distance))
                start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.18)
                continue
            }
            if (nearby && attempt < 8) || turned || bounds.width <= 375 {
                // The first fields after a menu may be only one row outside
                // the viewport. A full fling can skip this row on SE.
                let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: earlier ? 0.34 : 0.63))
                let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: earlier ? 0.63 : 0.34))
                from.press(forDuration: 0.06, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.16)
                continue
            }
            let start = earlier ? top : bottom
            start.press(forDuration: 0.05, thenDragTo: earlier ? bottom : top,
                        withVelocity: .fast, thenHoldForDuration: 0.2)
        }
        XCTFail("\(reason) check-reveal FinanceUITests.swift:\(line)", file: file, line: line)
        return nil
    }

    private func press(_ control: XCUIElement, up: Bool = false, line: UInt = #line) {
        guard let row = reveal(control, up: up, line: line) else { return }
        if !row.enabled {
            XCTAssertTrue(control.wait(for: \.isEnabled, toEqual: true, timeout: 10), line: line)
        }
        control.tap()
    }

    func tap(_ key: String, up: Bool = false, line: UInt = #line) { press(item(key), up: up, line: line) }
    func tapButton(_ title: String, up: Bool = false, line: UInt = #line) { press(app.buttons[title].firstMatch, up: up, line: line) }
    func tapLabel(_ title: String, line: UInt = #line) { press(label(title), line: line) }
    func findLabel(_ title: String, containing: Bool = false, line: UInt = #line) {
        reveal(label(title, containing: containing), line: line)
    }

    private func select(_ option: XCUIElement, line: UInt) {
        XCTAssertTrue(option.waitForExistence(timeout: 8), "FinanceUITests.swift:\(line)", line: line)
        XCTAssertTrue(option.wait(for: \.isHittable, toEqual: true, timeout: 8), "FinanceUITests.swift:\(line)", line: line)
        option.tap()
    }

    func dialog(_ title: String, line: UInt = #line) {
        select(app.buttons[title].firstMatch, line: line)
    }

    func choose(_ control: String, _ option: String, up: Bool = false, line: UInt = #line) {
        switch control {
        case "pay.system":
            tapButton(control, up: up, line: line)
        case "pay.rounding.mode", "pay.rounding.scale":
            // SwiftUI exposes a menu picker either by its identifier or by
            // its localized button title followed by the current selection.
            let title = control == "pay.rounding.mode" ? "Способ" : "Знаков после запятой"
            let match = NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@",
                                    control, title, title + ",")
            let picker = app.buttons.matching(match).firstMatch
            press(picker, up: up, line: line)
        default:
            tap(control, up: up, line: line)
        }
        select(label(option), line: line)
    }

    private func showFullRow(_ control: XCUIElement, evidence: String? = nil, line: UInt = #line) {
        let navigation = app.navigationBars.firstMatch
        let upper = navigation.exists ? max(bounds.minY + 86, navigation.frame.maxY) : bounds.minY + 104
        let lower = bounds.maxY - 30
        for _ in 0..<10 {
            let rect = control.frame
            if rect.minY >= upper, rect.maxY <= lower, control.isHittable {
                if let evidence { capture(evidence) }
                XCTAssertGreaterThanOrEqual(rect.height, 44, "check-target-height", line: line)
                XCTAssertGreaterThanOrEqual(rect.width, 44, "check-target-width", line: line)
                return
            }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: 0.52))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.23, dy: rect.minY < upper ? 0.65 : 0.39))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        if let evidence { capture(evidence) }
        XCTFail("check-reveal", line: line)
    }

    func verifySystem(_ system: String) {
        check(app.buttons["pay.system"].firstMatch, up: true, line: #line) { $0.contains(system) }
    }

    func checkNewBase(_ system: String? = nil, screen: String) {
        XCTAssertTrue(app.alerts.firstMatch.waitForNonExistence(timeout: 8))
        if let system { verifySystem(system) }
        let field = input(matching: "identifier", key: "pay.base.name")
        guard let row = reveal(field, nearby: true) else { return }
        XCTAssertTrue(row.enabled)
        XCTAssertTrue((row.value ?? "").isEmpty)
        showFullRow(field, evidence: screen)
    }

    func checkMissingForecast(english: Bool) {
        let status = english ? "Insufficient information" : "Недостаточно данных"
        let row = item("pay.total.forecastNet")
        check(row, up: false, line: #line) {
            $0.contains(status) && !$0.contains("₽") && !$0.contains("RUB") && !$0.contains(where: { $0.isNumber })
        }
        frameForEvidence(row)
        let warning = label(english ? "Check rates, premium conditions and projected output."
                                    : "Проверьте тарифы, условия доплат и ожидаемую выработку.", containing: true)
        guard reveal(warning, nearby: true) != nil else { return }
        frameForEvidence(warning, includingPrevious: row, stayAboveTabs: true)
        if english { capture("payUnavailableEN") }
        else { capture("payUnavailableRU") }
    }

    func checkGrossCaption() {
        let gross = item("pay.inputs.after.forecast")
        check(gross, up: true, line: #line) { $0.contains("Прогноз до удержаний с учётом факта") }
        frameForEvidence(gross)
    }

    func capturePayGuidance() {
        let order = label("К сумме основных начислений добавляются надбавки сверху вниз.")
        let deductions = label("Затем по порядку вычитаются удержания.")
        let calendar = label("Расчётный период и даты выплат задаются отдельно. Оплата перерыва берётся из его записи.")
        let addTax = app.buttons["Добавить удержание"].firstMatch
        guard reveal(addTax, nearby: true) != nil else { return }
        showFullRow(addTax, evidence: "financeAddDeduction")
        guard reveal(order, nearby: true) != nil else { return }
        frameForEvidence(order)
        capture("financeOrderGuidance")
        guard reveal(deductions, nearby: true) != nil else { return }
        frameForEvidence(deductions)
        capture("financeDeductionGuidance")
        guard reveal(calendar, nearby: true) != nil else { return }
        frameForEvidence(calendar)
        capture("financePeriodGuidance")
    }

    func captureRounding() {
        let control = app.buttons["pay.rounding.mode"].firstMatch
        guard reveal(control, up: true) != nil else { return }
        showFullRow(control)
        capture("financeRounding")
    }

    func selectOvernight() {
        let choice = app.buttons["pay.sample.overnight"].firstMatch
        guard reveal(choice, nearby: true) != nil else { return }
        showFullRow(choice)
        choice.tap()
        XCTAssertTrue(choice.wait(for: \.isSelected, toEqual: true, timeout: 10))
        // Traverse the inserted controls before looking for the recalculated
        // result. A drag beginning on a compact date picker can open it.
        let next = app.buttons["pay.sample.addBreak"].firstMatch
        guard let row = reveal(next, nearby: true) else { return }
        XCTAssertTrue(row.enabled)
    }

    func addSampleBreak() {
        let button = app.buttons["pay.sample.addBreak"].firstMatch
        guard let current = reveal(button, up: true) else { return }
        XCTAssertTrue(current.enabled)
        XCTAssertTrue(current.text.contains("Добавить перерыв"))
        XCTAssertGreaterThanOrEqual(current.frame.height, 44)
        showFullRow(button)
        capture("financeAddBreak")
        button.tap()
    }

    func changeRoundingInDraft() {
        verifySystem("Фиксированная сумма")
        let name = input(matching: "identifier", key: "pay.base.name")
        guard let saved = reveal(name, nearby: true) else { return }
        XCTAssertEqual(saved.value, "Fixed")
        showFullRow(name, evidence: "financeFixedRestored")
        let header = app.buttons["pay.rounding.expand"].firstMatch
        guard let row = reveal(header, nearby: true) else { return }
        XCTAssertTrue(row.enabled && row.text.contains("Свёрнуто"), "check-rule-state")
        showFullRow(header, evidence: "financeRoundingRestored")
        header.tap()
        check(header, up: true, line: #line) { $0.contains("Развёрнуто") }
        check(app.buttons["pay.rounding.mode"].firstMatch, up: false, line: #line) {
            $0.contains("Ближайшее, половины к чётному")
        }
        choose("pay.rounding.mode", "Вниз")
        check(app.buttons["pay.rounding.mode"].firstMatch, up: false, line: #line) { $0.contains("Вниз") }
    }

    func checkBalanceExplanation() {
        let explanation = item("pay.total.balanceExplanation")
        guard let note = reveal(explanation, nearby: true) else { return }
        XCTAssertTrue(note.text.contains("отнесённых к этому периоду"))
        frameForEvidence(explanation, includingPrevious: item("pay.total.overpaid"), stayAboveTabs: true)
        capture("financeRestoredBalance")
    }

    func cancelReportExport(_ title: String, line: UInt = #line) {
        let saveNames = ["Сохранить", "Save"]
        let saveCommand = NSPredicate(format: "label IN %@", saveNames as NSArray)
        let saves = app.buttons.matching(saveCommand)
        let save = saves.firstMatch
        XCTAssertFalse(save.exists, "check-report-picker", line: line)
        tap("pay.export", line: line)
        let format = app.buttons[title].firstMatch
        XCTAssertTrue(format.wait(for: \.isHittable, toEqual: true, timeout: 10), "check-report-menu", line: line)
        format.tap()
        guard save.waitForExistence(timeout: 25) else {
            XCTFail("check-report-picker", line: line)
            return
        }
        XCTAssertFalse(item("pay.export.cancel").exists, line: line)
        guard saves.count == 1 else {
            print("Worktact step FinanceUITests.swift:\(#line)")
            XCTFail("check-report-ambiguous", line: line)
            return
        }
        func verifyDismissal() {
            XCTAssertTrue(save.waitForNonExistence(timeout: 12), "check-report-dismissed", line: line)
            let export = item("pay.export")
            XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 12), line: line)
            XCTAssertTrue(export.wait(for: \.isHittable, toEqual: true, timeout: 12), line: line)
            XCTAssertFalse(app.alerts["Не удалось сохранить отчёт"].exists, line: line)
        }

        // Keep diagnostic output limited to source lines and fixed tags.
        // Never publish the accessibility tree, filenames or a picker image.
        func reject(_ reason: String, at: UInt = #line) {
            print("Worktact step FinanceUITests.swift:\(at)")
            XCTFail(reason, line: line)
        }
        let bars = app.navigationBars.containing(NSPredicate(
            format: "elementType == %d AND label IN %@",
            XCUIElement.ElementType.button.rawValue, saveNames as NSArray
        ))
        guard bars.firstMatch.waitForExistence(timeout: 12) else {
            reject("check-report-bar")
            return
        }
        guard bars.count == 1 else {
            reject("check-report-ambiguous")
            return
        }
        let panel = bars.firstMatch
        let saveOnBar = panel.buttons.matching(saveCommand)
        guard saveOnBar.count == 1 else {
            reject("check-report-picker")
            return
        }
        let names = ["Отмена", "Отменить", "Закрыть", "Cancel", "Close"]
        let closeCommand = NSPredicate(format: "label IN[c] %@ OR identifier IN[c] %@",
                                       names as NSArray, names as NSArray)
        let matches = panel.buttons.matching(closeCommand)
        func known(_ name: String) -> Bool {
            names.contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }

        // A sheet may still be transitioning when Save first appears.
        // Require two measurements and the same unique panel before acting.
        let deadline = Date.now.addingTimeInterval(15)
        var previous: (panel: CGRect, save: CGRect)?
        var sawCancel = false
        repeat {
            if let frame = try? panel.snapshot().frame,
               let command = try? saveOnBar.firstMatch.snapshot().frame,
               let geometry = ReportPickerBar(panel: frame, screen: bounds, save: command) {
                if let prior = previous, ReportPickerBar.stable(frame, prior.panel),
                   ReportPickerBar.stable(command, prior.save) {
                    let choices = matches.allElementsBoundByIndex.filter { button in
                        guard let control = try? button.snapshot(),
                              control.identifier != "pay.export.cancel",
                              known(control.label) || (control.label.isEmpty && known(control.identifier)),
                              geometry.permitsCancel(control.frame) else { return false }
                        sawCancel = true
                        return control.isEnabled && button.isHittable
                    }
                    guard choices.count <= 1 else {
                        reject("check-report-ambiguous")
                        return
                    }
                    if let dismiss = choices.first {
                        guard saves.count == 1, bars.count == 1, saveOnBar.count == 1 else {
                            reject("check-report-ambiguous")
                            return
                        }
                        print("Worktact step FinanceUITests.swift:\(#line)")
                        dismiss.tap()
                        verifyDismissal()
                        return
                    }
                }
                previous = (frame, command)
            } else {
                previous = nil
            }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.25))
        } while Date.now < deadline

        guard !sawCancel else {
            reject("check-report-dismiss")
            return
        }
        guard saves.count == 1, bars.count == 1, saveOnBar.count == 1 else {
            reject("check-report-ambiguous")
            return
        }
        guard let prior = previous, let frame = try? panel.snapshot().frame,
              let command = try? saveOnBar.firstMatch.snapshot().frame,
              let geometry = ReportPickerBar(panel: frame, screen: bounds, save: command) else {
            reject("check-report-bar")
            return
        }
        guard ReportPickerBar.stable(frame, prior.panel), ReportPickerBar.stable(command, prior.save) else {
            reject("check-report-bar")
            return
        }
        var commands = [prior.save]
        for button in panel.buttons.allElementsBoundByIndex {
            guard let box = try? button.snapshot().frame else {
                reject("check-report-bar")
                return
            }
            commands.append(box)
        }
        // A container may have no default tap point. A continuous drag is
        // allowed only in a verified gap clear of all commands, never a row.
        guard let pull = geometry.pull(avoiding: commands) else {
            reject("check-report-bar")
            return
        }
        guard panel.isHittable || saveOnBar.firstMatch.isHittable else {
            reject("check-report-dismiss")
            return
        }
        guard saves.count == 1, bars.count == 1, saveOnBar.count == 1,
              let finalFrame = try? panel.snapshot().frame,
              let finalSave = try? saveOnBar.firstMatch.snapshot().frame,
              ReportPickerBar.stable(frame, finalFrame), ReportPickerBar.stable(command, finalSave) else {
            reject("check-report-bar")
            return
        }
        let start = panel.coordinate(withNormalizedOffset: CGVector(dx: pull.x, dy: pull.y))
        let end = start.withOffset(CGVector(dx: 0, dy: pull.distance))
        print("Worktact step FinanceUITests.swift:\(#line)")
        start.press(forDuration: 0.06, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.1)
        verifyDismissal()
    }

    func cancelReplacement() {
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.buttons["Заменить"].exists)
        select(alert.buttons["Отмена"], line: #line)
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        XCTAssertTrue(cancel.exists)
    }

    func verifyRetainedBase(_ name: String) {
        let field = input(matching: "identifier", key: "pay.base.name")
        guard let current = reveal(field, nearby: true) else { return }
        XCTAssertEqual(current.value, name)
        showFullRow(field, evidence: "financeFixedRetained")
        let amount = input(matching: "label", key: "Сумма")
        XCTAssertEqual(reveal(amount, nearby: true)?.value, "350")
        let unit = input(matching: "label", key: "Название единицы")
        XCTAssertEqual(reveal(unit, nearby: true)?.value, "Shift")
        // The changed mode proves we kept the unsaved draft, not a reload.
        check(app.buttons["pay.rounding.mode"].firstMatch, up: false, line: #line) { $0.contains("Вниз") }
        choose("pay.rounding.mode", "Ближайшее, половины к чётному")
        check(app.buttons["pay.rounding.mode"].firstMatch, up: false, line: #line) {
            $0.contains("Ближайшее, половины к чётному")
        }
    }

    func selectUnpaidBreak() {
        let match = NSPredicate(format: "identifier == %@ OR label == %@ OR label BEGINSWITH %@",
                                "pay.sample.breakPaid", "Оплата перерыва", "Оплата перерыва,")
        let picker = app.buttons.matching(match).firstMatch
        check(picker, up: false, line: #line) { $0.contains("Выберите") }
        showFullRow(picker, evidence: "financeBreakChoice")
        press(picker)
        select(label("Не оплачивается"), line: #line)
        check(picker, up: false, line: #line) { $0.contains("Не оплачивается") }
        showFullRow(picker, evidence: "financeBreakUnpaid")
    }

    func add(_ title: String, _ kind: String, afterGuidance: Bool = false, line: UInt = #line) {
        let button = app.buttons[title].firstMatch
        guard reveal(button, up: afterGuidance, nearby: true, line: line) != nil else { return }
        frameForEvidence(button)
        showFullRow(button, evidence: afterGuidance ? "financeAddPremium" : nil, line: line)
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 10), "check-rule-enabled", line: line)
        button.tap()
        let option = app.buttons[kind].firstMatch
        let present = option.waitForExistence(timeout: 8)
        let reachable = present && option.wait(for: \.isHittable, toEqual: true, timeout: 8)
        if afterGuidance { capture("financePremiumChoices") }
        XCTAssertTrue(present, "check-option-present", line: line)
        guard present else { return }
        XCTAssertTrue(option.isEnabled, "check-option-enabled", line: line)
        XCTAssertTrue(reachable, "check-option-reachable", line: line)
        guard reachable else { return }
        option.tap()
    }

    func reviewInstant(since start: Date, line: UInt = #line) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let firstYear = calendar.component(.year, from: start)
        check(item("pay.inputs.instant"), up: false, line: line) { text in
            let year = calendar.component(.year, from: .now)
            return text.contains("Расчёт на момент") &&
                (text.contains(String(firstYear)) || text.contains(String(year))) &&
                text.range(of: #"[0-9]{1,2}:[0-9]{2}:[0-9]{2}"#, options: .regularExpression) != nil
        }
    }

    func changeAccrualAfterConfirmation(line: UInt = #line) {
        toggle("pay.inputs.accrual", enabled: true, up: true, line: line)
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: false, timeout: 8))
        let confirm = app.switches["pay.inputs.confirm"].firstMatch
        let row = reveal(confirm, line: line)
        XCTAssertEqual(row?.value, "0", line: line)
    }

    func turnOn(_ key: String, line: UInt = #line) {
        toggle(key, enabled: true, up: false, line: line)
    }

    func captureBlockedConflict() {
        let confirmation = app.switches["pay.confirmEffective"].firstMatch
        guard reveal(confirmation) != nil else { return }
        // The confirmation ends the form. It cannot always scroll to the centre.
        frameForEvidence(confirmation, lastRow: true)
        XCTAssertEqual(confirmation.value as? String, "1")
        XCTAssertFalse(save.isEnabled)
        capture("financeConflictConfirmed")

        let message = "Устраните конфликт в примере перед сохранением."
        let warning = label(message, containing: true)
        guard reveal(warning, up: true) != nil else { return }
        frameForEvidence(warning)
        XCTAssertTrue(warning.label.contains(message))
        XCTAssertFalse(save.isEnabled)
        capture("financeConflict")

        let names = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "pay.conflict.component."))
        let bonus = names.matching(NSPredicate(format: "label == %@", "Bonus")).firstMatch
        let extra = names.matching(NSPredicate(format: "label == %@", "Extra")).firstMatch
        guard reveal(bonus, up: true, nearby: true) != nil else { return }
        frameForEvidence(bonus, includingPrevious: extra)
        XCTAssertNotEqual(extra.identifier, bonus.identifier)
        let suffix = String(bonus.identifier.dropFirst("pay.conflict.component.".count))
        XCTAssertNotNil(UUID(uuidString: suffix))
        ruleID = "pay.addition.enabled." + suffix
        capture("financeConflictNames")

        let reason = label("На одни часы претендуют несколько надбавок.", containing: true)
        guard reveal(reason, up: true, nearby: true) != nil else { return }
        frameForEvidence(reason)
        XCTAssertFalse(save.isEnabled)
        capture("financeConflictReason")
    }

    enum Rule { case addition, deduction }
    private var ruleID: String?

    func setRule(_ group: Rule, enabled: Bool, line: UInt = #line) {
        let prefix = group == .addition ? "pay.addition.enabled." : "pay.deduction.enabled."
        let match = NSPredicate(format: "identifier BEGINSWITH %@", prefix)
        let expanded = app.switches.matching(match).firstMatch
        guard let row = reveal(expanded, up: true, line: line) else { return }
        XCTAssertNotNil(UUID(uuidString: String(row.identifier.dropFirst(prefix.count))))
        if let ruleID { XCTAssertEqual(row.identifier, ruleID) }
        else { ruleID = row.identifier }

        let control = app.switches[row.identifier].firstMatch
        frameForEvidence(control)
        XCTAssertTrue(control.isEnabled, "check-rule-enabled")
        XCTAssertEqual(control.value as? String, enabled ? "0" : "1")
        if group == .addition && !enabled { capture("financeRuleBefore") }
        // Changing this switch inserts or removes both the inputs and the
        // overlap section. Reacquire the same component without a second tap.
        control.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        guard reveal(control, up: true, nearby: true, line: line) != nil else { return }
        frameForEvidence(control)
        XCTAssertTrue(until { control.exists && control.value as? String == (enabled ? "1" : "0") },
                      "check-rule-state")
        XCTAssertTrue(control.isHittable)
        if group == .addition {
            if enabled { capture("financeRuleResumed") }
            else { capture("financeRulePaused") }
        } else if !enabled {
            capture("financeDeductionPaused")
        }
    }

    private func toggle(_ key: String, enabled: Bool, up: Bool, line: UInt) {
        let toggle = app.switches[key].firstMatch
        guard let row = reveal(toggle, up: up, line: line) else { return }
        XCTAssertTrue(row.enabled, line: line)
        XCTAssertEqual(row.value, enabled ? "0" : "1", line: line)
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.90, dy: 0.5)).tap()
        XCTAssertTrue(until { toggle.exists && toggle.value as? String == (enabled ? "1" : "0") }, line: line)
    }

    func enter(_ text: String, id: String, line: UInt = #line) {
        type(text, matching: "identifier", key: id, up: false, line: line)
    }

    func enter(_ text: String, label: String, up: Bool = false, line: UInt = #line) {
        type(text, matching: "label", key: label, up: up, line: line)
    }

    private func input(matching property: String, key: String) -> XCUIElement {
        let selector = NSPredicate(format: "%K == %@ AND (elementType == %d OR elementType == %d)",
                                   property, key, XCUIElement.ElementType.textField.rawValue,
                                   XCUIElement.ElementType.textView.rawValue)
        return app.descendants(matching: .any).matching(selector).firstMatch
    }

    private func type(_ text: String, matching property: String, key: String, up: Bool, line: UInt) {
        let field = input(matching: property, key: key)
        // Measure the editable surface itself, including rates, quantities
        // and posting notes. A surrounding list cell is not the input.
        _ = field.waitForExistence(timeout: 3)
        guard let row = reveal(field, up: up, nearby: true, line: line) else { return }
        XCTAssertTrue(row.enabled, line: line)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44, "check-target-height", line: line)
        XCTAssertGreaterThanOrEqual(row.frame.width, 44, "check-target-width", line: line)
        field.tap()
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 12), "check-editor-keyboard", line: line)
        XCTAssertTrue(field.isHittable, "check-editor-focus", line: line)
        field.typeText(text)
        WorkspaceViewport(app).waitForValue(text, in: field)
        if keyboard.exists {
            let done = WorkspaceViewport(app).keyboardDone(line: line)
            if key == "pay.base.name" || key.hasPrefix("posting.") {
                XCTAssertTrue(until { field.frame.maxY <= min(done.frame.minY, keyboard.frame.minY) },
                              "check-editor-clearance", line: line)
                XCTAssertLessThanOrEqual(field.frame.maxY, done.frame.minY, line: line)
            }
            XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 8))
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 8))
        }
        XCTAssertEqual(field.value as? String, text, line: line)
    }

    func open(_ action: String, trial: Bool = false, fromTotals: Bool = false, line: UInt = #line) {
        // checkEvents positions the history count below rules and periods.
        let up = !fromTotals && (action == "pay.rules" || action == "pay.period")
        if action == "pay.period" {
            let primary = app.buttons[action].firstMatch
            guard let row = reveal(primary, up: up, nearby: true, line: line) else { return }
            XCTAssertTrue(row.text.contains("Выберите расчётный период"), line: line)
            XCTAssertEqual(app.buttons.matching(identifier: action).count, 1, line: line)
            showFullRow(primary, line: line)
        }
        tapButton(action, up: up, line: line)
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        editing = true
        if trial {
            XCTAssertFalse(save.exists)
        } else {
            XCTAssertTrue(save.waitForExistence(timeout: 8))
            XCTAssertFalse(save.isEnabled)
        }
    }

    func openPlanned(_ prefix: String, line: UInt = #line) throws -> UUID {
        tap("pay.future", line: line)
        let action = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        let row = try XCTUnwrap(reveal(action, line: line))
        let id = try XCTUnwrap(UUID(uuidString: String(row.identifier.dropFirst(prefix.count))))
        if !row.enabled {
            XCTAssertTrue(action.wait(for: \.isEnabled, toEqual: true, timeout: 10), line: line)
        }
        action.tap()
        editing = true
        XCTAssertTrue(cancel.waitForExistence(timeout: 10))
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        return id
    }

    func base(_ name: String, rate: String, field: String) {
        // The base editor is the only expanded component at this step.
        // Match the native multiline text control as in the keyboard test.
        enter(name, id: "pay.base.name")
        enter(rate, label: field)
    }

    func rounding() {
        tapButton("pay.rounding.expand")
        choose("pay.rounding.mode", "Ближайшее, половины к чётному")
        check(app.buttons["pay.rounding.mode"].firstMatch, up: false, line: #line) {
            $0.contains("Ближайшее, половины к чётному")
        }
        choose("pay.rounding.scale", "2")
        check(app.buttons["pay.rounding.scale"].firstMatch, up: false, line: #line) {
            $0.filter(\.isNumber) == "2"
        }
    }

    func confirmVersion(blocked: Bool = false, fromComparison: Bool = false) {
        let effective = item("pay.effective")
        let review = app.buttons["pay.reviewEffective"].firstMatch
        var stamp: String?
        if fromComparison {
            guard let row = reveal(review, nearby: true) else { return }
            XCTAssertTrue(row.enabled)
            XCTAssertEqual(review.label, "Изменить начало действия")
            stamp = row.value
            XCTAssertTrue(stamp?.contains("+0000") == true, "check-effective-offset")
            showFullRow(review, evidence: "financeReviewEffective")
            review.tap()
            XCTAssertTrue(effective.wait(for: \.isHittable, toEqual: true, timeout: 10), "check-effective-return")
        }
        let date = reveal(effective, up: fromComparison, nearby: fromComparison)
        XCTAssertTrue(date?.enabled == true)
        if fromComparison {
            capture("financeEditEffective")
            guard let unchanged = reveal(review, nearby: true) else { return }
            XCTAssertEqual(unchanged.value, stamp, "check-effective-unchanged")
        }
        XCTAssertFalse(save.isEnabled)
        turnOn("pay.confirmEffective")
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: !blocked, timeout: 10))
    }

    func discard() {
        XCTAssertTrue(cancel.isHittable)
        cancel.tap()
        dialog("Не сохранять")
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 10))
        editing = false
    }

    func commit(events: Int, line: UInt = #line) {
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertTrue(save.isHittable)
        save.tap()
        // The Save button alone can vanish while the write is still in progress.
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 15))
        editing = false
        checkEvents(events, line: line)
    }

    private func until(_ ready: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(8)
        while Date.now < deadline {
            if ready() { return true }
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.12))
        }
        return ready()
    }

    private func check(_ node: XCUIElement, up: Bool, file: StaticString = #filePath, line: UInt,
                       matches: (String) -> Bool) {
        guard let first = reveal(node, up: up, file: file, line: line) else { return }
        // Use the snapshot from reveal if the amount has already settled.
        // A recalculation can update the label and value asynchronously.
        let found = matches(first.text) || until {
            guard let next = Reading(node) else { return false }
            return matches(next.text)
        }
        XCTAssertTrue(found, "FinanceUITests.swift:\(line)", file: file, line: line)
    }

    func checkEvents(_ count: Int, up: Bool = false, line: UInt = #line) {
        check(item("pay.history.count"), up: up, line: line) {
            $0.filter(\.isNumber) == String(count)
        }
    }

    func expectUnknown(_ key: String, line: UInt = #line) {
        check(item(key), up: false, line: line) {
            $0.contains("Недостаточно данных") && !$0.contains("RUB") && !$0.contains("₽")
        }
    }

    func expectIncomplete(line: UInt = #line) {
        check(item("pay.estimate.net"), up: false, line: line) {
            $0.contains("Неполные данные") && !$0.contains("RUB") && !$0.contains("₽")
        }
    }

    func enterSampleQuantity(_ text: String, label: String, up: Bool = false, line: UInt = #line) {
        let field = input(matching: "label", key: label)
        guard reveal(field, up: up, nearby: true, line: line) != nil else { return }
        // After inspecting the result, a sliver of the editor below the sheet
        // header can be hittable. Center the whole input before the single tap.
        frameForEvidence(field)
        XCTAssertTrue((field.value as? String ?? "").isEmpty, "check-sample-empty", line: line)
        enter(text, label: label, up: up, line: line)
    }

    func money(_ key: String, _ expected: String, up: Bool = false,
               caption: String? = nil,
               file: StaticString = #filePath, line: UInt = #line) {
        // Match the entire signed amount, including all digits and the currency.
        // PayCheck uses a fixed scale. The statement drops insignificant zeros.
        check(item(key), up: up, file: file, line: line) { value in
            if let caption, !value.contains(caption) { return false }
            let text = value.filter { !$0.isWhitespace }
                .replacingOccurrences(of: ",", with: ".")
                .replacingOccurrences(of: "₽", with: "RUB")
            guard let range = text.range(of: #"[-+−]?[0-9]+(?:\.[0-9]+)?RUB"#, options: .regularExpression)
            else { return false }
            return String(text[range]) == expected + "RUB"
        }
    }

    private func frameForEvidence(_ row: XCUIElement, includingPrevious previous: XCUIElement? = nil,
                                  lastRow: Bool = false, stayAboveTabs: Bool = false) {
        let bar = app.navigationBars.firstMatch
        let top = max(bounds.minY + 100, bar.exists ? bar.frame.maxY + 8 : bounds.minY + 100)
        for _ in 0..<12 {
            var rect = row.frame
            var foundPrevious = true
            if let previous {
                let prior = previous.exists ? previous.frame : .zero
                foundPrevious = !prior.isEmpty
                if foundPrevious { rect = rect.union(prior) }
            }
            let y = (rect.midY - bounds.minY) / bounds.height
            let limit = stayAboveTabs ? app.tabBars.firstMatch.frame.minY - 8 : bounds.maxY - (lastRow ? 10 : 100)
            let clearOfBottom = rect.maxY <= limit
            if foundPrevious, !rect.isEmpty, rect.minY >= top, clearOfBottom,
               lastRow || stayAboveTabs || (0.32...0.60).contains(y), row.isHittable, previous?.isHittable != false { return }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.52))
            let earlier = !foundPrevious || rect.minY < top || y < 0.32
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: earlier ? 0.66 : 0.38))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.15)
        }
        XCTFail("check-reveal")
    }

    func checkTodayPrivacy() {
        func tab(_ name: String) {
            let button = app.tabBars.buttons[name].firstMatch
            XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 12))
            button.tap()
        }
        func visibleIncome(_ evidence: String) {
            tab("Сегодня")
            let scope = item("today.income.periodOnly")
            XCTAssertTrue(scope.waitForExistence(timeout: 15))
            guard let explanation = reveal(scope, nearby: true) else { return }
            XCTAssertTrue(explanation.text.contains("Отдельной суммы за смену нет."))
            XCTAssertFalse(item("today.income.time.RUB").exists)
            frameForEvidence(scope, includingPrevious: item("today.income.shift"), stayAboveTabs: true)
            if evidence == "todayIncomeShown" { capture("todayShiftScope") }
            let amount = item("today.income.gross")
            XCTAssertTrue(amount.waitForExistence(timeout: 15))
            money("today.income.gross", "15")
            money("today.income.net", "13.5")
            frameForEvidence(item("today.income.net"), includingPrevious: amount, stayAboveTabs: true)
            let valuedAt = item("today.income.valuedAt")
            XCTAssertTrue(valuedAt.waitForExistence(timeout: 10))
            XCTAssertFalse(valuedAt.label.isEmpty)
            frameForEvidence(valuedAt, includingPrevious: amount, stayAboveTabs: true)
            XCTAssertTrue(item("today.income.net").isHittable)
            capture(evidence)
        }
        func hiddenIncome(_ evidence: String) {
            tab("Сегодня")
            XCTAssertTrue(app.buttons["shift.break.start"].firstMatch.waitForExistence(timeout: 15), "check-work-active")
            let history = item("work.history")
            guard reveal(history, nearby: true) != nil else { return }
            frameForEvidence(history, stayAboveTabs: true)
            XCTAssertTrue(app.tabBars.buttons["Заработок"].firstMatch.exists)
            for id in ["today.income.title", "today.income.gross", "today.income.net", "today.income.shift",
                       "today.income.periodOnly", "today.income.time.RUB", "today.income.valuedAt"] {
                XCTAssertFalse(item(id).exists, "check-private-card")
            }
            let currency = NSPredicate(format: "label CONTAINS %@ OR label CONTAINS %@", "RUB", "₽")
            XCTAssertFalse(app.staticTexts.matching(currency).firstMatch.exists, "check-private-card")
            capture(evidence)
        }
        func hide(_ value: Bool) {
            tab("Ещё")
            let key = "privacy.today.income"
            let choice = app.switches[key].firstMatch
            guard let current = reveal(choice, nearby: true) else { return }
            XCTAssertEqual(current.value, value ? "0" : "1")
            frameForEvidence(choice, stayAboveTabs: true)
            showFullRow(choice)
            XCTAssertTrue(choice.isEnabled)
            choice.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertTrue(until { choice.exists && choice.value as? String == (value ? "1" : "0") },
                          "check-switch-state")
        }
        visibleIncome("todayIncomeShown")
        hide(true)
        hiddenIncome("todayIncomeHidden")
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "check-terminated")
        app.launch()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 20), "check-foreground")
        hiddenIncome("todayIncomePrivateRestart")
        tab("Заработок")
        money("pay.total.gross", "15")
        hide(false)
        visibleIncome("todayIncomeRestored")
        tab("Заработок")
        checkEvents(3)
    }

    func checkHourlyShift() {
        let key = "today.income.time.RUB"
        let amount = item(key)
        XCTAssertTrue(amount.waitForExistence(timeout: 15))
        money(key, "1")
        XCTAssertTrue(amount.label.contains("Sample A") && amount.label.contains("За смену до удержаний"))
        XCTAssertEqual(item("today.income.owner").label, "Sample A")
        XCTAssertFalse(item("today.income.periodOnly").exists)
        frameForEvidence(amount, includingPrevious: item("today.income.shift"), stayAboveTabs: true)
        capture("todayHourlyShift")
        money("today.income.gross", "3")
        XCTAssertTrue(item("today.income.gross").label.contains("За период до удержаний"))
        money("today.income.net", "3")
        XCTAssertTrue(item("today.income.net").label.contains("За период на руки"))
    }

    func cancelAllocationRemoval() {
        let prefix = "posting.part.remove."
        let remove = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", prefix)).firstMatch
        guard let action = reveal(remove, nearby: true) else { return }
        let owner = String(action.identifier.dropFirst(prefix.count))
        XCTAssertNotNil(UUID(uuidString: owner))
        XCTAssertTrue(action.text.contains("Убрать часть 1") && action.text.contains("125,5 RUB"))
        XCTAssertFalse(action.text.contains("Период не выбран"))
        XCTAssertGreaterThanOrEqual(action.frame.height, 44, "check-target-height")
        remove.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        let cancel = alert.buttons["Отмена"].firstMatch
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertTrue(alert.buttons["Убрать"].isHittable)
        capture("financeKeepAllocation")
        cancel.tap()
        XCTAssertTrue(alert.waitForNonExistence(timeout: 8))
        XCTAssertTrue(item(action.identifier).waitForExistence(timeout: 8))
        let field = input(matching: "identifier", key: "posting.part." + owner)
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        XCTAssertEqual(field.value as? String, "125,5")
    }

    func checkSettlement(forecast: String, up: Bool, line: UInt = #line) {
        let amounts = [("pay.total.gross", "0"), ("pay.total.forecast", forecast),
                       ("pay.total.forecastNet", forecast),
                       ("pay.total.paid", "125.5"), ("pay.total.overpaid", "125.5")]
        for (key, value) in up ? Array(amounts.reversed()) : amounts {
            money(key, value, up: up, line: line)
            if !up {
                if key == "pay.total.gross" { capture("financeRestoredActual") }
                if key == "pay.total.forecastNet" {
                    frameForEvidence(item("pay.total.forecastNet"))
                    capture("financeRestoredForecast")
                }
            }
        }
    }

    func selectToday() -> DateInterval {
        let control = item("pay.period.anchor")
        reveal(control)
        let before = Date.now
        control.tap()
        return DateInterval(start: before, end: .now)
    }

    func selectPeriod(anchored window: DateInterval, line: UInt = #line) {
        let style = Date.FormatStyle(date: .abbreviated, time: .omitted, locale: Locale(identifier: "ru_RU"),
                                     calendar: Calendar(identifier: .gregorian), timeZone: .gmt)
        // If the tap straddled midnight, exactly one UTC date can anchor this 30-day schedule.
        let choices = [window.start, window.end].map { start in
            start.formatted(style) + " – " + start.addingTimeInterval(29 * 86_400).formatted(style)
        }
        tap("posting.period", line: line)
        let current = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label IN %@", choices as NSArray)).firstMatch
        select(current, line: line)
    }

    func checkReceiptHistory(note: String, allocated: String) {
        let row = item("pay.history.note")
        reveal(row)
        XCTAssertEqual(row.label, note)
        let date = item("pay.history.date")
        guard let stamp = reveal(date, nearby: true) else { return }
        XCTAssertFalse(stamp.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        money("pay.history.allocated", allocated)
        let credited = item("pay.history.allocated")
        frameForEvidence(credited, includingPrevious: row, stayAboveTabs: true)
        XCTAssertGreaterThanOrEqual(date.frame.minY, row.frame.minY)
        XCTAssertLessThanOrEqual(date.frame.maxY, credited.frame.maxY)
    }
}
