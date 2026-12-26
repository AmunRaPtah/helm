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
}
