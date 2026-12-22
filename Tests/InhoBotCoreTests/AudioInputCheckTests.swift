import XCTest
@testable import InhoBotCore

final class AudioInputCheckTests: XCTestCase {
    func testRejectsMissingOrEmptyInput() {
        XCTAssertFalse(AudioInputCheck.isUsable(sampleRate: 0, channelCount: 0))
        XCTAssertFalse(AudioInputCheck.isUsable(sampleRate: 48_000, channelCount: 0))
        XCTAssertFalse(AudioInputCheck.isUsable(sampleRate: 0, channelCount: 1))
        XCTAssertFalse(AudioInputCheck.isUsable(sampleRate: .nan, channelCount: 1))
        XCTAssertFalse(AudioInputCheck.isUsable(sampleRate: 48_000, channelCount: 1, inputAvailable: false))
    }

    func testAcceptsARealMicrophoneFormat() {
        XCTAssertTrue(AudioInputCheck.isUsable(sampleRate: 48_000, channelCount: 1))
        XCTAssertTrue(AudioInputCheck.isUsable(sampleRate: 44_100, channelCount: 2))
    }
}
