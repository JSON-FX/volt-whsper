import XCTest
@testable import VoltWhispr

final class MediaResumeDecisionTests: XCTestCase {
    private func state(_ id: String?, _ playing: Bool) -> MediaResumeDecision.State {
        MediaResumeDecision.State(bundleIdentifier: id, playing: playing)
    }

    func testResumesWhenSameAppStillPaused() {
        XCTAssertTrue(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.spotify.client", false)))
    }

    func testDoesNotResumeWhenSameAppNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.spotify.client", true)))
    }

    func testDoesNotResumeWhenDifferentAppIsNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client",
            current: state("com.apple.Safari", false)))
    }

    func testDoesNotResumeWhenNothingIsNowPlaying() {
        XCTAssertFalse(MediaResumeDecision.shouldResume(
            rememberedBundleID: "com.spotify.client", current: nil))
    }
}
