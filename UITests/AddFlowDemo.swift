import XCTest

/// Every state of signing in to a found camera, on one screen. Needs the rig (rig/start.sh), whose
/// fake Thingino "Rig Porch" takes root. Skipped unless TEST_RUNNER_CAMFETTI_ADDFLOW names a folder for the PNGs.
final class AddFlowDemo: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testWorkingGuessNeedsNoTyping() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_ADDFLOW"] else { throw XCTSkip("add flow shots not requested") }
        let app = openRigPorch()
        shot(out, "1-trying")
        let add = app.buttons["saveCameraButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertFalse(add.isEnabled, "nothing to add until the camera answers")
        XCTAssertFalse(app.secureTextFields["passwordField"].exists, "no password row while the guess is out")
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: add)
        waitForExpectations(timeout: 20) // the default password works, so Add is ready with nothing typed
        sleep(3)
        XCTAssertFalse(app.secureTextFields["passwordField"].exists, "a camera that signed in never asks for a password")
        shot(out, "2-signed-in")
        add.tap()
        XCTAssertTrue(app.descendants(matching: .any)["tile-Rig Porch"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    func testMissedGuessAsksForPassword() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_ADDFLOW"] else { throw XCTSkip("add flow shots not requested") }
        let app = openRigPorch(extra: ["-quietGuess", "nope"])
        let field = app.secureTextFields["passwordField"]
        XCTAssertTrue(field.waitForExistence(timeout: 20), "the guess missed, so the password row appears")
        sleep(3)
        shot(out, "3-picture-needs-password")
        field.tap()
        field.typeText("wrong")
        shot(out, "4-typed")
        app.buttons["saveCameraButton"].tap()
        usleep(800_000)
        shot(out, "5-checking")
        XCTAssertTrue(app.staticTexts["That password didn't work."].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["saveCameraButton"].isEnabled, "a refused password can't be sent again")
        shot(out, "6-wrong-password")

        // The text sits at the right edge of the row; tap there so the cursor lands after it.
        field.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        clear(field)
        field.typeText("root")
        app.buttons["saveCameraButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["tile-Rig Porch"].firstMatch.waitForExistence(timeout: 30))
        sleep(2)
        shot(out, "7-added")
    }

    @MainActor
    private func openRigPorch(extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-resetForTesting", "-slowProbe", "5"] + extra
        app.launch()
        // First run lists what it found. Only the rig's fake camera is tapped: real cameras on the
        // Wi-Fi must never get a guessed password from a test.
        let porch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rig Porch'")).firstMatch
        XCTAssertTrue(porch.waitForExistence(timeout: 20), "the rig announces Rig Porch over Bonjour")
        porch.tap()
        XCTAssertTrue(app.textFields["nameField"].waitForExistence(timeout: 5))
        return app
    }

    @MainActor
    private func clear(_ field: XCUIElement) {
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 24))
    }

    @MainActor
    private func shot(_ out: String, _ name: String) {
        let png = XCUIScreen.main.screenshot().pngRepresentation
        try? png.write(to: URL(fileURLWithPath: out).appendingPathComponent("\(name).png"))
    }
}
