import XCTest

/// Updating a saved Thingino password from Details, against the fake Thingino (rig/start.sh): blank,
/// saving, wrong password, unreachable, saved. Skipped unless TEST_RUNNER_CAMFETTI_OUT names a folder.
final class PasswordDemo: XCTestCase {
    let rig = "127.0.0.1:8080"

    @MainActor
    func testUpdateSavedPassword() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_OUT"] else { throw XCTSkip("no output folder") }
        rigCall("_login")
        defer { rigCall("_login") }
        let seed = [["name": "Rig Porch", "address": "http://\(rig)", "user": "root", "pass": "root"]]
        let app = XCUIApplication()
        app.launchArguments = ["-seedReal", try JSONSerialization.data(withJSONObject: seed).base64EncodedString(),
                               "-openDetails", "Rig Porch"]
        app.launch()

        let field = app.secureTextFields["webPasswordField"]
        XCTAssertTrue(field.waitForExistence(timeout: 60), "a signed-in Thingino camera can take a new password")
        let note = app.staticTexts["passwordNote"]
        save(out, "password-1-blank")

        rigCall("_login?delay=4")
        field.tap()
        field.typeText("nope")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["savingProgress"].firstMatch.waitForExistence(timeout: 3))
        save(out, "password-2-saving")
        expect(note, beginsWith: "That password didn't work.")
        save(out, "password-3-wrong")

        rigCall("_login?drop=1")
        field.tap()
        field.typeText("x")
        app.buttons["Save"].tap()
        expect(note, beginsWith: "Couldn't reach")
        save(out, "password-4-unreachable")

        rigCall("_login")
        field.tap()
        // Deleting past the start is harmless, so this clears the field whatever it holds.
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 12) + "root")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Details"].waitForNonExistence(timeout: 30), "a good password saves and closes")
        save(out, "password-5-saved")
    }

    @MainActor
    private func expect(_ note: XCUIElement, beginsWith text: String) {
        let match = expectation(for: NSPredicate(format: "label BEGINSWITH %@", text), evaluatedWith: note)
        wait(for: [match], timeout: 30)
    }

    private func rigCall(_ path: String) {
        let done = expectation(description: path)
        URLSession.shared.dataTask(with: URL(string: "http://\(rig)/\(path)")!) { _, _, _ in done.fulfill() }.resume()
        wait(for: [done], timeout: 5)
    }

    @MainActor
    private func save(_ folder: String, _ name: String) {
        try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name).png"))
    }
}
