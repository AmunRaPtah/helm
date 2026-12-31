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

    /// The tab bar: switching, hiding on push, coming back, keyboard.
    func testShell() {
        let app = launch(tab: .chats)
        let tab = { (name: String) in app.tabBars.buttons[name.capitalized] }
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

        // A chat opens out of its row, without the bar, and swipes back.
        tab("chats").tap()
        let chat = app.buttons["chat-demo-done"]
        // Swiping before the list is back on screen scrolls the pinned row away.
        _ = chat.waitForExistence(timeout: 10)
        for _ in 0..<4 where !(chat.exists && chat.isHittable) { app.swipeUp() }
        chat.tap()
        XCTAssertTrue(app.descendants(matching: .any)["composer-field"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(tab("chats").waitForNonExistence(timeout: 3), "bar stays up over a chat")
        shoot("37-shell-chat", after: 1)
        edge.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)))
        XCTAssertTrue(tab("chats").waitForExistence(timeout: 3), "bar does not come back after a chat")
        shoot("38-shell-chats", after: 1)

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
        XCTAssertEqual(jump.label, "Jump to bottom", "claims new activity in a chat where nothing happened")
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
        // All the way down and at rest: a tap on a coasting list only stops it.
        for _ in 0..<4 { again.swipeUp() }
        Thread.sleep(forTimeInterval: 1)
        let bar = again.navigationBars.firstMatch.frame.height
        XCTAssertLessThan(bar, 70, "the large title stays on top of the rows")
        toggle.tap()
        let opened = expectation(for: NSPredicate(format: "value == 'Expanded'"), evaluatedWith: toggle)
        wait(for: [opened], timeout: 3)
        again.swipeUp()
        XCTAssertTrue(failed.waitForExistence(timeout: 3), "archived chat cannot be found again")
        shoot("65-list-archived", after: 1)

        again.buttons["new-chat"].tap()
        XCTAssertTrue(again.buttons["harness-claude"].waitForExistence(timeout: 5))
        shoot("66-new-chat", after: 1)

        // Pick a model, then start with a message.
        again.buttons["new-chat-model"].tap()
        let sonnet = again.buttons["model-claude-sonnet-5-6"]
        XCTAssertTrue(sonnet.waitForExistence(timeout: 3))
        shoot("67-new-chat-model", after: 1)
        sonnet.tap()
        let picked = expectation(for: NSPredicate(format: "label == 'Model, Sonnet 5.6'"),
                                 evaluatedWith: again.buttons["new-chat-model"])
        wait(for: [picked], timeout: 4)
        again.descendants(matching: .any)["new-chat-message"].firstMatch.tap()
        again.typeText("Plan the week")
        shoot("68-new-chat-typed", after: 1)
        again.buttons["new-chat-start"].tap()
        let model = again.buttons["chat-model"]
        XCTAssertTrue(model.waitForExistence(timeout: 8), "the new chat does not open")
        XCTAssertEqual(model.label, "Model, Sonnet 5.6", "the chat is not on the model picked for it")
    }

    /// The commands list builds its rows as they scroll into view.
    private func tapCommand(_ name: String, in app: XCUIApplication) {
        let row = app.buttons["command-\(name)"]
        _ = app.buttons["command-clear"].waitForExistence(timeout: 5)
        for _ in 0..<8 where !(row.exists && row.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(row.exists && row.isHittable, "/\(name) is not in the list")
        row.tap()
    }

    /// Model, weekly usage and every command, from inside a chat.
    func testChatControls() {
        let app = launch(chat: "demo-live")
        let model = app.buttons["chat-model"], commands = app.buttons["chat-commands"]
        XCTAssertTrue(model.waitForExistence(timeout: 10))
        XCTAssertEqual(model.label, "Model, Opus 5.6")
        let usage = app.descendants(matching: .any)["chat-usage"].firstMatch
        XCTAssertTrue(usage.waitForExistence(timeout: 5))
        let used = expectation(for: NSPredicate(format: "label CONTAINS '51 percent'"), evaluatedWith: usage)
        wait(for: [used], timeout: 5)
        shoot("46-chat-strip", after: 1)

        model.tap()
        let haiku = app.buttons["model-claude-haiku-5-5"]
        XCTAssertTrue(haiku.waitForExistence(timeout: 3))
        shoot("47-chat-models", after: 1)
        haiku.tap()
        let switched = expectation(for: NSPredicate(format: "label == 'Model, Haiku 5.5'"), evaluatedWith: model)
        wait(for: [switched], timeout: 5)

        // One tap runs a command.
        commands.tap()
        XCTAssertTrue(app.buttons["command-clear"].waitForExistence(timeout: 5))
        shoot("48-chat-commands", after: 1)
        tapCommand("context", in: app)
        XCTAssertTrue(app.staticTexts["Ran /context"].waitForExistence(timeout: 5), "the command was not sent")

        // One that has choices asks for one of them.
        commands.tap()
        tapCommand("effort", in: app)
        XCTAssertTrue(app.buttons["choice-low"].waitForExistence(timeout: 3))
        app.buttons["choice-low"].tap()
        XCTAssertTrue(app.staticTexts["Ran /effort low"].waitForExistence(timeout: 5), "the choice was not sent")

        // One that needs words waits in the message field.
        commands.tap()
        tapCommand("review", in: app)
        let field = app.descendants(matching: .any)["composer-field"].firstMatch
        let filled = expectation(for: NSPredicate(format: "value BEGINSWITH '/review'"), evaluatedWith: field)
        // The sheet has to close and the keyboard come up first, which is slow on the small simulator.
        wait(for: [filled], timeout: 12)
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 4), "the field does not take the cursor")
        shoot("49-chat-command-draft", after: 1)

        // Typing a slash lists them too.
        let typing = launch(chat: "demo-done")
        typing.descendants(matching: .any)["composer-field"].firstMatch.tap()
        typing.typeText("/co")
        XCTAssertTrue(typing.buttons["hint-compact"].waitForExistence(timeout: 5))
        shoot("50-chat-command-hints", after: 1)
        typing.buttons["hint-compact"].tap()
        XCTAssertTrue(typing.staticTexts["Ran /compact"].waitForExistence(timeout: 5), "the typed command was not sent")
    }

    /// Box tab: machine cards, both machine pages, the long-press menu, restart asks first.
    func testMachines() {
        let app = launch(tab: .box)
        let box = app.buttons["machine-box"], pc = app.buttons["machine-pc"]
        XCTAssertTrue(box.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["DEMO-PC"].waitForExistence(timeout: 10)
                      || pc.label.contains("DEMO-PC"), "the PC never reports in")

        pc.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Open terminal"].waitForExistence(timeout: 3))
        shoot("70-machine-menu", after: 1)
        app.buttons["Restart"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Restart the PC?"].waitForExistence(timeout: 3), "restart does not ask first")
        shoot("71-machine-restart", after: 1)
        app.terminate()

        let again = launch(tab: .box)
        XCTAssertTrue(again.buttons["machine-box"].waitForExistence(timeout: 10))
        again.buttons["machine-box"].tap()
        XCTAssertTrue(again.tabBars.buttons["Box"].waitForNonExistence(timeout: 3), "bar stays up over a machine page")
        shoot("72-server")
        again.swipeUp()
        shoot("73-server-middle", after: 1)
        for _ in 0..<4 { again.swipeUp(velocity: .fast) }
        shoot("74-server-end", after: 1)
        again.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(again.buttons["machine-pc"].waitForExistence(timeout: 5))
        again.buttons["machine-pc"].tap()
        shoot("75-pc")
        for _ in 0..<3 { again.swipeUp(velocity: .fast) }
        shoot("76-pc-end", after: 1)
    }

    /// Losing the connection in a chat: the pill, a message that waits and then
    /// goes out by itself.
    func testOffline() {
        let app = launch(tab: .chats, chat: "demo-done")
        let field = app.descendants(matching: .any)["composer-field"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 2)
        fixture("__drop", ["seconds": 25])
        let pill = app.buttons["connection-pill"]
        XCTAssertTrue(pill.waitForExistence(timeout: 12), "no notice that the connection is gone")
        shoot("80-reconnecting", after: 1)

        field.tap()
        field.typeText("Sent from a tunnel")
        app.buttons["composer-action"].tap()
        let waiting = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH 'Pending'")).firstMatch
        XCTAssertTrue(waiting.waitForExistence(timeout: 4), "the message is not marked as waiting")
        shoot("81-pending", after: 1)
        // The thread used to go blank a moment after the jump down.
        for second in 1...3 {
            let shown = waiting.exists && waiting.isHittable
            XCTAssertTrue(shown, "the waiting message is off screen after \(second)s: "
                          + "\(waiting.exists ? waiting.frame : .zero), field \(field.frame)")
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(waiting.waitForNonExistence(timeout: 60), "the message never goes out by itself")
        shoot("82-back-online", after: 0)
        XCTAssertTrue(pill.waitForNonExistence(timeout: 25), "the notice stays after reconnecting")
    }

    /// Scrolls down until the element can be tapped, and lets the list come to rest:
    /// a tap on a coasting list only stops it.
    private func reach(_ element: XCUIElement, in app: XCUIApplication, _ what: String) {
        for _ in 0..<14 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists && element.isHittable, "\(what) cannot be reached")
        Thread.sleep(forTimeInterval: 0.6)
    }

    /// Today: the plan, answering a decision, Later, search, the calendar menu and a hand-off.
    func testToday() {
        fixture("__reset", [:])
        var app = launch(tab: .mission)
        let tab = app.tabBars.buttons["Mission"]
        XCTAssertTrue(app.buttons["attention-att-1"].waitForExistence(timeout: 15), "no focus rows")
        let headline = app.staticTexts["mission-headline"]
        XCTAssertTrue(headline.waitForExistence(timeout: 5), "no headline")
        XCTAssertTrue(headline.label.contains("due today"), "the headline is \(headline.label)")
        XCTAssertTrue(app.buttons["hand-att-1"].exists, "a row an agent can take has no Hand to agent")
        shoot("b0-today", after: 2)
        for i in 1...5 {
            app.swipeUp(velocity: .slow)
            shoot("b\(i)-today-down", after: 1)
        }
        tab.tap()
        Thread.sleep(forTimeInterval: 1)

        // A decision: read it, answer in words, and the row leaves.
        let decision = app.buttons["decision-att-21"]
        reach(decision, in: app, "the first decision")
        decision.tap()
        XCTAssertTrue(app.buttons["decision-yes"].waitForExistence(timeout: 5), "no quick replies")
        shoot("b6-decision", after: 1)
        let words = app.descendants(matching: .any)["decision-text"].firstMatch
        words.tap()
        words.typeText("Yes, use the blend")
        shoot("b7-decision-typed", after: 1)
        app.buttons["decision-send"].tap()
        XCTAssertTrue(app.buttons["mission-answer-chat"].waitForExistence(timeout: 8), "nothing offers the chat")
        shoot("b8-answered", after: 1)
        XCTAssertTrue(decision.waitForNonExistence(timeout: 5), "an answered decision stays on the page")

        // Later: everything past this week.
        let later = app.buttons["mission-later"]
        reach(later, in: app, "Later")
        later.tap()
        XCTAssertTrue(app.buttons["attention-att-8"].waitForExistence(timeout: 5), "Later is empty")
        shoot("b9-later", after: 1)
        back(app)
        XCTAssertTrue(tab.waitForExistence(timeout: 5))

        // Search: grouped results, and a track opens from one.
        tab.tap()
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5), "no search field")
        search.tap()
        search.typeText("herb")
        let found = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hit-track-'")).firstMatch
        XCTAssertTrue(found.waitForExistence(timeout: 8), "search finds no track")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'hit-todo-'")).firstMatch.exists,
                      "search finds no to-do")
        shoot("ba-search", after: 1)
        found.tap()
        XCTAssertTrue(app.buttons["track-continue"].waitForExistence(timeout: 8), "the track has no Continue with agent")
        shoot("bb-track-agent", after: 1)

        // The calendar menu.
        app = launch(tab: .mission)
        let menu = app.buttons["mission-menu"]
        XCTAssertTrue(menu.waitForExistence(timeout: 15))
        menu.tap()
        XCTAssertTrue(app.buttons["Subscribe in Calendar"].waitForExistence(timeout: 5), "no calendar menu")
        shoot("bc-calendar-menu", after: 1)
        app.buttons["Copy calendar address"].tap()

        // Hand a row to an agent: its chat opens, and the row then says an agent is on it.
        let hand = app.buttons["hand-att-1"]
        _ = hand.waitForExistence(timeout: 5)
        reach(hand, in: app, "Hand to agent")
        hand.tap()
        XCTAssertTrue(app.descendants(matching: .any)["composer-field"].firstMatch.waitForExistence(timeout: 12),
                      "the chat does not open")
        shoot("bd-handed", after: 3)
        back(app)
        let bar = app.tabBars.buttons["Mission"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
        bar.tap()
        XCTAssertTrue(app.buttons["open-chat-att-1"].waitForExistence(timeout: 8), "the row does not offer its chat")
        shoot("be-agent-on-it", after: 1)
    }

    /// Mission: the first to-do, the lists behind the home and a detail of each.
    func testMission() {
        let app = launch(tab: .mission)
        let bar = app.tabBars.buttons["Mission"]
        XCTAssertTrue(bar.waitForExistence(timeout: 10))

        // A checked to-do opens with its reason and next step.
        let first = app.buttons["attention-att-1"]
        XCTAssertTrue(first.waitForExistence(timeout: 10), "no checked to-do")
        first.tap()
        XCTAssertTrue(app.buttons["attention-done"].waitForExistence(timeout: 5))
        shoot("90-todo", after: 1)
        app.buttons["attention-close"].tap()

        open("mission-browse-projects", in: app, shot: "91-tracks") {
            app.buttons["track-status-drifting"].tap()
            XCTAssertTrue(app.buttons["track-balcony-soil"].waitForExistence(timeout: 3))
            XCTAssertFalse(app.buttons["track-herb-guide"].exists, "the status filter does nothing")
            app.buttons["track-status-all"].tap()
            app.buttons["track-sourdough"].tap()
            self.shoot("92-track", after: 2)
            app.swipeUp()
            self.shoot("93-track-end", after: 1)
            self.back(app)
        }
        open("mission-browse-opportunities", in: app, shot: "94-opportunities") {
            app.swipeUp()
            self.shoot("95-opportunities-end", after: 1)
        }
        open("mission-browse-jobs", in: app, shot: "96-jobs") {
            let ladder = app.buttons["jobs-ladder"]
            for _ in 0..<4 where !ladder.isHittable { app.swipeUp() }
            ladder.tap()
            self.shoot("97-ladder", after: 2)
            self.back(app)
        }
        open("mission-browse-graph", in: app, shot: "98-graph") {
            app.buttons["List"].tap()
            let node = app.buttons["node-p:sourdough"]
            XCTAssertTrue(node.waitForExistence(timeout: 5), "the graph list is empty")
            node.tap()
            XCTAssertTrue(app.buttons["graph-connect"].waitForExistence(timeout: 5))
            self.shoot("99-graph-node", after: 2)
        }
        open("mission-held", in: app, shot: "9a-held") {}
        open("mission-browse-research", in: app, shot: "9b-papers") {}
        shoot("9c-mission-end", after: 1)
    }

    /// Notebook: ask a question, follow its citation, tick and write in a note, make a new one.
    func testNotebook() {
        let app = launch(tab: .mission)
        XCTAssertTrue(app.tabBars.buttons["Mission"].waitForExistence(timeout: 10))
        open("mission-browse-notebook", in: app, shot: "a0-notebooks") {
            let book = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'notebook-' AND label CONTAINS 'Sourdough trials'")).firstMatch
            XCTAssertTrue(book.waitForExistence(timeout: 5), "the notebook is not listed")
            book.tap()
            let note = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Trial 4 plan'")).firstMatch
            XCTAssertTrue(note.waitForExistence(timeout: 5), "the notebook has no notes")
            self.shoot("a1-notes", after: 1)

            app.buttons["Sources"].firstMatch.tap()
            XCTAssertTrue(app.staticTexts["Proofing handbook"].waitForExistence(timeout: 5))
            self.shoot("a2-sources", after: 1)

            app.buttons["Ask"].firstMatch.tap()
            let question = app.descendants(matching: .any)["notebook-question"].firstMatch
            XCTAssertTrue(question.waitForExistence(timeout: 5))
            question.tap()
            question.typeText("How long should it proof?")
            app.buttons["notebook-ask"].tap()
            let answer = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'four hours'")).firstMatch
            XCTAssertTrue(answer.waitForExistence(timeout: 10), "no answer")
            self.shoot("a3-answer", after: 2)
            let cite = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Proofing handbook'")).firstMatch
            XCTAssertTrue(cite.waitForExistence(timeout: 5), "the answer cites nothing")
            for _ in 0..<3 where !cite.isHittable { app.swipeUp() }
            cite.tap()
            let passage = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'takes about four hours'")).firstMatch
            XCTAssertTrue(passage.waitForExistence(timeout: 5), "the cited passage is not shown")
            XCTAssertTrue(passage.isHittable, "the cited passage is off the screen")
            self.shoot("a4-citation", after: 2)
            self.back(app)

            app.buttons["Notes"].firstMatch.tap()
            note.tap()
            let box = app.buttons["note-check-3"]
            XCTAssertTrue(box.waitForExistence(timeout: 5), "no checklist in the note")
            box.tap()
            self.shoot("a5-note", after: 2)
            app.buttons["note-mode"].tap()
            let text = app.textViews["note-body"]
            XCTAssertTrue(text.waitForExistence(timeout: 5))
            XCTAssertTrue((text.value as? String ?? "").contains("- [x] Log the water temperature"), "the tick was not written")
            text.tap()
            self.shoot("a6-editing", after: 2)
            app.buttons["note-mode"].tap()
            self.back(app)
            self.back(app)
            XCTAssertTrue(app.buttons["notebook-add"].waitForExistence(timeout: 5))
        }

        let quick = app.buttons["mission-quick-note"]
        for _ in 0..<14 where !(quick.exists && quick.isHittable) { app.swipeUp() }
        Thread.sleep(forTimeInterval: 0.6)
        quick.tap()
        let text = app.textViews["note-body"]
        XCTAssertTrue(text.waitForExistence(timeout: 5), "a new note doesn't open ready to write")
        text.tap()
        text.typeText("Buy rye flour")
        shoot("a7-quick-note", after: 3)
        back(app)
        let made = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Buy rye flour'")).firstMatch
        XCTAssertTrue(made.waitForExistence(timeout: 10), "the new note is not on the Mission screen")
        shoot("a8-mission-notebook", after: 1)
    }

    /// Opens a Mission page from the home screen, checks the tab bar gives way, and comes back.
    private func open(_ id: String, in app: XCUIApplication, shot: String, then visit: () -> Void) {
        let row = app.buttons[id], bar = app.tabBars.buttons["Mission"]
        for _ in 0..<14 where !(row.exists && row.isHittable) { app.swipeUp() }
        // An earlier visit may have left the page scrolled past this row.
        for _ in 0..<16 where !(row.exists && row.isHittable) { app.swipeDown() }
        Thread.sleep(forTimeInterval: 0.6)
        guard row.exists, row.isHittable else { return XCTFail("\(id) is missing or under the bar") }
        row.tap()
        XCTAssertTrue(bar.waitForNonExistence(timeout: 3))
        shoot(shot, after: 2)
        visit()
        back(app)
        XCTAssertTrue(bar.waitForExistence(timeout: 5))
    }

    private func back(_ app: XCUIApplication) { app.navigationBars.buttons.firstMatch.tap() }

    /// Every control screen behind the server card.
    func testBoxControl() {
        let app = launch(tab: .box)
        XCTAssertTrue(app.buttons["machine-box"].waitForExistence(timeout: 10))
        app.buttons["machine-box"].tap()
        // Swiping before the page has loaded goes past the first tiles.
        XCTAssertTrue(app.buttons["tile-containers"].waitForExistence(timeout: 15), "the server page never loads")
        for (i, page) in ["Containers", "Services", "Processes", "Network", "tmux", "Cron"].enumerated() {
            let tile = app.buttons["tile-\(page.lowercased())"]
            // The grid is lazy: a tile below the fold doesn't exist until scrolled to.
            for _ in 0..<6 where !(tile.waitForExistence(timeout: 2) && tile.isHittable) { app.swipeUp() }
            XCTAssertTrue(tile.isHittable, "no \(page) tile")
            tile.tap()
            shoot("10\(i)-\(page.lowercased())", after: 3)
            app.navigationBars.buttons.firstMatch.tap()
        }
    }

    private func fixture(_ path: String, _ json: [String: Any]) {
        let base = ProcessInfo.processInfo.environment["HELM_FIXTURE"] ?? "http://127.0.0.1:3340"
        var request = URLRequest(url: URL(string: "\(base)/\(path)")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: json)
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: request) { _, response, _ in
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 5)
    }
}
