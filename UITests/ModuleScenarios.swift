import XCTest

/// Scroll inside the open menu, never the sheet behind it. Large text can
/// leave only the first few choices visible on the smaller simulator.
@MainActor
func selectFieldKind(_ title: String, in app: XCUIApplication,
                     file: StaticString = #filePath, line: UInt = #line) {
    let choices = ["Строка", "Многострочный текст", "Число", "Флажок", "Один вариант",
                   "Дата", "Время", "Дата и время", "Фотография"]
    guard let destination = choices.firstIndex(of: title) else {
        XCTFail("Unknown field type", file: file, line: line)
        return
    }
    let item = app.buttons[title].firstMatch
    for _ in 0..<6 {
        if item.exists && item.isHittable { item.tap(); return }
        // Start in the middle. Lazy menus may expose only one end of the
        // list. Do not fetch two AX snapshots for every row on every swipe.
        let order = choices.indices.sorted { abs($0 - choices.count / 2) < abs($1 - choices.count / 2) }
        guard let index = order.first(where: { index in
            let button = app.buttons[choices[index]].firstMatch
            return button.exists && button.isHittable
        }) else {
            RunLoop.current.run(until: Date.now.addingTimeInterval(0.25))
            continue
        }
        let anchor = app.buttons[choices[index]].firstMatch
        if index == destination { anchor.tap(); return }
        if index < destination { anchor.swipeUp(velocity: .slow) }
        else { anchor.swipeDown(velocity: .slow) }
    }
    XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 8), file: file, line: line)
    item.tap()
}

/// A fresh simulator store per test. Relaunch must preserve its URL, the
/// launch flags, and all writes made through the app.
@MainActor private func openModule(_ app: XCUIApplication, work: Bool, restarting: Bool,
                                   production: Bool = false, english: Bool = false) throws {
    if restarting {
        XCTAssertTrue(app.launchArguments.contains("-SyntheticUITest"))
        let flag = try XCTUnwrap(app.launchArguments.firstIndex(of: "-SyntheticScenario"))
        _ = try XCTUnwrap(app.launchArguments.dropFirst(flag + 1).first.flatMap { UUID(uuidString: $0) })
        print("Worktact step ModuleScenarios.swift:\(#line)")
        app.terminate()
        print("Worktact step ModuleScenarios.swift:\(#line)")
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 20), "check-terminated")
    } else {
        app.launchArguments = ["-SyntheticUITest", "-SyntheticScenario", UUID().uuidString,
                               work ? "-JournalScenario" : "-PayScenario",
                               "-AppleLanguages", english ? "(en)" : "(ru)",
                               "-AppleLocale", english ? "en_GB" : "ru_RU"]
        if production { app.launchArguments.append("-ProductionScenario") }
    }
    // Separate synchronous XCTest calls from the state waits. Never log
    // arguments, scenario identifiers, store paths or process details.
    print("Worktact step ModuleScenarios.swift:\(#line)")
    app.launch()
    print("Worktact step ModuleScenarios.swift:\(#line)")
    XCTAssertTrue(app.wait(for: .runningForeground, timeout: 30), "check-foreground")
    // The process enters the foreground before the asynchronous store
    // open, migrations and fixture writes finish. Wait for the actual shell,
    // then independently require the tab in the requested language.
    print("Worktact step ModuleScenarios.swift:\(#line)")
    XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 25), "check-module-shell")
    print("Worktact step ModuleScenarios.swift:\(#line)")
    let englishPay = app.launchArguments.contains("en_GB")
    let tab = app.tabBars.buttons[work ? "Работа" : (englishPay ? "Earnings" : "Заработок")].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 25), "check-profile")
    if work || app.launchArguments.contains("-ProductionScenario") {
        XCTAssertTrue(app.buttons["shift.break.start"].firstMatch.waitForExistence(timeout: 15), "check-work-active")
    }
    XCTAssertTrue(tab.wait(for: \.isHittable, toEqual: true, timeout: 12), "check-profile-ready")
    tab.tap()
    if work {
        // Wait for the destination navigation stack before querying the
        // journal list. A relaunch rebuilds both the root and the list.
        print("Worktact step ModuleScenarios.swift:\(#line)")
        XCTAssertTrue(tab.wait(for: \.isSelected, toEqual: true, timeout: 15), "check-module-tab")
        XCTAssertTrue(app.navigationBars["Работа"].firstMatch.waitForExistence(timeout: 15), "check-module-title")
        print("Worktact step ModuleScenarios.swift:\(#line)")
    }
    let key = work ? "workspace.new" : (app.launchArguments.contains("-ProductionScenario") ? "pay.inputs" : "pay.rules")
    let loaded = app.buttons[key].firstMatch
    if loaded.waitForExistence(timeout: work || !restarting ? 25 : 5) { return }
    if !work {
        // A saved calendar can put actions several viewports below the
        // overview. SwiftUI may not instantiate the button until we scroll.
        let upper = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.24))
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.79))
        for _ in 0..<24 {
            if loaded.exists { break }
            lower.press(forDuration: 0.05, thenDragTo: upper, withVelocity: .default, thenHoldForDuration: 0.15)
        }
        // Restore the initial reading position for the settlement checks.
        XCTAssertTrue(loaded.exists, "check-module-open")
        let profile = app.buttons["profiles.menu"].firstMatch
        for _ in 0..<24 {
            if profile.exists && profile.isHittable { break }
            upper.press(forDuration: 0.05, thenDragTo: lower, withVelocity: .default, thenHoldForDuration: 0.15)
        }
        XCTAssertTrue(profile.isHittable, "check-profile-ready")
        return
    }
    XCTFail("check-module-open")
}

extension XCTestCase {
    @MainActor func openPayHome(_ app: XCUIApplication, restarting: Bool, production: Bool = false,
                                english: Bool = false) throws {
        try openModule(app, work: false, restarting: restarting, production: production, english: english)
    }

    @MainActor func openWorkspace(_ app: XCUIApplication, restarting: Bool) throws {
        try openModule(app, work: true, restarting: restarting)
    }
}
