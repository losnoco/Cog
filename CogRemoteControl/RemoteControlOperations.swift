//
//  RemoteControlOperations.swift
//  CogRemoteControl
//
//  The remote-control operations, independent of the transport that asks
//  for them: the MCP tools and the HTTP API both validate arguments and
//  shape results here, so the two stay in step.
//

import Foundation

/// A failed operation. Each transport maps the cases to its own errors
/// (MCP: invalid params or an error result; HTTP: 400, 404 or 409).
@available(macOS 13.0, *)
enum RemoteControlError: Error {
	/// The arguments are missing or out of range.
	case invalidParams(String)
	/// The thing named doesn't exist (a playlist index or ID, artwork).
	case notFound(String)
	/// The request is valid but not now (nothing playing, not seekable).
	case conflict(String)
	/// No such operation.
	case unknownOperation(String)

	var message: String {
		switch self {
		case let .invalidParams(message), let .notFound(message), let .conflict(message), let .unknownOperation(message):
			return message
		}
	}
}

/// Arguments of one operation, however the transport received them.
@available(macOS 13.0, *)
protocol RemoteControlArguments {
	func number(_ key: String) -> Double?
	func integer(_ key: String) -> Int?
	func string(_ key: String) -> String?
	func boolean(_ key: String) -> Bool?
	/// nil when missing, or when any element isn't a string.
	func strings(_ key: String) -> [String]?
	func has(_ key: String) -> Bool
}

/// What an operation returns: a short sentence for MCP clients and a JSON
/// object for the HTTP API. A nil `json` is an HTTP 204.
@available(macOS 13.0, *)
struct RemoteControlResult {
	var text: String?
	var json: [String: Any]?
	/// Binary payloads (artwork), with their MIME type.
	var data: (bytes: Data, mimeType: String)?

	static func message(_ text: String, json: [String: Any]? = nil) -> RemoteControlResult {
		.init(text: text, json: json)
	}

	static func object(_ json: [String: Any]) -> RemoteControlResult {
		.init(text: nil, json: json)
	}
}

@available(macOS 13.0, *)
enum RemoteControlOperation: String, CaseIterable {
	case play
	case pause
	case resume
	case stop
	case next
	case previous
	case nowPlaying = "now_playing"
	case getVolume = "get_volume"
	case setVolume = "set_volume"
	case getPosition = "get_position"
	case seek
	case getShuffle = "get_shuffle"
	case setShuffle = "set_shuffle"
	case getRepeat = "get_repeat"
	case setRepeat = "set_repeat"
	case listPlaylist = "list_playlist"
	case addToPlaylist = "add_to_playlist"
	case removeFromPlaylist = "remove_from_playlist"
	case playPlaylistEntry = "play_playlist_entry"
	case toggleQueue = "toggle_queue"
	case getStatus = "get_status"
	case getArtwork = "get_artwork"
	case setRating = "set_rating"
	case listPlaylists = "list_playlists"
	case showPlaylist = "show_playlist"
	case getTrackInfo = "get_track_info"
	case getSignalPath = "get_signal_path"
}

@available(macOS 13.0, *)
@MainActor enum RemoteControlOperations {
	/// Page-size bounds for list_playlist: large playlists (thousands of
	/// entries) must never exceed MCP clients' tool-result size caps (1 MB in
	/// Claude's case), so a full page stays in the tens of kilobytes.
	nonisolated static let listDefaultLimit = 200
	nonisolated static let listMaxLimit = 1000

	nonisolated static let shuffleModes = ["off", "albums", "all"]
	nonisolated static let repeatModes = ["none", "one", "album", "all"]

