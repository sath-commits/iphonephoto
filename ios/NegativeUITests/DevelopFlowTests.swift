import XCTest

/// Runs the real journey in a simulator: allow access, pick a film, develop,
/// answer the Photos prompt, undo. Screenshots go to NEG_OUT when it is set.
final class DevelopFlowTests: XCTestCase {
    private let app = XCUIApplication()
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    override func setUp() {
        continueAfterFailure = false
    }

    private func shot(_ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["NEG_OUT"] else { return }
        let data = XCUIScreen.main.screenshot().pngRepresentation
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
    }

    /// Taps the first system-alert button with one of these titles, if it shows up in time.
    @discardableResult
    private func answerAlert(_ titles: [String], timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            for title in titles {
                let button = springboard.buttons[title]
                if button.exists {
                    button.tap()
                    return true
                }
            }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return false
    }

    func testDevelopAndUndo() {
        app.launch()

        let allow = app.buttons["allowAccess"]
        if allow.waitForExistence(timeout: 8) {
            shot("1-welcome")
            allow.tap()
            XCTAssertTrue(answerAlert(["Allow Full Access", "Allow Access to All Photos"], timeout: 15), "no photo permission prompt")
        }

        let develop = app.buttons["developButton"]
        XCTAssertTrue(develop.waitForExistence(timeout: 15), "the lab never appeared")
        sleep(3)
        shot("2-lab")
        print("UIFLOW develop label: \(develop.label)")
        XCTAssertTrue(develop.isEnabled, "nothing was selected on first run")

        app.buttons["film-riviera"].tap()
        sleep(2)
        shot("3-riviera")
        app.buttons["film-coast"].tap()
        sleep(2)
        shot("4-coast")

        develop.tap()
        let prompted = answerAlert(["Modify", "Allow"], timeout: 120)
        if !prompted { print("UIFLOW springboard: \(springboard.debugDescription)") }
        XCTAssertTrue(prompted, "Photos never asked to modify the photos")

        let done = app.staticTexts["doneText"]
        XCTAssertTrue(done.waitForExistence(timeout: 60), "developing never finished")
        print("UIFLOW done: \(done.label)")
        sleep(3)
        shot("5-developed")

        app.buttons["undoButton"].tap()
        XCTAssertTrue(answerAlert(["Revert", "Modify", "Allow"], timeout: 30), "Photos never asked to revert")
        XCTAssertTrue(develop.waitForExistence(timeout: 30))
        sleep(3)
        shot("6-undone")
        print("UIFLOW after undo: \(develop.label)")
    }
}
