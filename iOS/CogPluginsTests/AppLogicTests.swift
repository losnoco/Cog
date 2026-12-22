import CogPlaylist
import CoreData
import XCTest

@MainActor
final class AppLogicTests: XCTestCase {
	func testRepointPreservesCueFragmentAndLeavesSiblingFolderAlone() throws {
		let store = try PlaylistStore(inMemory: true)
		let entries = try ["Old", "Older"].map { folder in
			let entry = PlaylistEntry(context: store.viewContext)
			entry.url = try XCTUnwrap(URL(string: "file:///\(folder)/Album%20A/disc.cue#3"))
			entry.error = true
			return entry
		}
		XCTAssertEqual(MusicImporter.repoint(entries, from: "/Old", to: "/New Library"), 1)
		XCTAssertEqual(entries[0].url?.path, "/New Library/Album A/disc.cue")
		XCTAssertEqual(entries[0].url?.fragment, "3")
		XCTAssertFalse(entries[0].error)
		XCTAssertTrue(entries[1].error)
		XCTAssertEqual(entries[1].url?.path, "/Older/Album A/disc.cue")
		XCTAssertEqual(MusicImporter.repoint(entries, from: "/Old", to: "/New Library"), 0)
	}

	func testDuplicateAndDeletedPlaybackCallbacksDoNotAddPlays() throws {
		let store = try PlaylistStore(inMemory: true)
		let previous = PlaylistController.container
		PlaylistController.container = store.container
		defer { PlaylistController.container = previous }
		let entry = PlaylistEntry(context: store.viewContext)
		entry.url = URL(fileURLWithPath: "/Music/song.flac")
		entry.metadataBlob = ["title": ["Song"], "artist": ["Band"], "album": ["Album"]] as NSDictionary
		PlayCounts.record(entry)
		PlayCounts.record(entry)
		entry.countAdded = false
		entry.deLeted = true
		PlayCounts.record(entry)
		let items = try store.viewContext.fetch(NSFetchRequest<NSManagedObject>(entityName: "PlayCount"))
		XCTAssertEqual(items.count, 1)
		XCTAssertEqual(items.first?.value(forKey: "count") as? Int64, 1)
	}
}
