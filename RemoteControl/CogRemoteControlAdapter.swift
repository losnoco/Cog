//
//  CogRemoteControlAdapter.swift
//  Cog
//
//  Created by Kevin López Brante on 2026-07-01.
//

import Cocoa
import CogPlaylist

/// Implements the CogRemoteControlTarget boundary protocol against Cog's own
/// controllers. Metadata that lives in PlaylistEntry's Objective-C category
/// (title/artist/album/length/url) is read via KVC, since that category's
/// header can't be imported into Swift.
@available(macOS 13.0, *)
@MainActor final class CogRemoteControlAdapter: NSObject, CogRemoteControlTarget {
	private var appController: AppController? {
		NSApp.delegate as? AppController
	}

	private var playback: PlaybackController? {
		appController?.playbackController
	}

	private var playlist: PlaylistController? {
		appController?.playlistController
	}

	// MARK: - Transport

	func remotePlay() {
		guard let playback else { return }
		switch playback.playbackStatus {
		case .paused:
			playback.resume(nil)
		case .stopped, .stopping:
			playback.play(nil)
		default:
			break
		}
	}

	func remotePause() {
		playback?.pauseResume(nil)
	}

	func remoteResume() {
		guard let playback, playback.playbackStatus == .paused else { return }
		playback.resume(nil)
	}

	func remoteStop() {
		playback?.stop(nil)
	}

	func remoteNext() {
		playback?.next(nil)
	}

	func remotePrevious() {
		playback?.prev(nil)
	}

	// MARK: - Now playing

	func remoteNowPlaying() -> [String: Any]? {
		guard let playback,
		      let entry = playlist?.value(forKey: "currentEntry") as? PlaylistEntry
		else { return nil }

		let status: String
		switch playback.playbackStatus {
		case .playing:
			status = "playing"
		case .paused:
			status = "paused"
		default:
			return nil
		}

		var info: [String: Any] = [
			"status": status,
			"position": playback.position,
			"seekable": playback.seekable,
		]
		info.merge(Self.metadata(of: entry)) { current, _ in current }
		return info
	}

	func remoteArtwork() -> [String: Any]? {
		guard let entry = currentEntry,
		      let data = entry.albumArtInternal, !data.isEmpty
		else { return nil }
		return ["data": data, "mimeType": Self.imageMIMEType(of: data)]
	}

	func remoteSetCurrentRating(_ rating: Int) -> Bool {
		guard let entry = currentEntry else { return false }
		setRating(rating, of: entry)
		return true
	}

	/// The entry playing or paused, nil when stopped.
	private var currentEntry: PlaylistEntry? {
		guard let playback,
		      playback.playbackStatus == .playing || playback.playbackStatus == .paused
		else { return nil }
		return playlist?.currentEntry
	}

	private func setRating(_ rating: Int, of entry: PlaylistEntry) {
		playlist?.ratingUpdated(with: entry, rating: CGFloat(min(max(rating, 0), 5)))
	}

	/// Title, artist, album, length, URL and rating of `entry`, where known.
	private static func metadata(of entry: PlaylistEntry) -> [String: Any] {
		var info: [String: Any] = [:]
		info["title"] = entry.value(forKey: "title") as? String
		info["artist"] = entry.value(forKey: "artist") as? String
		info["album"] = entry.value(forKey: "album") as? String
		info["length"] = (entry.value(forKey: "length") as? NSNumber)?.doubleValue
		info["url"] = (entry.value(forKey: "url") as? URL)?.absoluteString
		info["rating"] = Int(entry.rating.rounded())
		return info
	}