	static func perform(_ operation: RemoteControlOperation, arguments: some RemoteControlArguments, target: any CogRemoteControlTarget) throws -> RemoteControlResult {
		switch operation {
		case .play:
			target.remotePlay()
			return .message("Playback started.")
		case .pause:
			target.remotePause()
			return .message("Toggled pause.")
		case .resume:
			target.remoteResume()
			return .message("Playback resumed.")
		case .stop:
			target.remoteStop()
			return .message("Playback stopped.")
		case .next:
			target.remoteNext()
			return .message("Skipped to next track.")
		case .previous:
			target.remotePrevious()
			return .message("Went back to previous track.")

		case .nowPlaying:
			return .object(nowPlaying(target))

		case .getVolume:
			let volume = target.remoteVolume()
			return .message("Volume: \(format(volume))%", json: ["volume": volume])
		case .setVolume:
			guard let volume = arguments.number("volume") else {
				throw RemoteControlError.invalidParams("volume (number, 0-100) is required")
			}
			let clamped = min(max(volume, 0.0), 100.0)
			target.remoteSetVolume(clamped)
			return .message("Volume set to \(format(clamped))%", json: ["volume": clamped])

		case .getPosition:
			guard let position = target.remotePosition() else {
				throw RemoteControlError.conflict("No track is playing.")
			}
			return .message("Position: \(format(position.doubleValue)) seconds", json: ["position": position.doubleValue])
		case .seek:
			guard target.remotePosition() != nil else {
				throw RemoteControlError.conflict("No track is playing.")
			}
			guard target.remoteIsSeekable() else {
				throw RemoteControlError.conflict("The current track is not seekable.")
			}
			guard let position = arguments.number("position"), position >= 0 else {
				throw RemoteControlError.invalidParams("position (number of seconds, >= 0) is required")
			}
			target.remoteSeek(to: position)
			return .message("Seeked to \(format(position)) seconds.", json: ["position": position])

		case .getShuffle:
			let mode = target.remoteShuffleMode()
			return .message("Shuffle mode: \(mode)", json: ["mode": mode])
		case .setShuffle:
			guard let mode = arguments.string("mode"), shuffleModes.contains(mode) else {
				throw RemoteControlError.invalidParams("mode must be one of: \(shuffleModes.joined(separator: ", "))")
			}
			target.remoteSetShuffleMode(mode)
			return .message("Shuffle mode set to \(mode).", json: ["mode": mode])

		case .getRepeat:
			let mode = target.remoteRepeatMode()
			return .message("Repeat mode: \(mode)", json: ["mode": mode])
		case .setRepeat:
			guard let mode = arguments.string("mode"), repeatModes.contains(mode) else {
				throw RemoteControlError.invalidParams("mode must be one of: \(repeatModes.joined(separator: ", "))")
			}
			target.remoteSetRepeatMode(mode)
			return .message("Repeat mode set to \(mode).", json: ["mode": mode])

		case .listPlaylist:
			return try .object(listPlaylist(arguments: arguments, target: target))

		case .addToPlaylist:
			guard let urls = arguments.strings("urls"), !urls.isEmpty else {
				throw RemoteControlError.invalidParams("urls must be a non-empty array of strings")
			}
			let count = target.remoteAdd(toPlaylist: urls)
			return .message("Queued \(count) entr\(count == 1 ? "y" : "ies") for adding to the playlist.", json: ["added": count])

		case .removeFromPlaylist:
			let index = try requireIndex(arguments)
			guard target.remoteRemoveFromPlaylist(at: index) else {
				throw RemoteControlError.notFound("No playlist entry at index \(index).")
			}
			return .message("Removed playlist entry \(index).")

		case .playPlaylistEntry:
			let index = try requireIndex(arguments)
			guard target.remotePlayPlaylistEntry(at: index) else {
				throw RemoteControlError.notFound("No playlist entry at index \(index).")
			}
			return .message("Playing playlist entry \(index).")

		case .toggleQueue:
			let index = try requireIndex(arguments)
			guard let queued = target.remoteToggleQueue(at: index) else {
				throw RemoteControlError.notFound("No playlist entry at index \(index).")
			}
			return .message("Playlist entry \(index) is \(queued.boolValue ? "now" : "no longer") queued.", json: ["index": index, "queued": queued.boolValue])

		case .getStatus:
			return .object(status(target))

		case .getArtwork:
			guard let artwork = target.remoteArtwork(),
			      let data = artwork["data"] as? Data,
			      let mimeType = artwork["mimeType"] as? String
			else {
				throw RemoteControlError.notFound(target.remoteNowPlaying() == nil ? "No track is playing." : "The current track has no artwork.")
			}
			return .init(text: nil, json: nil, data: (data, mimeType))

		case .setRating:
			guard let rating = arguments.integer("rating"), (0 ... 5).contains(rating) else {
				throw RemoteControlError.invalidParams("rating (integer, 0-5; 0 removes it) is required")
			}
			if arguments.has("index") {
				let index = try requireIndex(arguments)
				guard target.remoteSetRating(rating, forEntryAt: index) else {
					throw RemoteControlError.notFound("No playlist entry at index \(index).")
				}
				return .message("Rated playlist entry \(index) \(rating).", json: ["index": index, "rating": rating])
			}
			guard target.remoteSetCurrentRating(rating) else {
				throw RemoteControlError.conflict("No track is playing.")
			}
			return .message("Rated the current track \(rating).", json: ["rating": rating])

		case .listPlaylists:
			return .object(["playlists": target.remoteListPlaylists()])

		case .getTrackInfo:
			var index: NSNumber?
			if arguments.has("index") {
				index = try NSNumber(value: requireIndex(arguments))
			}
			guard var info = target.remoteInfo(forEntryAt: index) else {
				if let index {
					throw RemoteControlError.notFound("No playlist entry at index \(index).")
				}
				throw RemoteControlError.conflict("No track is playing.")
			}
			if arguments.has("raw_tags") {
				guard let rawTags = arguments.boolean("raw_tags") else {
					throw RemoteControlError.invalidParams("raw_tags must be a boolean")
				}
				if !rawTags { info.removeValue(forKey: "tags") }
			} else {
				info.removeValue(forKey: "tags")
			}
			return .object(info)

		case .getSignalPath:
			guard let signal = target.remoteSignalPath() else {
				throw RemoteControlError.conflict("Nothing is playing.")
			}
			return .object(signal)

		case .showPlaylist:
			guard let id = arguments.string("id"), !id.isEmpty else {
				throw RemoteControlError.invalidParams("id (playlist ID) is required")
			}
			guard target.remoteShowPlaylist(id: id) else {
				throw RemoteControlError.notFound("No playlist with ID \(id).")
			}
			return .message("Showing playlist \(id).")
		}
	}

