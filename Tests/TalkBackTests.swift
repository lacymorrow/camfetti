import XCTest
@testable import CamFetti

final class TalkBackTests: XCTestCase {
    /// DESCRIBE reply from a Wyze v3 on Thingino prudynt, with the backchannel Require header.
    let prudyntSDP = """
    v=0\r
    o=- 1846179458 1 IN IP4 192.168.1.163\r
    s=thingino prudynt (unknown)\r
    t=0 0\r
    a=control:*\r
    m=video 0 RTP/AVP 96\r
    a=control:track1\r
    a=rtpmap:96 H264/90000\r
    m=audio 0 RTP/AVP 97\r
    a=control:track2\r
    a=rtpmap:97 mpeg4-generic/48000/1\r
    m=audio 0 RTP/AVP 97 102 0 8\r
    a=control:track0\r
    a=sendonly\r
    a=rtpmap:97 mpeg4-generic/48000\r
    a=rtpmap:102 OPUS/48000/2\r
    a=rtpmap:0 PCMU/8000\r
    a=rtpmap:8 PCMA/8000\r

    """

    func testFindsPrudyntBackchannel() {
        XCTAssertEqual(TalkBackWire.backchannel(in: prudyntSDP), .init(control: "track0", payloadType: 0))
    }

    func testPrefersPCMAWhenOnlyOption() {
        let sdp = "v=0\r\nm=audio 0 RTP/AVP 8\r\na=control:back\r\na=sendonly\r\na=rtpmap:8 PCMA/8000\r\n"
        XCTAssertEqual(TalkBackWire.backchannel(in: sdp), .init(control: "back", payloadType: 8))
    }

    func testNoSpeakerWithoutSendonly() {
        let sdp = "v=0\r\nm=audio 0 RTP/AVP 0\r\na=control:track2\r\na=rtpmap:0 PCMU/8000\r\n"
        XCTAssertNil(TalkBackWire.backchannel(in: sdp))
    }

    func testControlURL() {
        XCTAssertEqual(TalkBackWire.controlURL("track0", base: "rtsp://h:554/ch0"), "rtsp://h:554/ch0/track0")
        XCTAssertEqual(TalkBackWire.controlURL("track0", base: "rtsp://h:554/ch0/"), "rtsp://h:554/ch0/track0")
        XCTAssertEqual(TalkBackWire.controlURL("rtsp://x/t", base: "rtsp://h/ch0"), "rtsp://x/t")
    }

    func testG711() {
        XCTAssertEqual(TalkBackWire.ulaw(0), 0xFF)
        XCTAssertEqual(TalkBackWire.ulaw(32767), 0x80)
        XCTAssertEqual(TalkBackWire.ulaw(-32768), 0x00)
        XCTAssertEqual(TalkBackWire.alaw(0), 0xD5)
        XCTAssertEqual(TalkBackWire.alaw(-8), 0x55)
    }

    func testInterleavedRTP() {
        let frame = TalkBackWire.interleaved(channel: 0, payloadType: 0, sequence: 0x0102, timestamp: 0x03040506,
                                            ssrc: 0x0708090A, marker: true, payload: Data([0xAA, 0xBB]))
        XCTAssertEqual([UInt8](frame), [0x24, 0x00, 0x00, 0x0E,
                                        0x80, 0x80, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x0A,
                                        0xAA, 0xBB])
    }

    func testAuthorization() {
        XCTAssertEqual(TalkBackWire.authorization(challenge: "Basic realm=\"thingino\"", method: "DESCRIBE", uri: "rtsp://h/ch0",
                                                  username: "thingino", password: "thingino"),
                       "Basic dGhpbmdpbm86dGhpbmdpbm8=")
        let digest = TalkBackWire.authorization(challenge: "Digest realm=\"cam\", nonce=\"abc\"", method: "DESCRIBE",
                                                uri: "rtsp://h/ch0", username: "thingino", password: "pw")
        XCTAssertTrue(digest?.contains("response=\"dd574f98d1653717f32e7c1f70662117\"") == true)
        XCTAssertNil(TalkBackWire.authorization(challenge: "Bearer x", method: "DESCRIBE", uri: "u", username: "a", password: "b"))
    }
}
