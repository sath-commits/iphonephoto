import XCTest

/// Runs the real journey in a simulator: allow access, change film on the camera,
/// take a photo, open it, go on to the lab, develop a batch, look at one photo, undo.
/// The simulator has no camera, so the app shows a stand-in picture there.
/// Screenshots go to NEG_OUT when it is set.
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

    func testCameraLabAndViewer() {
        app.launch()

        let allow = app.buttons["allowAccess"]
        if allow.waitForExistence(timeout: 8) {
            shot("1-welcome")
            allow.tap()
            XCTAssertTrue(answerAlert(["Allow Full Access", "Allow Access to All Photos"], timeout: 15), "no photo permission prompt")
        }

        // Camera
        let shutter = app.buttons["shutter"]
        XCTAssertTrue(shutter.waitForExistence(timeout: 15), "the camera never appeared")
        sleep(4)
        shot("2-camera")
        app.buttons["film-riviera"].tap()
        sleep(1)
        shot("3-camera-riviera")
        app.buttons["film-dune"].tap()
        sleep(4)
        shot("4-camera-dune")

        shutter.tap()
        sleep(8)
        print("UIFLOW alerts after the shot: \(springboard.alerts.count)")
        shot("5-camera-after-shot")

        // The lab button shows the shot, and opens it. All photos leads on to the lab.
        app.buttons["openLab"].tap()
        let all = app.buttons["viewerAll"]
        if all.waitForExistence(timeout: 8) {
            sleep(3)
            shot("5b-the-shot")
            print("UIFLOW the shot: \(app.staticTexts["viewerState"].label)")
            all.tap()
        } else {
            print("UIFLOW the lab button did not open the shot")
        }

        // Lab
        let develop = app.buttons["developButton"]
        XCTAssertTrue(develop.waitForExistence(timeout: 15), "the lab never appeared")
        sleep(3)
        shot("6-lab")
        print("UIFLOW develop label: \(develop.label)")
        XCTAssertFalse(develop.isEnabled, "photos were ticked without anyone ticking them")
        if !develop.isEnabled {
            let unticked = app.buttons.matching(identifier: "unticked")
            print("UIFLOW unticked: \(unticked.count)")
            unticked.element(boundBy: 0).tap()
            unticked.element(boundBy: 0).tap()
        }
        app.buttons["chip-coast"].tap()
        sleep(3)
        shot("7-lab-ticked-coast")
        print("UIFLOW develop label: \(develop.label)")

        develop.tap()
        let done = app.staticTexts["doneText"]
        let failed = app.staticTexts["failedText"]
        var prompted = false
        let deadline = Date().addingTimeInterval(120)
        var tick = 0
        while Date() < deadline, !done.exists, !failed.exists {
            if answerAlert(["Modify", "Allow", "OK"], timeout: 1) { prompted = true }
            tick += 1
            if tick == 8 || tick == 30 {
                shot("7b-waiting-\(tick)")
                print("UIFLOW waiting, alerts: \(springboard.alerts.count), buttons: \(springboard.alerts.buttons.allElementsBoundByIndex.map(\.label))")
            }
        }
        print("UIFLOW prompted: \(prompted)")
        if failed.exists { print("UIFLOW failed: \(failed.label)") }
        if !done.exists { shot("7c-not-done") }
        XCTAssertTrue(done.exists, "developing never finished")
        print("UIFLOW done: \(done.label)")
        sleep(3)
        shot("8-lab-developed")

        // Viewer: open the first frame, try another film, come back.
        app.scrollViews.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.16, dy: 0.34)).tap()
        let viewerDone = app.buttons["viewerDone"]
        if viewerDone.waitForExistence(timeout: 8) {
            sleep(3)
            shot("9-viewer")
            print("UIFLOW viewer: \(app.staticTexts["viewerState"].label)")
            app.buttons["viewerFilm-alpine"].tap()
            sleep(3)
            shot("10-viewer-alpine")
            print("UIFLOW viewer: \(app.staticTexts["viewerState"].label)")
            viewerDone.tap()
        } else {
            print("UIFLOW the viewer did not open")
        }

        // Undo the batch.
        let undo = app.buttons["undoButton"]
        if undo.waitForExistence(timeout: 5) {
            undo.tap()
            // A phone asks before reverting. The simulator has been seen to skip the question.
            let asked = answerAlert(["Revert", "Modify", "Allow"], timeout: 10)
            sleep(4)
            shot("11-lab-undone")
            print("UIFLOW undo asked: \(asked), develop label: \(develop.label)")
            XCTAssertTrue(develop.isEnabled, "undo did not put the photos back in the queue")
        } else {
            print("UIFLOW no undo button")
        }
    }
}
