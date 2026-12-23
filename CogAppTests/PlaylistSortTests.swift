import XCTest

final class PlaylistSortTests: XCTestCase {
	private let sort = PlaylistSort()
	private let playlist = UUID()

	func testDefaultSortGroupsArtistsAndAlbumsBeforeDiscAndTrack() {
		let descriptors = sort.apply(sort.rules(for: playlist), to: playlist)
		let tracks: NSArray = [
			["artist": "B", "album": "A", "disc": 1, "track": 1],
			["artist": "A", "album": "Album 10", "disc": 1, "track": 1],
			["artist": "A", "album": "Album 2", "disc": 2, "track": 1],
			["artist": "A", "album": "Album 2", "disc": 1, "track": 10],
			["artist": "A", "album": "Album 2", "disc": 1, "track": 2]
		]
		XCTAssertEqual(descriptors.compactMap(\.key), ["artist", "album", "disc", "track"])
		XCTAssertEqual(tracks.sortedArray(using: descriptors) as NSArray, tracks.reverseObjectEnumerator().allObjects as NSArray)
	}

	func testCustomTrackSortRespectsPriorityAndMixedDirections() {
		let rules = [PlaylistSort.Rule(field: .track), .init(field: .playcount, ascending: false)]
		let descriptors = sort.apply(rules, to: playlist)
		let tracks: NSArray = [
			["album": "A", "track": 2, "playCount": "12"],
			["album": "B", "track": 1, "playCount": "2"],
			["album": "C", "track": 1, "playCount": "10"]
		]
		XCTAssertEqual(descriptors.compactMap(\.key), ["track", "playCount"])
		XCTAssertEqual(tracks.sortedArray(using: descriptors) as NSArray, tracks.reverseObjectEnumerator().allObjects as NSArray)
	}

	func testDraftAndOtherPlaylistsLeaveAppliedRulesAlone() {
		let other = UUID()
		_ = sort.apply([.init(field: .date, ascending: false)], to: playlist)
		var draft = sort.rules(for: playlist)
		draft[0].ascending = true
		draft.append(.init(field: .artist))
		XCTAssertEqual(sort.rules(for: other).map(\.field), [.artist, .album, .disc, .track])
		_ = sort.apply(draft, to: other)
		XCTAssertEqual(sort.rules(for: other).map(\.field), [.date, .artist])
		XCTAssertEqual(sort.rules(for: playlist).map(\.field), [.date])
		XCTAssertFalse(sort.rules(for: playlist)[0].ascending)
	}

	func testPickersOfferOnlyUnusedFieldsAndTheirOwnSelection() {
		let rules = sort.rules(for: playlist)
		let unused = PlaylistSort.availableFields(in: rules)
		XCTAssertFalse(unused.contains(.artist))
		XCTAssertTrue(unused.contains(.albumartist))
		let choices = PlaylistSort.availableFields(in: rules, replacing: rules[0])
		XCTAssertTrue(choices.contains(.artist))
		XCTAssertFalse(choices.contains(.album))
	}

	func testColumnShortcutsKeepTheirOwnOrdering() {
		let track = PlaylistSort.descriptors(forColumn: "track", ascending: false)
		XCTAssertEqual(track.compactMap(\.key), ["albumartist", "album", "disc", "track"])
		XCTAssertTrue(track.allSatisfy { !$0.ascending })
		for key in ["artist", "album", "title", "filename", "length", "status"] {
			XCTAssertEqual(PlaylistSort.descriptors(forColumn: key, ascending: true).compactMap(\.key), [key])
		}
		XCTAssertTrue(PlaylistSort.descriptors(forColumn: "index", ascending: true).isEmpty)
	}
}