	/// The image type by its magic bytes; artwork is stored as the plugins
	/// found it.
	private static func imageMIMEType(of data: Data) -> String {
		let bytes = [UInt8](data.prefix(12))
		func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
			bytes.count >= offset + prefix.count && Array(bytes[offset ..< offset + prefix.count]) == prefix
		}
		if starts([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
		if starts([0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
		if starts(Array("GIF8".utf8)) { return "image/gif" }
		if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "image/webp" }
		if starts(Array("BM".utf8)) { return "image/bmp" }
		if starts([0x49, 0x49, 0x2A, 0x00]) || starts([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
		if starts(Array("ftyp".utf8), at: 4) {
			let brand = String(decoding: bytes[8 ..< min(12, bytes.count)], as: UTF8.self)
			if brand.hasPrefix("avi") { return "image/avif" }
			if ["heic", "heix", "mif1", "msf1"].contains(brand) { return "image/heic" }
		}
		return "application/octet-stream"
	}

	// MARK: - Volume

	func remoteVolume() -> Double {
		playback?.volume() ?? 0
	}

	func remoteSetVolume(_ volume: Double) {
		playback?.setVolume(volume)
	}

	// MARK: - Position

	func remotePosition() -> NSNumber? {
		guard let playback,
		      playback.playbackStatus == .playing || playback.playbackStatus == .paused
		else { return nil }
		return playback.position as NSNumber
	}

	func remoteSeek(to position: Double) {
		appController?.clickSeek(position)
	}

	func remoteIsSeekable() -> Bool {
		playback?.seekable ?? false
	}

	// MARK: - Shuffle / Repeat

	func remoteShuffleMode() -> String {
		switch playlist?.shuffle() {
		case .albums:
			return "albums"
		case .all:
			return "all"
		default:
			return "off"
		}
	}

	func remoteSetShuffleMode(_ mode: String) {
		let value: ShuffleMode
		switch mode {
		case "albums":
			value = .albums
		case "all":
			value = .all
		default:
			value = .off
		}
		playlist?.setShuffle(value)
	}

	func remoteRepeatMode() -> String {
		switch playlist?.repeat() {
		case .repeatOne:
			return "one"
		case .repeatAlbum:
			return "album"
		case .repeatAll:
			return "all"
		default:
			return "none"
		}
	}

	func remoteSetRepeatMode(_ mode: String) {
		let value: RepeatMode
		switch mode {
		case "one":
			value = .repeatOne
		case "album":
			value = .repeatAlbum
		case "all":
			value = .repeatAll
		default:
			value = .noRepeat
		}
		playlist?.setRepeat(value)
	}

	// MARK: - Playlist

	private var entries: [PlaylistEntry] {
		(playlist?.arrangedObjects as? [PlaylistEntry]) ?? []
	}

	func remoteListPlaylist() -> [[String: Any]] {
		Self.describe(entries)
	}

	func remoteListPlaylist(id playlistID: String) -> [[String: Any]]? {
		guard let target = playlist(withID: playlistID) else { return nil }
		if target == playlist?.shownPlaylist {
			return remoteListPlaylist()
		}
		return Self.describe(target.orderedEntries)
	}

	private static func describe(_ entries: [PlaylistEntry]) -> [[String: Any]] {
		entries.enumerated().map { i, entry in
			var info: [String: Any] = [
				"index": i,
				"queued": entry.queued,
				"current": entry.current,
			]
			info.merge(metadata(of: entry)) { current, _ in current }
			return info
		}
	}

	func remoteListPlaylists() -> [[String: Any]] {
		guard let playlist else { return [] }
		let shown = playlist.shownPlaylist
		let playing = playlist.playingPlaylist
		return playlist.playlists.compactMap { item in
			guard let uuid = item.uuid else { return nil }
			return [
				"id": uuid.uuidString,
				"name": item.name ?? "",
				"count": item.orderedEntries.count,
				"shown": item == shown,
				"playing": item == playing,
			]
		}
	}

	func remoteShowPlaylist(id playlistID: String) -> Bool {
		guard let target = playlist(withID: playlistID) else { return false }
		playlist?.show(target)
		return true
	}

	func remoteShownPlaylistID() -> String? {
		playlist?.shownPlaylist?.uuid?.uuidString
	}

	func remotePlayingPlaylistID() -> String? {
		playlist?.playingPlaylist?.uuid?.uuidString
	}

	private func playlist(withID playlistID: String) -> Playlist? {
		guard let uuid = UUID(uuidString: playlistID) else { return nil }
		return playlist?.playlists.first { $0.uuid == uuid }
	}

	func remoteSetRating(_ rating: Int, forEntryAt index: Int) -> Bool {
		guard index >= 0, index < entries.count else { return false }
		setRating(rating, of: entries[index])
		return true
	}

	func remoteAdd(toPlaylist urls: [String]) -> Int {
		guard let playlist else { return 0 }

		let parsed = urls.compactMap { string -> URL? in
			if string.contains("://") {
				return URL(string: string)
			}
			return URL(fileURLWithPath: string)
		}
		guard !parsed.isEmpty else { return 0 }

		// PlaylistLoader blocks on its metadata operations, and those report
		// progress back to the main thread with dispatch_sync; loading from
		// the main actor would deadlock. Use the same background path as the
		// app's own open handlers (see AppController's addURLsInBackground
		// call sites).
		let loadEntryData: [String: Any] = [
			"entries": parsed,
			"sort": false,
			"origin": URLOrigin.external.rawValue,
		]
		playlist.performSelector(inBackground: #selector(PlaylistController.addURLs(inBackground:)), with: loadEntryData)
		return parsed.count
	}

	func remoteRemoveFromPlaylist(at index: Int) -> Bool {
		playlist?.removeEntry(at: index) ?? false
	}

	func remotePlayPlaylistEntry(at index: Int) -> Bool {
		guard index >= 0, index < entries.count else { return false }
		playback?.playEntry(at: index)
		return true
	}

	func remoteToggleQueue(at index: Int) -> NSNumber? {
		guard index >= 0, index < entries.count else { return nil }
		let entry = entries[index]
		guard let playlist, playlist.toggleQueueForEntry(at: index) else { return nil }
		return NSNumber(value: entry.queued)
	}
}
