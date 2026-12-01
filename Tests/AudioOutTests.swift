import XCTest
@testable import CamFetti

final class AudioOutTests: XCTestCase {
    /// ADTS header as sent by a Wyze v3 on Thingino (AAC LC, 48 kHz, mono, no CRC), for a frame of `total` bytes.
    func adts(total: Int) -> [UInt8] {
        [0xFF, 0xF1, 0x4C, 0x40 | UInt8((total >> 11) & 0x03), UInt8((total >> 3) & 0xFF), UInt8((total & 0x07) << 5) | 0x1F, 0xFC]
    }

    func testRawAACPassesThrough() {
        let raw = Data([0x01, 0x10, 0x35, 0xAC, 0xF0])
        XCTAssertEqual(AudioOut.rawAAC(raw), [raw])
    }

    func testStripsADTSHeader() {
        let payload: [UInt8] = [0x21, 0x10, 0x05, 0x40]
        let frame = Data(adts(total: 7 + payload.count) + payload)
        XCTAssertEqual(AudioOut.rawAAC(frame), [Data(payload)])
    }

    func testSplitsSeveralADTSFrames() {
        let a: [UInt8] = [0x21, 0x10], b: [UInt8] = [0x21, 0x20, 0x30]
        let packet = Data(adts(total: 9) + a + adts(total: 10) + b)
        XCTAssertEqual(AudioOut.rawAAC(packet), [Data(a), Data(b)])
    }

    func testTruncatedADTSDropsBadFrame() {
        let packet = Data(adts(total: 50) + [0x21, 0x10])
        XCTAssertEqual(AudioOut.rawAAC(packet), [])
    }
}
