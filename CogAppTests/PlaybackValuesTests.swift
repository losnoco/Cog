import XCTest

final class PlaybackValuesTests: XCTestCase {
	func testSeekReadsFractionalSecondsFromScalarSender() {
		XCTAssertEqual(PlaybackValues.seekTime(from: NSNumber(value: 12.375)), 12.375)
		XCTAssertNil(PlaybackValues.seekTime(from: NSObject()))
		XCTAssertNil(PlaybackValues.seekTime(from: nil))
	}

	func testScrobbleCutoffs() {
		XCTAssertEqual([0, 29.99, 30, 300, 480, 900].map(PlaybackValues.scrobbleThreshold), [0, 0, 15, 150, 240, 240])
	}

	func testClosingOrReplacingPreviewInvalidatesPendingRead() {
		var request = PreviewRequest()
		let first = request.begin()
		let next = request.begin()
		XCTAssertFalse(request.accepts(first))
		XCTAssertTrue(request.accepts(next))
		request.cancel()
		XCTAssertFalse(request.accepts(next))
	}

	func testNestedAccessStopsOnceEvenWhenShuttingDownEarly() {
		for earlyShutdown in [false, true] {
			let access = SandboxAccess()
			var starts = 0
			var stops = 0
			for _ in 0..<2 {
				access.begin(start: { starts += 1; return true }, stop: { stops += 1 })
			}
			XCTAssertFalse(access.end())
			XCTAssertEqual(stops, 0)
			if earlyShutdown { access.shutdown() }
			XCTAssertTrue(access.end())
			XCTAssertEqual(starts, 1)
			XCTAssertEqual(stops, 1)
		}
	}

	func testUnsuccessfulScopeIsNeverReleased() {
		let access = SandboxAccess()
		access.begin(start: { false }, stop: { XCTFail("No scope was acquired") })
		XCTAssertTrue(access.end())
	}
}
