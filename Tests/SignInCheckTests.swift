import XCTest
@testable import CamFetti

final class SignInCheckTests: XCTestCase {
    private let host = "192.168.1.20"
    private func login(_ password: String, user: String = "") -> SignInCheck.Login {
        .init(host: host, username: user, password: password)
    }

    func testFreshLoginIsReadyAndCheckable() {
        let check = SignInCheck()
        XCTAssertEqual(check.status(for: login("hunter2")), .ready)
        XCTAssertTrue(check.canCheck(login("hunter2")))
    }

    func testWrongPasswordIsNeverSentTwice() {
        var check = SignInCheck()
        XCTAssertTrue(check.begin(login("nope")))
        check.failed(login("nope"), .wrongPassword)
        XCTAssertEqual(check.status(for: login("nope")), .rejected)
        XCTAssertFalse(check.canCheck(login("nope")))
        XCTAssertFalse(check.begin(login("nope")), "a refused login is never sent again")
        // A different password is a new try.
        XCTAssertEqual(check.status(for: login("right")), .ready)
        XCTAssertTrue(check.begin(login("right")))
    }

    func testRefusalSurvivesLeavingTheCamera() {
        var check = SignInCheck()
        _ = check.begin(login("nope"))
        check.failed(login("nope"), .wrongPassword)
        check.abandon()
        XCTAssertFalse(check.begin(login("nope")))
    }

    func testRefusalIsPerCameraAndPerUsername() {
        var check = SignInCheck()
        _ = check.begin(login("pw", user: "admin"))
        check.failed(login("pw", user: "admin"), .wrongPassword)
        XCTAssertTrue(check.canCheck(login("pw", user: "viewer")))
        XCTAssertTrue(check.canCheck(.init(host: "192.168.1.21", username: "admin", password: "pw")))
    }

    func testUnreachableCanBeAskedAgain() {
        var check = SignInCheck()
        _ = check.begin(login("pw"))
        check.failed(login("pw"), .unreachable)
        XCTAssertEqual(check.status(for: login("pw")), .failed(.unreachable))
        XCTAssertTrue(check.canCheck(login("pw")), "no answer is not a 401, so asking again is fine")
    }

    func testOnlyOneLoginOutAtATime() {
        var check = SignInCheck()
        XCTAssertTrue(check.begin(login("saved"), quiet: true))
        XCTAssertEqual(check.status(for: login("typing")), .tryingSaved)
        XCTAssertFalse(check.begin(login("typing")))
    }

    func testVerifiedOnlyForTheExactLogin() {
        var check = SignInCheck()
        _ = check.begin(login("saved"), quiet: true)
        check.succeeded(login("saved"))
        XCTAssertEqual(check.status(for: login("saved")), .verified)
        // The person typed something else while the saved password was out: theirs still needs a check.
        XCTAssertEqual(check.status(for: login("typed")), .ready)
        XCTAssertFalse(check.canCheck(login("saved")), "nothing to check, it already works")
    }

    func testViewOnlyFallbackRefusesTheGuessAndVerifiesAnEmptyField() {
        var check = SignInCheck()
        _ = check.begin(login("root"), quiet: true)
        check.succeeded(login(""), refused: login("root"))
        XCTAssertEqual(check.status(for: login("")), .verified)
        XCTAssertEqual(check.status(for: login("root")), .rejected)
    }

    func testAbandonDropsVerifiedAndInFlight() {
        var check = SignInCheck()
        _ = check.begin(login("pw"))
        check.abandon()
        XCTAssertNil(check.inFlight)
        XCTAssertEqual(check.status(for: login("pw")), .ready)
    }

    func testWrongPasswordWordsMatchTheFields() {
        XCTAssertEqual(AddCameraView.words(for: .wrongPassword, asksUsername: false), "That password didn't work.")
        XCTAssertEqual(AddCameraView.words(for: .wrongPassword), "That username or password didn't work.")
    }
}

final class CameraStatusTests: XCTestCase {
    func testOneStateAtATime() {
        XCTAssertEqual(CameraStatus.of(.live, stuck: false, hasAwayHost: false), .none)
        XCTAssertEqual(CameraStatus.of(.connecting, stuck: false, hasAwayHost: false), .connecting)
        XCTAssertEqual(CameraStatus.of(.reconnecting, stuck: false, hasAwayHost: false), .reconnecting)
        // Silent too long: one plain message, not "Reconnecting" as well.
        XCTAssertEqual(CameraStatus.of(.reconnecting, stuck: true, hasAwayHost: false), .unreachable(away: false))
        XCTAssertEqual(CameraStatus.of(.connecting, stuck: true, hasAwayHost: true), .unreachable(away: true))
        XCTAssertEqual(CameraStatus.of(.failed(.wrongPassword), stuck: true, hasAwayHost: false), .wrongPassword)
        XCTAssertEqual(CameraStatus.of(.failed(.notFound), stuck: false, hasAwayHost: false), .noVideo)
        XCTAssertEqual(CameraStatus.of(nil, stuck: false, hasAwayHost: false), .none)
    }

    func testActions() {
        XCTAssertNil(CameraStatus.reconnecting.action, "it is already retrying by itself")
        XCTAssertEqual(CameraStatus.unreachable(away: false).action, .retry)
        XCTAssertEqual(CameraStatus.wrongPassword.action, .signIn)
        XCTAssertEqual(CameraStatus.noVideo.action, .retry)
    }

    func testWordsFitATile() {
        let all: [CameraStatus] = [.reconnecting, .unreachable(away: false), .unreachable(away: true), .wrongPassword, .noVideo]
        for status in all {
            let words = status.words ?? ""
            XCTAssertFalse(words.isEmpty)
            XCTAssertLessThanOrEqual(words.count, 18, "\(words) is too long for a half-width tile")
            XCTAssertFalse(words.contains("\u{2014}"))
        }
    }
}
