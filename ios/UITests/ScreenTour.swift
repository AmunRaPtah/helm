import XCTest

/// Opens each screen against the fixture server and saves a screenshot.
/// Run by .github/workflows/ui-check.yml. All data is invented.
final class ScreenTour: XCTestCase {
    private enum Tab: Int { case chats = 0, box = 1, files = 2, drop = 3, mission = 5 }

    override func setUp() {
        continueAfterFailure = true
    }

    @discardableResult
    private func launch(tab: Tab? = nil, chat: String? = nil, env: [String: String] = [:], args: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchEnvironment["HELM_SERVER"] = ProcessInfo.processInfo.environment["HELM_FIXTURE"] ?? "http://127.0.0.1:3340"
        if let tab { app.launchEnvironment["HELM_TAB"] = String(tab.rawValue) }
        if let chat { app.launchEnvironment["HELM_CHAT"] = chat }
        app.launchEnvironment.merge(env) { $1 }
        app.launchArguments += args
        app.launch()
        return app
    }

    private func shoot(_ name: String, after seconds: TimeInterval = 3) {
        Thread.sleep(forTimeInterval: seconds)
        let png = XCUIScreen.main.screenshot().pngRepresentation
        guard let dir = ProcessInfo.processInfo.environment["SHOT_DIR"] else { return }
        do {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        } catch { XCTFail("could not save \(name): \(error)") }
    }

    func testTabs() {
        launch(tab: .chats); shoot("01-chats", after: 5)
        launch(tab: .mission); shoot("02-mission")
        launch(tab: .drop); shoot("03-drop")
        launch(tab: .box); shoot("04-box")
        launch(tab: .files); shoot("05-files")
    }

    func testChats() {
        for (i, id) in ["running", "done", "many", "failed", "output"].enumerated() {
            launch(chat: "demo-\(id)")
            shoot("1\(i)-chat-\(id)", after: 4)
        }
    }

    func testLargeText() {
        let size = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"]
        launch(tab: .chats, args: size); shoot("20-chats-xxl")
        launch(chat: "demo-done", args: size); shoot("21-chat-xxl")
    }

    /// The floating tab bar: switching, hiding on push, coming back, keyboard.
    func testShell() {
        let app = launch(tab: .chats)
        let tab = { (name: String) in app.buttons["tab-\(name)"] }
        XCTAssertTrue(tab("chats").waitForExistence(timeout: 10))

        for name in ["mission", "drop", "box", "files", "chats", "files", "box", "mission"] { tab(name).tap() }
        XCTAssertTrue(tab("mission").isSelected)
        shoot("30-shell-mission")
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        shoot("31-shell-mission-end", after: 1)
        tab("mission").tap()
        shoot("32-shell-mission-top", after: 1)

        tab("files").tap()
        app.staticTexts["Projects"].firstMatch.tap()
        XCTAssertTrue(tab("files").waitForNonExistence(timeout: 3), "bar stays up over a pushed screen")
        shoot("33-shell-pushed", after: 1)
        // Edge swipe back.
        let edge = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(tab("files").waitForExistence(timeout: 3), "bar does not come back")
        shoot("34-shell-popped", after: 1)

        tab("box").tap()
        for _ in 0..<6 { app.swipeUp(velocity: .fast) }
        shoot("35-shell-box-end", after: 1)

        tab("drop").tap()
        app.textFields.firstMatch.exists ? app.textFields.firstMatch.tap() : app.textViews.firstMatch.tap()
        shoot("36-shell-drop-keyboard", after: 2)
    }

