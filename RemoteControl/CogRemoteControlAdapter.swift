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

// MARK: - Inspectors

@available(macOS 13.0, *)
extension CogRemoteControlAdapter {
	func remoteInfo(forEntryAt index: NSNumber?) -> [String: Any]? {
		let entry: PlaylistEntry?
		if let index = index?.intValue {
			let entries = (playlist?.arrangedObjects as? [PlaylistEntry]) ?? []
			entry = entries.indices.contains(index) ? entries[index] : nil
		} else if let playback, playback.playbackStatus == .playing || playback.playbackStatus == .paused {
			entry = playlist?.currentEntry
		} else {
			entry = nil
		}
		return entry.map(Self.info(of:))
	}

	/// The Info Inspector's fields, typed rather than formatted. Read through
	/// KVC like the inspector, as some live in Objective-C categories.
	private static func info(of entry: PlaylistEntry) -> [String: Any] {
		var info: [String: Any] = [:]
		func string(_ key: String) -> String? {
			(entry.value(forKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
		}
		func number(_ key: String) -> NSNumber? {
			entry.value(forKey: key) as? NSNumber
		}
		func positive(_ key: String) -> NSNumber? {
			number(key).flatMap { $0.doubleValue > 0 ? $0 : nil }
		}
		info["title"] = string("title")
		info["artist"] = string("artist")
		info["album_artist"] = string("albumartist")
		info["album"] = string("album")
		info["composer"] = string("composer")
		info["genre"] = string("genre")
		info["date"] = string("date")
		info["year"] = positive("year")
		info["track"] = positive("track")
		info["disc"] = positive("disc")
		info["comment"] = string("comment")
		info["length"] = number("length")?.doubleValue
		info["url"] = (entry.value(forKey: "url") as? URL)?.absoluteString
		info["filename"] = string("filename")
		info["sample_rate"] = positive("sampleRate")?.doubleValue
		info["channels"] = positive("channels")
		info["bitrate"] = positive("bitrate")
		info["bits_per_sample"] = positive("bitsPerSample")
		info["codec"] = string("codec")
		info["encoding"] = string("encoding")
		info["cuesheet"] = (string("cuesheet") != nil)

		var replayGain: [String: Any] = [:]
		for (name, key) in [("track_gain", "replayGainTrackGain"), ("track_peak", "replayGainTrackPeak"),
		                    ("album_gain", "replayGainAlbumGain"), ("album_peak", "replayGainAlbumPeak")] {
			if let value = number(key), value.doubleValue != 0 {
				replayGain[name] = value.doubleValue
			}
		}
		replayGain["applied"] = Self.appliedGain(of: entry)
		info["replaygain"] = replayGain

		let iso = ISO8601DateFormatter()
		if let playCount = entry.playCountItem {
			info["play_count"] = Int(playCount.count)
			info["first_seen"] = playCount.firstSeen.map(iso.string(from:))
			info["last_played"] = playCount.lastPlayed.map(iso.string(from:))
		} else {
			info["play_count"] = 0
		}
		info["rating"] = Int(entry.rating.rounded())

		var tags: [String: [String]] = [:]
		for (key, value) in entry.metadataBlob as? [String: Any] ?? [:] {
			let values = (value as? [Any])?.map { "\($0)" } ?? ["\(value)"]
			tags[PlaylistEntry.metaTag(forKey: key)] = values
		}
		info["tags"] = tags
		return info
	}

	/// Which gain Cog applies, as the Info Inspector's ReplayGain row tells
	/// it (PlaylistEntry.gainCorrection), but as a code rather than words.
	private static func appliedGain(of entry: PlaylistEntry) -> String {
		if entry.replayGainAlbumGain != 0 {
			return entry.replayGainAlbumPeak != 0 ? "album_gain_peak" : "album_gain"
		}
		if entry.replayGainTrackGain != 0 {
			return entry.replayGainTrackPeak != 0 ? "track_gain_peak" : "track_gain"
		}
		if let soundcheck = entry.soundcheck, !soundcheck.isEmpty {
			return "soundcheck"
		}
		if entry.volume != 0, entry.volume != 1 {
			return "volume_scale"
		}
		return "none"
	}

	func remoteSignalPath() -> [String: Any]? {
		// Built again rather than taken from the model, whose chain is in the
		// interface's language: the API's is in English whatever that is.
		guard let status = SignalStatusModel.shared.status,
		      let chain = SignalText.$isEnglish.withValue(true, operation: { SignalChain(status: status) })
		else { return nil }
		let verdict: String
		switch chain.verdict {
		case .bitPerfect: verdict = "bit_perfect"
		case .modified: verdict = "modified"
		case .unknown: verdict = "unknown"
		}
		let stages: [[String: Any]] = chain.stages.map { stage in
			var item: [String: Any] = ["id": stage.id, "name": stage.name]
			switch stage.state {
			case .passes: item["state"] = "passes"
			case .modifies: item["state"] = "modifies"
			case .bypassed: item["state"] = "bypassed"
			}
			item["detail"] = stage.detail
			item["format"] = stage.format
			return item
		}
		var raw: [String: Any] = [:]
		for (key, value) in status {
			raw["\(key)"] = Self.jsonValue(value)
		}
		return [
			"verdict": verdict,
			"summary": chain.summary,
			"description": chain.toolTip,
			"stages": stages,
			"status": raw,
		]
	}

	/// The engine's status values as JSON: audio formats (boxed
	/// AudioStreamBasicDescriptions) become dictionaries.
	private static func jsonValue(_ value: Any) -> Any {
		switch value {
		case let number as NSNumber:
			return number
		case let string as String:
			return string
		case let array as [Any]:
			return array.map(jsonValue)
		case let dictionary as [AnyHashable: Any]:
			var result: [String: Any] = [:]
			for (key, item) in dictionary {
				result["\(key)"] = jsonValue(item)
			}
			return result
		case let boxed as NSValue:
			guard let format = SignalFormatting.format(from: boxed) else { return "\(boxed)" }
			let flags = format.mFormatFlags
			let id = format.mFormatID.bigEndian
			let fourCC = withUnsafeBytes(of: id) { String(decoding: $0, as: UTF8.self) }
			return [
				"sample_rate": format.mSampleRate,
				"format_id": fourCC,
				"format_flags": Int(flags),
				"float": flags & kAudioFormatFlagIsFloat != 0,
				"big_endian": flags & kAudioFormatFlagIsBigEndian != 0,
				"non_interleaved": flags & kAudioFormatFlagIsNonInterleaved != 0,
				"bytes_per_packet": Int(format.mBytesPerPacket),
				"frames_per_packet": Int(format.mFramesPerPacket),
				"bytes_per_frame": Int(format.mBytesPerFrame),
				"channels": Int(format.mChannelsPerFrame),
				"bits_per_channel": Int(format.mBitsPerChannel),
				"description": SignalText.$isEnglish.withValue(true) { SignalFormatting.sampleFormatName(format, isDoP: false) },
			] as [String: Any]
		default:
			return "\(value)"
		}
	}
}
