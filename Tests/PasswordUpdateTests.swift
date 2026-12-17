import XCTest
@testable import CamFetti

/// Changing a saved Thingino password must never cost the camera its working login.
@MainActor
final class PasswordUpdateTests: XCTestCase {
    private func assertOldSecretsSurvive(port: Int, password: String, expecting: (Error) -> Bool,
                                         file: StaticString = #filePath, line: UInt = #line) async throws {
        let camera = Camera(name: "Old", kind: .thingino, host: "127.0.0.1", mainURL: "", username: "thingino", httpPort: port)
        let secrets = CameraSecrets(id: camera.id)
        secrets.apiKey = "oldkey"
        secrets.webPassword = "oldweb"
        secrets.password = "oldvideo"
        defer { secrets.apiKey = nil; secrets.webPassword = nil; secrets.password = nil }
        let store = CameraStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("p-\(UUID()).json"))
        do {
            _ = try await AppModel(store: store).signIn(camera, webPassword: password)
            XCTFail("expected the sign-in to fail", file: file, line: line)
        } catch {
            XCTAssertTrue(expecting(error), "unexpected error: \(error)", file: file, line: line)
        }
        XCTAssertEqual(secrets.apiKey, "oldkey", file: file, line: line)
        XCTAssertEqual(secrets.webPassword, "oldweb", file: file, line: line)
        XCTAssertEqual(secrets.password, "oldvideo", file: file, line: line)
    }

    func testWrongPasswordKeepsOldSecrets() async throws {
        let base = URL(string: "http://127.0.0.1:8080")!
        guard (try? await URLSession.shared.data(from: base)) != nil else { throw XCTSkip("test rig not running") }
        try await assertOldSecretsSurvive(port: 8080, password: "nope") { $0 as? ThinginoClient.Failure == .wrongPassword }
    }

    func testUnreachableCameraKeepsOldSecrets() async throws {
        try await assertOldSecretsSurvive(port: 1, password: "root") { $0 as? ThinginoClient.Failure != .wrongPassword }
    }

    func testRejectedPasswordIsRemembered() {
        let id = UUID()
        XCTAssertFalse(AppModel.wasRejected("nope", by: id))
        AppModel.markRejected("nope", by: id)
        XCTAssertTrue(AppModel.wasRejected("nope", by: id))
        XCTAssertFalse(AppModel.wasRejected("nope", by: UUID()))
    }
}
