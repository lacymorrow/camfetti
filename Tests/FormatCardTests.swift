import XCTest
@testable import CamFetti

/// Deciding when to offer Format SD Card, and reading what the camera says back.
final class FormatCardDecisionTests: XCTestCase {
    static let header = "Filesystem                Size      Used Available Use% Mounted on\n"

    static func reply(size: Int64, df: String?) -> Data {
        let reports = df.map { #","reports":{"partitions_b64":"\#(Data($0.utf8).base64EncodedString())"}"# } ?? ""
        return Data(#"{"ok":true,"data":{"has_sdcard":true,"device":{"name":"mmcblk0","size_bytes":\#(size)}\#(reports)}}"#.utf8)
    }

    /// camera-b, a Wyze v3 on Thingino, read 2026-12-01: a 62.53 GB card with one 117.2 MB partition.
    func testRealPartlySetUpCardOffersFormat() throws {
        let df = Self.header + "/dev/mmcblk0p1          117.2M     83.5M     33.7M  71% /mnt/mmcblk0p1"
        let card = try XCTUnwrap(ThinginoClient.parseCard(Self.reply(size: 62_534_975_488, df: df)))
        XCTAssertFalse(card.isUnformatted)
        let usable = card.usableBytes(on: "/mnt/mmcblk0p1")
        XCTAssertTrue(ThinginoClient.isPartlySetUp(usable: usable, card: card.sizeBytes))
        XCTAssertTrue(RecordingSettings.offersFormat(.cardTooSmall(usable: usable, card: card.sizeBytes)))
    }

    /// Only the df header: the camera sees the card but mounted nothing on it.
    func testCardWithNothingMountedIsUnformatted() throws {
        let card = try XCTUnwrap(ThinginoClient.parseCard(Self.reply(size: 62_534_975_488, df: Self.header)))
        XCTAssertTrue(card.isUnformatted)
        XCTAssertTrue(RecordingSettings.offersFormat(.unformatted(card: card.sizeBytes)))
    }

    func testMissingReportIsNotUnformatted() throws {
        let card = try XCTUnwrap(ThinginoClient.parseCard(Self.reply(size: 62_534_975_488, df: nil)))
        XCTAssertFalse(card.isUnformatted, "an older camera that sends no report keeps the old behavior")
    }

    func testNoOfferWhenFormattingWouldNotHelp() {
        // A whole card that is simply small: formatting gives nothing back.
        XCTAssertFalse(RecordingSettings.offersFormat(.cardTooSmall(usable: 1_900_000_000, card: 2_000_000_000)))
        XCTAssertFalse(RecordingSettings.offersFormat(.unformatted(card: 2_000_000_000)))
        // Set up already, or nothing to format.
        XCTAssertFalse(RecordingSettings.offersFormat(.ready(on: false, recordingNow: false)))
        XCTAssertFalse(RecordingSettings.offersFormat(.noCard))
        XCTAssertFalse(RecordingSettings.offersFormat(.checking))
        XCTAssertFalse(RecordingSettings.offersFormat(.needsWebPassword))
        // Any card the camera reports can be formatted; only a missing or unread one can't.
        XCTAssertTrue(RecordingSettings.canFormat(.ready(on: true, recordingNow: true)))
        XCTAssertTrue(RecordingSettings.canFormat(.unformatted(card: 2_000_000_000)))
        XCTAssertFalse(RecordingSettings.canFormat(.noCard))
        XCTAssertFalse(RecordingSettings.canFormat(.checking))
        XCTAssertFalse(RecordingSettings.canFormat(.needsWebPassword))
        XCTAssertFalse(RecordingSettings.canFormat(.failed("Couldn't reach the camera.")))
        XCTAssertFalse(ThinginoClient.isPartlySetUp(usable: 29_700_000_000, card: 31_914_983_424))
    }

    /// The body Thingino's SD Card page posts (`www/a/tool-sdcard.js`), read by `parse_form_data`.
    func testFormatFormMatchesTheWebPage() throws {
        let items = try XCTUnwrap(URLComponents(string: "?" + ThinginoClient.formatForm)?.queryItems)
        XCTAssertEqual(items, [URLQueryItem(name: "action", value: "format"), URLQueryItem(name: "fstype", value: "exfat")])
    }

    /// `tool-sdcard.cgi` errors carry `message_b64`, and formatsd's output can include terminal colors.
    func testBase64ErrorsAreDecoded() {
        let message = "Formatting failed: \u{1B}[38;5;160mCannot create a partition on /dev/mmcblk0\u{1B}[0m\n"
        let json = #"{"error":{"code":500,"message_b64":"\#(Data(message.utf8).base64EncodedString())"}}"#
        XCTAssertEqual(ThinginoClient.errorMessage(Data(json.utf8)), "Formatting failed: Cannot create a partition on /dev/mmcblk0")
        XCTAssertEqual(ThinginoClient.errorMessage(Data(#"{"error":{"code":422,"message":"Record mount cannot be empty."}}"#.utf8)),
                       "Record mount cannot be empty.")
    }

    func testNotes() {
        let partial = CameraDetailsView.recordingNote(.cardTooSmall(usable: 122_893_107, card: 62_534_975_488))
        XCTAssertTrue(partial.text.contains("Format it"))
        XCTAssertFalse(partial.text.contains("web page"))
        XCTAssertTrue(CameraDetailsView.recordingNote(.unformatted(card: 62_534_975_488)).text.contains("Format it"))
        XCTAssertTrue(CameraDetailsView.recordingNote(.unformatted(card: 2_000_000_000)).text.contains("4 GB or more"))

        let idle = CameraDetailsView.formatNote(.idle, phase: .noCard)
        XCTAssertEqual(idle.text, CameraDetailsView.recordingNote(.noCard).text)
        XCTAssertFalse(CameraDetailsView.formatNote(.formatting, phase: .checking).isError)
        let done = CameraDetailsView.formatNote(.done(usable: 62_491_774_156), phase: .ready(on: false, recordingNow: false))
        XCTAssertTrue(done.text.hasPrefix("Card formatted."))
        XCTAssertFalse(done.isError)
        let failed = CameraDetailsView.formatNote(.failed(RecordingSettings.formatFailure("No SD card detected.")), phase: .noCard)
        XCTAssertTrue(failed.isError)
        XCTAssertEqual(failed.text, "Couldn't format the card. The camera said: No SD card detected.")

        // What a real Wyze v3 sent on 2026-12-01: fdisk's whole session, then an I/O error from mkexfatfs.
        let log = "Formatting failed: - Unmount partition - Repartition card Command (m for help): The number of cylinders for this disk is set to 26784. The partition table has been altered. - Format partition mkexfatfs 1.4.0 Creating... done. Flushing... ERROR: fsync failed: Input/output error. Cannot format /dev/mmcblk0p1"
        let badCard = RecordingSettings.formatFailure(log)
        XCTAssertTrue(badCard.contains("Try a different card"))
        XCTAssertFalse(badCard.contains("cylinders"))
        let longLog = RecordingSettings.formatFailure(String(repeating: "Command (m for help): ", count: 10))
        XCTAssertEqual(longLog, "Couldn't format the card. Try again, or try a different card.")

        for text in [partial.text, done.text, failed.text, RecordingSettings.formatFailure(nil), badCard, longLog] {
            XCTAssertFalse(text.contains("\u{2014}"), "no em dashes")
        }
    }
}

/// Formats the fake Thingino's card (rig/start.sh). Never points anywhere but 127.0.0.1. Skipped when the rig is down.
final class FormatCardRigTests: XCTestCase {
    let base = URL(string: "http://127.0.0.1:8080")!

    private static func rig(_ query: String) async throws -> [String: Any] {
        let url = URL(string: "http://127.0.0.1:8080/_sdcard?\(query)")!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func formats() async throws -> Int { try await rig("")["formats"] as? Int ?? -1 }

    @MainActor
    private func signedIn() async throws -> ThinginoClient {
        var probe = URLRequest(url: base, timeoutInterval: 4)
        probe.httpMethod = "GET"
        guard (try? await URLSession.shared.data(for: probe)) != nil else { throw XCTSkip("test rig not running") }
        let key = try await ThinginoClient(base: base).mintAPIKey(password: "root")
        return ThinginoClient(base: base, apiKey: key)
    }

    override func tearDown() async throws {
        _ = try? await Self.rig("state=full&fail=&seconds=3")
    }

    @MainActor
    func testFormattingAPartlySetUpCardMakesItAllUsable() async throws {
        let client = try await signedIn()
        _ = try await Self.rig("state=partial&fail=&seconds=1")
        let settings = RecordingSettings(client: client)
        await settings.load()
        XCTAssertEqual(settings.phase, .cardTooSmall(usable: 122_893_107, card: 62_534_975_488))
        XCTAssertTrue(settings.showsFormat)

        let before = try await Self.formats()
        await settings.formatCard()
        let after = try await Self.formats()
        XCTAssertEqual(after - before, 1, "exactly one format request")
        XCTAssertEqual(settings.phase, .ready(on: false, recordingNow: false))
        guard case .done(let usable) = settings.format else { return XCTFail("not done: \(settings.format)") }
        XCTAssertEqual(usable, ThinginoClient.bytes("58.2G"))
        XCTAssertTrue(settings.showsFormat, "the row stays, so the card can be formatted again")

        // Record to SD Card works right away on the new partition, with a limit sized to it.
        await settings.set(true)
        XCTAssertEqual(settings.phase, .ready(on: true, recordingNow: true))
        let saved = try await client.recorderSettings()
        XCTAssertEqual(saved.mount, "/mnt/mmcblk0p1")
        XCTAssertEqual(saved.limitGB, 52, "90% of 58.2 GB")
        await settings.set(false)
    }

    @MainActor
    func testRecordingIsBackOnWhenFormatSaysDone() async throws {
        let client = try await signedIn()
        _ = try await Self.rig("state=full&fail=&seconds=1")
        let settings = RecordingSettings(client: client)
        await settings.load()
        await settings.set(true)
        XCTAssertEqual(settings.phase, .ready(on: true, recordingNow: true))
        await settings.formatCard()
        guard case .done = settings.format else { return XCTFail("not done: \(settings.format)") }
        XCTAssertEqual(settings.phase, .ready(on: true, recordingNow: true), "done is only shown once recording is back")
        XCTAssertTrue(settings.showsFormat)
        await settings.set(false)
    }

    @MainActor
    func testUnformattedCardIsOffered() async throws {
        let client = try await signedIn()
        _ = try await Self.rig("state=unformatted&fail=&seconds=0")
        let settings = RecordingSettings(client: client)
        await settings.load()
        XCTAssertEqual(settings.phase, .unformatted(card: 62_534_975_488))
        XCTAssertTrue(settings.showsFormat)
        await settings.formatCard()
        XCTAssertEqual(settings.phase, .ready(on: false, recordingNow: false))
    }

    @MainActor
    func testFailureIsShownAndNeverRetried() async throws {
        let client = try await signedIn()
        _ = try await Self.rig("state=partial&fail=Cannot%20create%20a%20partition%20on%20/dev/mmcblk0&seconds=0")
        let settings = RecordingSettings(client: client)
        await settings.load()
        let before = try await Self.formats()
        await settings.formatCard()
        let after = try await Self.formats()
        XCTAssertEqual(after - before, 1, "one request, no automatic retry")
        XCTAssertEqual(settings.format, .failed("Couldn't format the card. The camera said: Formatting failed: Cannot create a partition on /dev/mmcblk0"))
        XCTAssertTrue(settings.showsFormat, "Try Again stays")
        XCTAssertFalse(settings.busy)
    }

    @MainActor
    func testWrongKeyAsksForThePasswordWithoutRetrying() async throws {
        _ = try await signedIn()
        _ = try await Self.rig("state=partial&fail=&seconds=0")
        let settings = RecordingSettings(client: ThinginoClient(base: base, apiKey: "00"))
        let before = try await Self.formats()
        await settings.formatCard()
        let after = try await Self.formats()
        XCTAssertEqual(after, before, "a 401 formats nothing")
        XCTAssertEqual(settings.phase, .needsWebPassword)
        XCTAssertEqual(settings.format, .idle)
    }
}
