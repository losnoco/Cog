import XCTest

private final class ResponseStub: URLProtocol {
	override class func canInit(with request: URLRequest) -> Bool { true }
	override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
	override func stopLoading() {}
	override func startLoading() {
		let url = request.url!
		let status = Int(url.pathComponents[1])!
		let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
		client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
		client?.urlProtocolDidFinishLoading(self)
	}
}

final class ListenBrainzTests: XCTestCase {
	func testOnlyTemporaryFailuresAreRetryable() async throws {
		let config = URLSessionConfiguration.ephemeral
		config.protocolClasses = [ResponseStub.self]
		let session = URLSession(configuration: config)
		defer { session.invalidateAndCancel() }
		for code in [401, 400, 429, 500, 503] {
			let api = ListenBrainzAPI(root: "https://example.invalid/\(code)/1/", token: "test", session: session)
			do {
				_ = try await api.validateToken()
				XCTFail("HTTP \(code) succeeded")
			} catch ListenBrainzError.transient(let status) {
				XCTAssertEqual(status, code)
				XCTAssertTrue([429, 500, 503].contains(code))
			} catch ListenBrainzError.unauthorized {
				XCTAssertEqual(code, 401)
			} catch ListenBrainzError.rejected(let status, _) {
				XCTAssertEqual(status, 400)
				XCTAssertEqual(code, 400)
			}
		}
	}

	func testScrobbleTimeAndDurationSurviveQueueEncoding() throws {
		let track = AudioScrobblerTrack(title: "Song", artist: "Band", albumArtist: nil, album: nil, trackNumber: 2, length: 31.125)
		let listen = try XCTUnwrap(ListenBrainzListen(track: track, listenedAt: Date(timeIntervalSince1970: 12345)))
		let data = try ListenBrainzListen.encoder.encode(listen)
		let stored = try ListenBrainzListen.decoder.decode(ListenBrainzListen.self, from: data)
		XCTAssertEqual(stored.listenedAt, 12345)
		XCTAssertEqual(stored.trackMetadata.additionalInfo.durationMs, 31125)
		XCTAssertNil(ListenBrainzListen(track: track, listenedAt: nil)?.listenedAt)
	}
}
