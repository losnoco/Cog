//
//  PluginCache.swift
//  CogAudio Framework
//
//  The metadata/properties cache PluginController keeps, moved out of C++
//  (std::thread/std::mutex/std::map) into Swift. Entries expire ten seconds
//  after their last access; a background thread sweeps them every quarter
//  second and resets the redundant data store once the cache empties.
//

import Foundation

private class CachedMetadata {
	var timeAccessed = Date()
	var properties: [AnyHashable: Any]?
	var metadata: [AnyHashable: Any]?
}

private class CachedFolderArt {
	var timeAccessed = Date()
	var image: Data? // nil stands for "looked, found none" (the old NSNull)
	var looked = false
}

@objc(PluginCache)
public final class PluginCache: NSObject, @unchecked Sendable {
	@objc public static let shared = PluginCache()

	private let lock = NSLock()
	private var cacheList: [String: CachedMetadata] = [:]
	private var folderArtList: [String: CachedFolderArt] = [:]
	private var dataStore: RedundantPlaylistDataStore?

	private nonisolated(unsafe) var running = false
	private nonisolated(unsafe) var stopped = false
	private var thread: Thread?

	private static let inAppExtension: Bool = {
		return (Bundle.main.bundlePath as NSString).pathExtension == "appex"
	}()

	private func key(_ url: URL, skipCue: Bool) -> String {
		return url.absoluteString + (skipCue ? "\u{1f}skip-cue" : "\u{1f}with-cue")
	}

	@objc public func start() {
		if let cls = NSClassFromString("RedundantPlaylistDataStore") as? RedundantPlaylistDataStore.Type {
			dataStore = cls.init()
		}
		running = true
		stopped = false
		let t = Thread { [weak self] in
			self?.run()
		}
		t.name = "org.cogx.cog.plugin-cache"
		thread = t
		t.start()
	}

	@objc public func stop() {
		running = false
		while !stopped {
			usleep(500)
		}
		thread = nil
		dataStore = nil
	}

	private func run() {
		while running {
			autoreleasepool {
				lock.lock()
				let now = Date()
				let originalSize = cacheList.count
				cacheList = cacheList.filter { now.timeIntervalSince($0.value.timeAccessed) < 10 }
				folderArtList = folderArtList.filter { now.timeIntervalSince($0.value.timeAccessed) < 10 }
				if originalSize > 0 && cacheList.isEmpty {
					dataStore?.reset()
				}
				lock.unlock()
			}
			Thread.sleep(forTimeInterval: 0.25)
		}
		stopped = true
	}

	@objc public func insertProperties(_ url: URL, skipCue: Bool, properties: [AnyHashable: Any]) {
		lock.lock()
		defer { lock.unlock() }
		var properties = properties
		if let dataStore {
			properties = dataStore.coalesceEntryInfo(properties)
		}
		let entry = cacheList[key(url, skipCue: skipCue)] ?? CachedMetadata()
		entry.properties = properties
		entry.timeAccessed = Date()
		cacheList[key(url, skipCue: skipCue)] = entry
	}

	@objc public func insertMetadata(_ url: URL, skipCue: Bool, metadata: [AnyHashable: Any]) {
		lock.lock()
		defer { lock.unlock() }
		var metadata = metadata
		if let dataStore {
			metadata = dataStore.coalesceEntryInfo(metadata)
		}
		let entry = cacheList[key(url, skipCue: skipCue)] ?? CachedMetadata()
		entry.metadata = metadata
		entry.timeAccessed = Date()
		cacheList[key(url, skipCue: skipCue)] = entry
	}

	// Drops the file's entries, both cue variants, and those of its subsongs
	// ("file#3"), whose keys start with the file's.
	@objc public func forget(_ url: URL) {
		lock.lock()
		defer { lock.unlock() }
		let file = url.absoluteString
		let subsongs = file + "#"
		cacheList = cacheList.filter { entry in
			let k = entry.key
			let sameFile = k.hasPrefix(file) && (k.count == file.count || k[k.index(k.startIndex, offsetBy: file.count)] == "\u{1f}")
			let subsong = k.hasPrefix(subsongs)
			return !(sameFile || subsong)
		}
	}

	@objc public func accessProperties(_ url: URL, skipCue: Bool) -> [AnyHashable: Any]? {
		lock.lock()
		defer { lock.unlock() }
		let entry = cacheList[key(url, skipCue: skipCue)] ?? CachedMetadata()
		cacheList[key(url, skipCue: skipCue)] = entry
		if let properties = entry.properties {
			entry.timeAccessed = Date()
			return properties
		}
		return nil
	}

	@objc public func accessMetadata(_ url: URL, skipCue: Bool) -> [AnyHashable: Any]? {
		lock.lock()
		defer { lock.unlock() }
		let entry = cacheList[key(url, skipCue: skipCue)] ?? CachedMetadata()
		cacheList[key(url, skipCue: skipCue)] = entry
		if let metadata = entry.metadata {
			entry.timeAccessed = Date()
			return metadata
		}
		return nil
	}

	// The cover image file in each folder lately looked in, so adding a
	// folder's tracks lists it and reads its cover once, not once a track.
	@objc public func folderCoverArt(_ path: String) -> Data? {
		// A preview reads only the file it shows: listing its folder would have
		// macOS ask for access to the Desktop, Downloads or a network volume.
		if PluginCache.inAppExtension { return nil }

		lock.lock()
		if let entry = folderArtList[path] {
			entry.timeAccessed = Date()
			let image = entry.image
			lock.unlock()
			return image
		}
		lock.unlock()

		// Gather list of candidate image files
		let fileNames = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
		let types = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]
		let imageFileNames = (fileNames as NSArray).pathsMatchingExtensions(types)

		var image: Data?
		for case let fileName as String in imageFileNames {
			if PluginController.isCoverFile(fileName) {
				image = try? Data(contentsOf: URL(fileURLWithPath: (path as NSString).appendingPathComponent(fileName)))
				break
			}
		}

		lock.lock()
		let entry = folderArtList[path] ?? CachedFolderArt()
		entry.image = image
		entry.looked = true
		entry.timeAccessed = Date()
		folderArtList[path] = entry
		lock.unlock()
		return image
	}
}
