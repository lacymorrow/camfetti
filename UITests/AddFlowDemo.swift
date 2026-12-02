import XCTest

/// Every state of signing in to a found camera, on one screen. Needs the rig (rig/start.sh), whose
/// fake Thingino "Rig Porch" takes root. Skipped unless TEST_RUNNER_CAMFETTI_ADDFLOW names a folder for the PNGs.
final class AddFlowDemo: XCTestCase {
    override func setUp() { continueAfterFailure = false }

    @MainActor
    func testSavedPasswordShowsPictureInPlace() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_ADDFLOW"] else { throw XCTSkip("add flow shots not requested") }
        let app = openRigPorch()
        shot(out, "1-trying-saved")
        let add = app.buttons["saveCameraButton"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: add)
        waitForExpectations(timeout: 20) // the default password works, so Add is ready with nothing typed
        // Add works while the saved password is still out; wait for the camera's answer for the shot.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Signed in.'")).firstMatch.waitForExistence(timeout: 20))
        sleep(3)
        XCTAssertTrue(app.secureTextFields["passwordField"].exists, "still on the sign-in screen")
        shot(out, "2-quiet-success-preview")
    }

    @MainActor
    func testTypingIsNeverInterrupted() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_ADDFLOW"] else { throw XCTSkip("add flow shots not requested") }
        let app = openRigPorch()
        let field = app.secureTextFields["passwordField"]
        field.tap()
        clear(field)
        field.typeText("wrong")
        shot(out, "3-typing-while-saved-tried")
        // The saved password comes back good mid-typing: the picture shows, the field and screen stay.
        XCTAssertTrue(app.staticTexts["Tap Add to sign in with this password instead."].waitForExistence(timeout: 20))
        sleep(3)
        field.typeText("pass")
        shot(out, "4-preview-while-typing")

        app.buttons["saveCameraButton"].tap()
        usleep(800_000)
        shot(out, "5-checking")
        XCTAssertTrue(app.staticTexts["That password didn't work."].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["saveCameraButton"].isEnabled, "a refused password can't be sent again")
        shot(out, "6-wrong-password")

        field.tap()
        clear(field)
        field.typeText("root")
        XCTAssertTrue(app.buttons["saveCameraButton"].waitForExistence(timeout: 5))
        shot(out, "7-verified")
        app.buttons["saveCameraButton"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["tile-Rig Porch"].firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        shot(out, "8-added")
    }

    @MainActor
    private func openRigPorch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-resetForTesting", "-slowProbe", "5"]
        app.launch()
        // First run lists what it found. Only the rig's fake camera is tapped: real cameras on the
        // Wi-Fi must never get a guessed password from a test.
        let porch = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rig Porch'")).firstMatch
        XCTAssertTrue(porch.waitForExistence(timeout: 20), "the rig announces Rig Porch over Bonjour")
        porch.tap()
        XCTAssertTrue(app.secureTextFields["passwordField"].waitForExistence(timeout: 5))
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
