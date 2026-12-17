//
//  MusicLocations.swift
//  Cog (iOS)
//
//  The files and folders picked in Files, played where they are: the picker
//  grants access to each (a folder's covers everything inside it, files
//  added later included), a bookmark keeps it from one launch to the next,
//  and the app holds it for as long as it runs, as the decoders open
//  files by path whenever they please.
//

import CogPlaylist
import Foundation

@MainActor
final class MusicLocations: NSObject, ObservableObject {
	struct Location: Codable, Identifiable, Hashable {
		var bookmark: Data
		/// Where it was when last resolved, which the playlist's entries
		/// under it start with.
		var path: String
		var id: String { path }
		var name: String { (path as NSString).lastPathComponent }
	}

	@Published private(set) var locations: [Location] = []
	/// The resolved URLs being accessed, by path.
	private var accessed: [String: URL] = [:]
	/// How the app asks for a folder whose files a container plays: presents
	/// the folder picker at it, and calls back on the main actor with what
	/// was picked, or nil. CogApp sets it.
	nonisolated(unsafe) var folderPicker: ((URL, @escaping @MainActor (URL?) -> Void) -> Void)?

	/// One folder request at a time, so several containers in one add share
	/// the grant the first of them asked for.
	private nonisolated static let requestLock = NSLock()

	private static var storeURL: URL {
		let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
		try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
		return support.appendingPathComponent("MusicLocations.plist")
	}

	override init() {
		super.init()
		if let data = try? Data(contentsOf: Self.storeURL) {
			locations = (try? PropertyListDecoder().decode([Location].self, from: data)) ?? []
		}
	}

	/// Resolves every bookmark and starts accessing it. A location that has
	/// moved since (bookmarks follow renames and moves) takes the playlist's
	/// entries under it along.
	func restore(in model: PlaylistModel) {
		var moved = 0
		for (index, location) in locations.enumerated() {
			var stale = false
			guard let url = try? URL(resolvingBookmarkData: location.bookmark, options: .withoutUI, bookmarkDataIsStale: &stale) else {
				NSLog("Could not resolve the bookmark for \(location.path)")
				continue
			}
			_ = url.startAccessingSecurityScopedResource()
			accessed[url.path] = url
			if url.path != location.path {
				moved += MusicImporter.repoint(model.allEntries, from: location.path, to: url.path)
				locations[index].path = url.path
			}
			if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
				locations[index].bookmark = fresh
			}
		}
		if moved > 0 { model.store.save() }
		save()
	}

	/// Keeps access to what was picked and returns it to add, all of it:
	/// what lies inside a location already held needs no bookmark of its
	/// own, nor does the app's own container.
	func add(_ urls: [URL]) -> [URL] {
		let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path
		for url in urls {
			_ = url.startAccessingSecurityScopedResource()
			let path = url.path
			if Self.path(path, isInside: home) || locations.contains(where: { Self.path(path, isInside: $0.path) }) {
				continue
			}
			// Not .minimalBookmark: macOS, which also runs this app on a Mac,
			// refuses it for the security-scoped URLs the picker grants.
			guard let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
				NSLog("Could not bookmark \(path); it plays until Cog quits")
				continue
			}
			// A folder that holds locations already stands for them.
			for inner in locations where Self.path(inner.path, isInside: path) {
				stopAccessing(inner)
			}
			locations.removeAll { Self.path($0.path, isInside: path) }
			locations.append(Location(bookmark: bookmark, path: path))
			accessed[path] = url
		}
		save()
		return urls
	}

	/// Gives up a location: its entries stay in the playlist but no longer
	/// play.
	func remove(_ location: Location) {
		stopAccessing(location)
		locations.removeAll { $0 == location }
		save()
	}

	private func stopAccessing(_ location: Location) {
		accessed.removeValue(forKey: location.path)?.stopAccessingSecurityScopedResource()
	}

	private func save() {
		do {
			try PropertyListEncoder().encode(locations).write(to: Self.storeURL, options: .atomic)
		} catch {
			NSLog("Could not save the music locations: \(error)")
		}
	}

	/// The path itself, or anything under it.
	private static func path(_ path: String, isInside folder: String) -> Bool {
		path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
	}
}

// MARK: - PlaylistExpanderSandbox

extension MusicLocations: PlaylistExpanderSandbox {
	/// Access is held for as long as the app runs (add, restore), so the
	/// expander's folder listing needs no bracket of its own.
	nonisolated func beginAccess(toFolder url: URL) -> UnsafeRawPointer? { nil }
	nonisolated func endAccess(_ handle: UnsafeRawPointer?) {}

	/// What was picked is bookmarked before it is expanded; what lies inside
	/// a location needs no bookmark of its own.
	nonisolated func addFolder(_ url: URL) {}
	nonisolated func addFile(_ url: URL) {}

	/// A container (a playlist, a cue sheet) plays files beside itself, which
	/// on a Mac the picker's grant of the container alone does not cover:
	/// asks for the folder, as the macOS app's broker does with its open
	/// panel, and holds it like any picked location. The expander waits, so
	/// the tracks are readable when it goes on to read them.
	nonisolated func requestFolder(forFile url: URL) {
		let folder = url.deletingLastPathComponent()
		if Self.canRead(in: folder, excluding: url.lastPathComponent) { return }
		Self.requestLock.lock()
		defer { Self.requestLock.unlock() }
		// An earlier request in this add may have been granted it since.
		if Self.canRead(in: folder, excluding: url.lastPathComponent) { return }
		guard let folderPicker else { return }
		let done = DispatchSemaphore(value: 0)
		folderPicker(folder) { picked in
			if let picked { _ = self.add([picked]) }
			done.signal()
		}
		done.wait()
	}

	/// Whether the files inside the folder can be read, which a picked
	/// file's own scope does not give on a Mac. Listing alone does not show
	/// it: the sandbox may allow the listing while denying the files. The
	/// container itself is left out, being readable by its own grant; with
	/// no file of its own beside it, one in a subfolder stands for them.
	private nonisolated static func canRead(in folder: URL, excluding name: String) -> Bool {
		guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
		var subfolders: [URL] = []
		for entry in entries where !entry.hasPrefix(".") && entry != name {
			let url = folder.appendingPathComponent(entry)
			var isDirectory: ObjCBool = false
			guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
			if isDirectory.boolValue {
				subfolders.append(url)
			} else {
				return canOpen(url)
			}
		}
		for subfolder in subfolders {
			guard let inner = try? FileManager.default.contentsOfDirectory(atPath: subfolder.path) else { continue }
			for entry in inner where !entry.hasPrefix(".") {
				let url = subfolder.appendingPathComponent(entry)
				var isDirectory: ObjCBool = false
				if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue {
					return canOpen(url)
				}
			}
		}
		return true
	}

	private nonisolated static func canOpen(_ url: URL) -> Bool {
		let fd = open(url.path, O_RDONLY)
		guard fd >= 0 else { return false }
		close(fd)
		return true
	}
}
