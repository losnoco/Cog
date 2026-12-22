import MCP
import NIOHTTP1
import XCTest

final class RemoteControlTests: XCTestCase {
	func testEveryServedRouteIsDocumented() throws {
		let data = try XCTUnwrap(RemoteControlDocumentation.data(for: .openAPI))
		let documented = RemoteControlDocumentation.documentedRoutes(in: String(decoding: data, as: UTF8.self))
		let served = RemoteControlHTTPRouter.routes.map { "\($0.method.rawValue) \($0.path)" }
		XCTAssertEqual(documented, Set(served))
		XCTAssertEqual(documented.count, served.count)
	}
}

@MainActor
private final class PlayerSpy: NSObject, CogRemoteControlTarget {
	var volumes = [Double]()
	var track: [String: Any]?
	func remotePlay() { XCTFail() }
	func remotePause() { XCTFail() }
	func remoteResume() { XCTFail() }
	func remoteStop() { XCTFail() }
	func remoteNext() { XCTFail() }
	func remotePrevious() { XCTFail() }
	func remoteNowPlaying() -> [String: Any]? { track }
	func remoteArtwork() -> [String: Any]? { nil }
	func remoteSetCurrentRating(_ rating: Int) -> Bool { XCTFail(); return false }
	func remoteInfo(forEntryAt index: NSNumber?) -> [String: Any]? { nil }
	func remoteSignalPath() -> [String: Any]? { nil }
	func remoteVolume() -> Double { volumes.last ?? 50 }
	func remoteSetVolume(_ volume: Double) { volumes.append(volume) }
	func remotePosition() -> NSNumber? { nil }
	func remoteSeek(to position: Double) { XCTFail() }
	func remoteIsSeekable() -> Bool { false }
	func remoteShuffleMode() -> String { "off" }
	func remoteSetShuffleMode(_ mode: String) { XCTFail() }
	func remoteRepeatMode() -> String { "none" }
	func remoteSetRepeatMode(_ mode: String) { XCTFail() }
	func remoteListPlaylist() -> [[String: Any]] { [] }
	func remoteListPlaylist(id: String) -> [[String: Any]]? { nil }
	func remoteListPlaylists() -> [[String: Any]] { [] }
	func remoteShowPlaylist(id: String) -> Bool { XCTFail(); return false }
	func remoteShownPlaylistID() -> String? { nil }
	func remotePlayingPlaylistID() -> String? { nil }
	func remoteSetRating(_ rating: Int, forEntryAt index: Int) -> Bool { XCTFail(); return false }
	func remoteAdd(toPlaylist urls: [String]) -> Int { XCTFail(); return 0 }
	func remoteRemoveFromPlaylist(at index: Int) -> Bool { XCTFail(); return false }
	func remotePlayPlaylistEntry(at index: Int) -> Bool { XCTFail(); return false }
	func remoteToggleQueue(at index: Int) -> NSNumber? { XCTFail(); return nil }
}

extension RemoteControlTests {
	@MainActor func testBothTransportsClampVolumeOnce() throws {
		let player = PlayerSpy()
		let result = try RemoteControlTools.callOnMain(name: "set_volume", arguments: ["volume": .int(110)], target: player)
		XCTAssertEqual(result.isError, false)
		XCTAssertEqual(player.volumes, [100])
		let response = RemoteControlHTTPRouter.perform(.setVolume, success: .ok, parameters: [:], query: [:],
		                                               body: ["volume": 110], target: player)
		XCTAssertEqual(response.status, .ok)
		XCTAssertEqual(try JSONDecoder().decode([String: Double].self, from: response.body), ["volume": 100])
		XCTAssertEqual(player.volumes, [100, 100])
	}

	@MainActor func testInvalidIndexDoesNotReachPlayer() {
		let player = PlayerSpy()
		XCTAssertThrowsError(try RemoteControlTools.callOnMain(name: "play_playlist_entry", arguments: ["index": .bool(true)], target: player))
		let response = RemoteControlHTTPRouter.perform(.playPlaylistEntry, success: .ok, parameters: ["index": "bogus"],
		                                               query: [:], body: ["index": 2], target: player)
		XCTAssertEqual(response.status, .badRequest)
	}

	func testHTTPChecksTokenAndOriginBeforeDispatch() {
		let config = RemoteControlHTTPConfiguration(port: 7777, allowLAN: false, token: "example", allowTokenlessLocalhost: false)
		var request = HTTPRequestHead(version: .http1_1, method: .POST, uri: "/v1/play")
		request.headers.add(name: "Host", value: "localhost:7777")
		func verdict() -> RemoteControlHTTPAuth.Verdict {
			RemoteControlHTTPAuth.check(head: request, peer: nil, configuration: config)
		}
		guard case .unauthorized = verdict() else { return XCTFail("Missing token accepted") }
		request.headers.add(name: "Authorization", value: "Bearer example")
		XCTAssertEqual(verdict(), .allowed)
		request.headers.add(name: "Origin", value: "http://localhost:7778")
		guard case .forbidden = verdict() else { return XCTFail("Cross-origin request accepted") }
	}

	@MainActor func testSnapshotPrecedesTrackAndStateEvents() async {
		let player = PlayerSpy()
		let stream = RemoteControlEventStream(target: player)
		defer { stream.stop() }
		let snapshot = expectation(description: "Initial snapshot")
		let transition = expectation(description: "Track before state")
		stream.add(UUID()) { chunk in
			if chunk.hasPrefix("event: snapshot") {
				snapshot.fulfill()
			} else if chunk.hasPrefix("event: track"), chunk.contains("\n\nevent: state") {
				transition.fulfill()
			}
		}
		player.track = ["title": "Song", "status": "playing"]
		await fulfillment(of: [snapshot, transition], timeout: 5, enforceOrder: true)
	}
}
