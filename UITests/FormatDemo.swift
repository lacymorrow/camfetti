import XCTest

/// Screenshots of Format SD Card against the fake Thingino (rig/start.sh): offer, confirm, formatting, done, error.
/// Skipped unless TEST_RUNNER_CAMFETTI_OUT names a folder. Only ever talks to 127.0.0.1, because formatting erases the card.
final class FormatDemo: XCTestCase {
    let rig = "127.0.0.1:8080"

    @MainActor
    func testFormatStates() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_OUT"] else { throw XCTSkip("no output folder") }
        let app = try open(rigState: "partial&fail=&seconds=6")

        let format = app.buttons["formatCard"].firstMatch
        XCTAssertTrue(format.waitForExistence(timeout: 20))
        save(out, "format-1-offer")

        format.tap()
        let confirm = app.buttons["Format"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        save(out, "format-2-confirm")
        confirm.tap()

        XCTAssertTrue(app.descendants(matching: .any)["formatProgress"].firstMatch.waitForExistence(timeout: 5))
        sleep(1)
        save(out, "format-3-formatting")

        let note = app.staticTexts["recordNote"]
        expectation(for: NSPredicate(format: "label BEGINSWITH 'Card formatted'"), evaluatedWith: note)
        waitForExpectations(timeout: 30)
        save(out, "format-4-done")
        XCTAssertTrue(app.buttons["formatCard"].firstMatch.exists, "Format SD Card stays after a format")
        app.terminate()
        rigCall("_sdcard?state=full&fail=&seconds=3")
    }

    @MainActor
    func testFormatOnAWorkingCard() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_OUT"] else { throw XCTSkip("no output folder") }
        let app = try open(rigState: "full&fail=&seconds=3")
        XCTAssertTrue(app.buttons["formatCard"].firstMatch.waitForExistence(timeout: 20), "a working card can be formatted too")
        save(out, "format-0-working-card")
    }

    @MainActor
    func testFormatError() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_OUT"] else { throw XCTSkip("no output folder") }
        // The tail of what a real Wyze v3 sent when its card couldn't take writes.
        let log = "Repartition card Command (m for help): The partition table has been altered. mkexfatfs 1.4.0 Creating... done. Flushing... ERROR: fsync failed: Input/output error. Cannot format /dev/mmcblk0p1"
        let again = try open(rigState: "partial&fail=" + log.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "&seconds=1")
        let button = again.buttons["formatCard"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        button.tap()
        again.buttons["Format"].firstMatch.tap()
        let tryAgain = again.buttons["Try Again"].firstMatch
        XCTAssertTrue(tryAgain.waitForExistence(timeout: 20))
        save(out, "format-5-error")
        rigCall("_sdcard?state=full&fail=&seconds=3")
    }

    @MainActor
    func testRemoveAsksInTheMiddle() throws {
        guard let out = ProcessInfo.processInfo.environment["CAMFETTI_OUT"] else { throw XCTSkip("no output folder") }
        let app = try open(rigState: "full&fail=&seconds=3")
        let remove = app.buttons["Remove Camera"].firstMatch
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        remove.tap()
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "removing asks with an alert, not a popover")
        save(out, "remove-confirm")
        alert.buttons["Cancel"].tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5), "Cancel leaves the camera where it was")
    }

    @MainActor
    private func open(rigState: String) throws -> XCUIApplication {
        rigCall("_sdcard?state=" + rigState)
        let seed = [["name": "Rig Porch", "address": "http://\(rig)", "user": "root", "pass": "root"]]
        let app = XCUIApplication()
        app.launchArguments = ["-seedReal",
                               try JSONSerialization.data(withJSONObject: seed).base64EncodedString(),
                               "-openDetails", "Rig Porch"]
        // A loaded Mac can miss the app's 5 second camera timeout, so open the sheet again, up to three times.
        for _ in 0..<3 {
            app.launch()
            let note = app.staticTexts["recordNote"]
            XCTAssertTrue(note.waitForExistence(timeout: 60))
            expectation(for: NSPredicate(format: "label != 'Checking the SD card.'"), evaluatedWith: note)
            waitForExpectations(timeout: 30)
            if note.label != "Couldn't reach the camera." { break }
            app.terminate()
        }
        return app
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
