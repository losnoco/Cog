//
//  PlaylistStoreTests.swift
//  CogPlaylistTests
//

@testable import CogPlaylist
import CoreData
import XCTest

final class PlaylistStoreTests: XCTestCase {
	func testStoreOpensOnTheModel() throws {
		let store = try PlaylistStore(inMemory: true)
		XCTAssertTrue(store.container.managedObjectModel === PlaylistStore.model)
		XCTAssertEqual(Set(PlaylistStore.model.entitiesByName.keys),
		               ["AlbumArtwork", "LyricsCache", "PendingListen", "PlayCount", "Playlist", "PlaylistEntry", "SandboxToken"])
	}

	/// The model's entities are this framework's classes, which the macOS app
	/// and its category extend.
	func testEntitiesAreThisFrameworksClasses() throws {
		let store = try PlaylistStore(inMemory: true)
		let entry = NSEntityDescription.insertNewObject(forEntityName: "PlaylistEntry", into: store.viewContext)
		XCTAssertTrue(entry is PlaylistEntry)
		XCTAssertTrue(Bundle(for: type(of: entry)) == Bundle(for: PlaylistStore.self))
	}

	func testMetadataBlobRoundTripsThroughTheTransformer() throws {
		let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
		defer { try? FileManager.default.removeItem(at: url) }
		do {
			let store = try PlaylistStore(url: url)
			let entry = PlaylistEntry(context: store.viewContext)
			entry.metadataBlob = ["artist": ["A"]] as NSDictionary
			store.save()
		}
		let reopened = try PlaylistStore(url: url)
		let entries = try reopened.viewContext.fetch(NSFetchRequest<PlaylistEntry>(entityName: "PlaylistEntry"))
		XCTAssertEqual((entries.first?.metadataBlob as? NSDictionary)?["artist"] as? [String], ["A"])
	}
}

extension PlaylistStoreTests {
	func testMigratingSinglePlaylistPreservesOrderTagsArtworkAndCounts() throws {
		let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: folder) }
		let url = folder.appendingPathComponent("legacy.sqlite")
		PlaylistStore.registerTransformers()
		try autoreleasepool {
			let bundle = Bundle(for: PlaylistStore.self)
			let mom = try XCTUnwrap(bundle.url(forResource: "DataModel", withExtension: "mom", subdirectory: "DataModel.momd"))
			let old = try XCTUnwrap(NSManagedObjectModel(contentsOf: mom))
			XCTAssertNil(old.entitiesByName["Playlist"])
			// Don't register a second set of model descriptions for the live subclasses.
			for entity in old.entities { entity.managedObjectClassName = "NSManagedObject" }
			let coordinator = NSPersistentStoreCoordinator(managedObjectModel: old)
			let disk = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil, at: url)
			let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
			context.persistentStoreCoordinator = coordinator
			for index in [1, 0] {
				let entry = NSEntityDescription.insertNewObject(forEntityName: "PlaylistEntry", into: context)
				entry.setValue(index, forKey: "index")
				entry.setValue("file:///music/track.flac#\(index)", forKey: "urlString")
				entry.setValue(["title": ["Part \(index)"]], forKey: "metadataBlob")
				entry.setValue("cover", forKey: "artHash")
			}
			let art = NSEntityDescription.insertNewObject(forEntityName: "AlbumArtwork", into: context)
			art.setValue("cover", forKey: "artHash")
			art.setValue(Data([1, 2]), forKey: "artData")
			let count = NSEntityDescription.insertNewObject(forEntityName: "PlayCount", into: context)
			count.setValue(7, forKey: "count")
			try context.save()
			try coordinator.remove(disk)
		}

		for _ in 0..<2 {
			try autoreleasepool {
				let store = try PlaylistStore(url: url)
				let request = NSFetchRequest<PlaylistEntry>(entityName: "PlaylistEntry")
				request.sortDescriptors = [NSSortDescriptor(key: "index", ascending: true)]
				let entries = try store.viewContext.fetch(request)
				XCTAssertEqual(entries.map(\.urlString), ["file:///music/track.flac#0", "file:///music/track.flac#1"])
				XCTAssertEqual(entries.map(\.artHash), ["cover", "cover"])
				XCTAssertEqual((entries.first?.metadataBlob as? NSDictionary)?["title"] as? [String], ["Part 0"])
				XCTAssertEqual(try store.viewContext.fetch(AlbumArtwork.fetchRequest()).first?.artData, Data([1, 2]))
				XCTAssertEqual(try store.viewContext.fetch(PlayCount.fetchRequest()).first?.count, 7)
			}
		}
	}
}