	/// Everything a remote shows at once; also what the event stream diffs.
	static func status(_ target: any CogRemoteControlTarget) -> [String: Any] {
		var status: [String: Any] = [
			"now_playing": nowPlaying(target),
			"volume": target.remoteVolume(),
			"shuffle": target.remoteShuffleMode(),
			"repeat": target.remoteRepeatMode(),
		]
		status["shown_playlist"] = target.remoteShownPlaylistID()
		status["playing_playlist"] = target.remotePlayingPlaylistID()
		return status
	}

	// MARK: - Helpers

	static func nowPlaying(_ target: any CogRemoteControlTarget) -> [String: Any] {
		target.remoteNowPlaying() ?? ["status": "stopped"]
	}

	private static func listPlaylist(arguments: some RemoteControlArguments, target: any CogRemoteControlTarget) throws -> [String: Any] {
		let offset = arguments.integer("offset") ?? 0
		let limit = arguments.integer("limit") ?? listDefaultLimit
		guard offset >= 0, limit >= 0 else {
			throw RemoteControlError.invalidParams("offset and limit must be non-negative")
		}
		var entries: [[String: Any]]
		if let id = arguments.string("playlist"), !id.isEmpty {
			guard let listed = target.remoteListPlaylist(id: id) else {
				throw RemoteControlError.notFound("No playlist with ID \(id).")
			}
			entries = listed
		} else {
			entries = target.remoteListPlaylist()
		}
		if let query = arguments.string("query"), !query.isEmpty {
			entries = entries.filter { entry in
				["title", "artist", "album"].contains { key in
					(entry[key] as? String)?
						.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
				}
			}
		}
		let clamped = min(max(limit, 1), listMaxLimit)
		let page = Array(entries.dropFirst(offset).prefix(clamped))
		var result: [String: Any] = [
			"total": entries.count,
			"offset": offset,
			"count": page.count,
			"entries": page,
		]
		if offset + page.count < entries.count {
			result["next_offset"] = offset + page.count
		}
		return result
	}

	private static func requireIndex(_ arguments: some RemoteControlArguments) throws -> Int {
		guard let index = arguments.integer("index") else {
			throw RemoteControlError.invalidParams("index (integer) is required")
		}
		return index
	}

	static func format(_ value: Double) -> String {
		String(format: "%.1f", value)
	}
}