    /// Composer button states, collapsed system events, the scroll pill, a live turn.
    func testChatThread() {
        var app = launch(chat: "demo-running")
        let action = app.buttons["composer-action"]
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        let toStop = expectation(for: NSPredicate(format: "label == 'Stop'"), evaluatedWith: action)
        wait(for: [toStop], timeout: 8)
        app.descendants(matching: .any)["composer-field"].firstMatch.tap()
        app.typeText("Then run the tests")
        XCTAssertNotEqual(action.label, "Stop", "button does not change once there is text")
        shoot("40-thread-composer", after: 1)

        app = launch(chat: "demo-done")
        let system = app.descendants(matching: .any)["system-events"].firstMatch
        XCTAssertTrue(system.waitForExistence(timeout: 10))
        system.tap()
        shoot("41-thread-system", after: 1)

        app = launch(chat: "demo-long")
        XCTAssertTrue(app.buttons["composer-action"].waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        for _ in 0..<3 { app.swipeDown(velocity: .fast) }
        let jump = app.buttons["jump-to-bottom"]
        XCTAssertTrue(jump.waitForExistence(timeout: 4))
        shoot("42-thread-scrolled", after: 1)
        jump.tap()
        XCTAssertTrue(jump.waitForNonExistence(timeout: 4), "pill stays after jumping down")

        app = launch(chat: "demo-live")
        app.descendants(matching: .any)["composer-field"].firstMatch.tap()
        app.typeText("Plan it")
        app.buttons["composer-action"].tap()
        shoot("43-thread-live-start", after: 2)
        shoot("44-thread-live-steps", after: 3)
        shoot("45-thread-live-done", after: 9)
    }

    /// Activity cards (12 steps folded and open, a failure, a long command) and the output sheet.
    func testActivity() {
        let any = { (app: XCUIApplication, id: String) in app.descendants(matching: .any)[id].firstMatch }

        var app = launch(chat: "demo-many")
        let fold = app.buttons["earlier-steps"].firstMatch
        XCTAssertTrue(fold.waitForExistence(timeout: 10), "12 steps are not folded")
        XCTAssertFalse(app.buttons["step-1"].exists)
        shoot("50-activity-folded", after: 1)
        fold.tap()
        XCTAssertTrue(app.buttons["step-1"].waitForExistence(timeout: 4))
        shoot("51-activity-open", after: 1)

        app = launch(chat: "demo-failed")
        XCTAssertTrue(app.buttons["activity-retry"].waitForExistence(timeout: 10), "no Retry on a failed turn")
        shoot("52-activity-failed", after: 1)
        app.buttons["show-output-2"].tap()
        XCTAssertTrue(any(app, "output-text").waitForExistence(timeout: 6))
        shoot("53-output-failed", after: 1)

        app = launch(chat: "demo-output")
        let show = app.buttons["show-output-1"]
        XCTAssertTrue(app.buttons["step-1"].waitForExistence(timeout: 10))
        if !show.exists { app.buttons["step-1"].tap() }
        XCTAssertTrue(show.waitForExistence(timeout: 4))
        show.tap()
        let text = any(app, "output-text")
        XCTAssertTrue(text.waitForExistence(timeout: 8))
        shoot("54-output-half", after: 2)
        // Past the last line needs the whole log, not the trimmed copy.
        for _ in 0..<6 { text.swipeUp(velocity: .fast) }
        shoot("55-output-scrolled", after: 1)
        app.swipeDown(velocity: .fast)

        app = launch(chat: "demo-running")
        XCTAssertTrue(any(app, "activity-header").waitForExistence(timeout: 10))
        shoot("56-activity-running", after: 1)
    }

    /// Chats tab: groups, swipes, the long-press menu, archive, delete, search, new chat.
    /// Opens a row's swipe buttons. A plain swipe can go far enough to fire the first one.
    private func drag(_ row: XCUIElement, by dx: CGFloat) {
        let from = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: from.withOffset(CGVector(dx: dx, dy: 0)),
                   withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    func testChatList() {
        let app = launch(tab: .chats)
        let row = { (id: String) in app.buttons["chat-demo-\(id)"] }
        XCTAssertTrue(row("running").waitForExistence(timeout: 10))
        XCTAssertFalse(row("output").exists, "an archived chat is in the main list")

        drag(row("done"), by: 110)
        shoot("60-list-swipe-pin", after: 1)
        app.buttons["Unpin"].firstMatch.tap()
        shoot("61-list-unpinned", after: 2)

        drag(row("running"), by: -170)
        shoot("62-list-swipe-stop", after: 1)
        app.buttons["Stop"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Stop this chat?"].waitForExistence(timeout: 3), "stop does not ask first")
        shoot("63-list-stop-confirm", after: 1)
        app.terminate()

        let again = launch(tab: .chats)
        let failed = again.buttons["chat-demo-failed"]
        XCTAssertTrue(again.buttons["new-chat"].waitForExistence(timeout: 10))
        for _ in 0..<3 where !(failed.exists && failed.isHittable) { again.swipeUp(velocity: .slow) }
        failed.press(forDuration: 1.2)
        XCTAssertTrue(again.buttons["Duplicate"].waitForExistence(timeout: 3))
        shoot("64-list-menu", after: 1)
        again.buttons["Archive"].firstMatch.tap()
        XCTAssertTrue(failed.waitForNonExistence(timeout: 5), "archived chat stays in the list")

        let toggle = again.buttons["archived-toggle"]
        for _ in 0..<4 where !toggle.isHittable { again.swipeUp() }
        toggle.tap()
        again.swipeUp()
        XCTAssertTrue(failed.waitForExistence(timeout: 3), "archived chat cannot be found again")
        shoot("65-list-archived", after: 1)

        again.buttons["new-chat"].tap()
        XCTAssertTrue(again.buttons["harness-claude"].waitForExistence(timeout: 5))
        shoot("66-new-chat", after: 1)
    }
}
