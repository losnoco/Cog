//
//  RemoteControlToolHandlers.swift
//  CogRemoteControl
//
//  Created by Kevin López Brante on 2026-07-01.
//

import Foundation
import MCP

/// Builds MCP `Server` instances exposing Cog's remote-control tools,
/// dispatching every call through a `CogRemoteControlTarget`.
@available(macOS 13.0, *)
enum RemoteControlTools {
	/// The host app's version (Bundle.main is Cog.app at runtime).
	private static let hostAppVersion =
		Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
			?? Bundle.main.infoDictionary?["CFBundleVersion"] as? String
			?? "unknown"

	static func makeServer(target: any CogRemoteControlTarget) async -> Server {
		let server = Server(
			name: "Cog",
			version: hostAppVersion,
			instructions: "Controls the Cog audio player running on this Mac: playback transport, volume, seeking, shuffle/repeat, ratings, artwork, and playlist management.",
			capabilities: Server.Capabilities(tools: .init(listChanged: false))
		)

		await server.withMethodHandler(ListTools.self) { _ in
			.init(tools: allTools)
		}

		await server.withMethodHandler(CallTool.self) { params in
			try await call(name: params.name, arguments: params.arguments ?? [:], target: target)
		}

		return server
	}

	// MARK: - Tool definitions

	private static let listDefaultLimit = RemoteControlOperations.listDefaultLimit
	private static let listMaxLimit = RemoteControlOperations.listMaxLimit

	private static let emptySchema: Value = .object(["type": "object", "properties": [:]])

	private static let allTools: [Tool] = [
		Tool(name: "play", description: "Start playback (resumes if paused; otherwise starts the selected or first track).", inputSchema: emptySchema),
		Tool(name: "pause", description: "Toggle pause: pauses if playing, resumes if paused.", inputSchema: emptySchema),
		Tool(name: "resume", description: "Resume playback if paused.", inputSchema: emptySchema),
		Tool(name: "stop", description: "Stop playback.", inputSchema: emptySchema),
		Tool(name: "next", description: "Skip to the next track.", inputSchema: emptySchema),
		Tool(name: "previous", description: "Go back to the previous track.", inputSchema: emptySchema),
		Tool(name: "now_playing", description: "Get the current track and playback state as JSON (title, artist, album, position, length, status, seekable, rating, url).", inputSchema: emptySchema),
		Tool(name: "get_status", description: "Get the whole player state as JSON: now playing, volume, shuffle and repeat modes, and the IDs of the shown and playing playlists.", inputSchema: emptySchema),
		Tool(name: "get_artwork", description: "Get the current track's album artwork as an image.", inputSchema: emptySchema),
		Tool(name: "set_rating", description: "Rate a track 1-5 stars, or 0 to remove its rating: the playlist entry at index if given, otherwise the current track.", inputSchema: .object([
			"type": "object",
			"properties": [
				"rating": ["type": "integer", "minimum": 0, "maximum": 5, "description": "Stars, 1-5; 0 removes the rating."],
				"index": ["type": "integer", "description": "Zero-based index in the shown playlist. Omit to rate the current track."],
			],
			"required": ["rating"],
		])),
		Tool(name: "get_track_info", description: "Get what Cog's Info Inspector shows for a track as JSON: tags (title, artist, album artist, album, composer, genre, date, track, disc, comment) and the file's properties (length, sample rate, channels, bitrate, bits per sample, codec, encoding, cue sheet, ReplayGain), play count and rating. With raw_tags, also every tag under the name it was read by.", inputSchema: .object([
			"type": "object",
			"properties": [
				"index": ["type": "integer", "description": "Zero-based index in the shown playlist. Omit for the current track."],
				"raw_tags": ["type": "boolean", "description": "Also return every tag as read from the file, each as an array of strings (default false)."],
			],
		])),
		Tool(name: "get_signal_path", description: "Get what Cog's Signal Inspector shows as JSON: whether Cog plays the track bit perfect, each stage from decoder to output device and what it does, and the audio engine's raw output status.", inputSchema: emptySchema),
		Tool(name: "list_playlists", description: "List Cog's playlists (its tabs) as JSON: id, name, entry count, and whether each is shown or playing.", inputSchema: emptySchema),
		Tool(name: "show_playlist", description: "Show the playlist with the given ID. The index-based playlist tools act on the shown playlist.", inputSchema: .object([
			"type": "object",
			"properties": ["id": ["type": "string", "description": "Playlist ID from list_playlists."]],
			"required": ["id"],
		])),
		Tool(name: "get_volume", description: "Get the current playback volume as a percentage (0-100).", inputSchema: emptySchema),
		Tool(name: "set_volume", description: "Set the playback volume.", inputSchema: .object([
			"type": "object",
			"properties": ["volume": ["type": "number", "description": "Volume percentage, 0-100."]],
			"required": ["volume"],
		])),
		Tool(name: "get_position", description: "Get the playback position in seconds within the current track.", inputSchema: emptySchema),
		Tool(name: "seek", description: "Seek to a position in the current track. Fails if the track is not seekable.", inputSchema: .object([
			"type": "object",
			"properties": ["position": ["type": "number", "description": "Position in seconds from the start of the track."]],
			"required": ["position"],
		])),
		Tool(name: "get_shuffle", description: "Get the current shuffle mode (off, albums, or all).", inputSchema: emptySchema),
		Tool(name: "set_shuffle", description: "Set the shuffle mode.", inputSchema: .object([
			"type": "object",
			"properties": ["mode": ["type": "string", "enum": ["off", "albums", "all"], "description": "Shuffle mode."]],
			"required": ["mode"],
		])),
		Tool(name: "get_repeat", description: "Get the current repeat mode (none, one, album, or all).", inputSchema: emptySchema),
		Tool(name: "set_repeat", description: "Set the repeat mode.", inputSchema: .object([
			"type": "object",
			"properties": ["mode": ["type": "string", "enum": ["none", "one", "album", "all"], "description": "Repeat mode."]],
			"required": ["mode"],
		])),
		Tool(name: "list_playlist", description: "List playlist entries as JSON, with their index, metadata, queued flag, and whether each is the current track. Results are paginated: a response with a next_offset field has more entries, fetch the next page with offset = next_offset. Use query to find tracks by name instead of paging through a large playlist.", inputSchema: .object([
			"type": "object",
			"properties": [
				"offset": ["type": "integer", "description": "Index of the first entry to return (default 0)."],
				"limit": ["type": "integer", "description": "Maximum number of entries to return (default \(listDefaultLimit), max \(listMaxLimit))."],
				"query": ["type": "string", "description": "Only return entries whose title, artist, or album contains this text (case-insensitive)."],
				"playlist": ["type": "string", "description": "ID of the playlist to list (from list_playlists). Defaults to the shown playlist; indices of another playlist are its own order, not usable with the index-based tools until it is shown."],
			],
		])),
		Tool(name: "add_to_playlist", description: "Add tracks to the playlist by file path or URL. Note: Cog is sandboxed, so file paths must be within folders Cog has been granted access to; other paths are added but will fail to play.", inputSchema: .object([
			"type": "object",
			"properties": ["urls": ["type": "array", "items": ["type": "string"], "description": "Absolute file paths or URLs of tracks or folders to add."]],
			"required": ["urls"],
		])),
		Tool(name: "remove_from_playlist", description: "Remove the playlist entry at the given index.", inputSchema: .object([
			"type": "object",
			"properties": ["index": ["type": "integer", "description": "Zero-based playlist index."]],
			"required": ["index"],
		])),
		Tool(name: "play_playlist_entry", description: "Start playing the playlist entry at the given index.", inputSchema: .object([
			"type": "object",
			"properties": ["index": ["type": "integer", "description": "Zero-based playlist index."]],
			"required": ["index"],
		])),
		Tool(name: "toggle_queue", description: "Toggle whether the playlist entry at the given index is in the play queue.", inputSchema: .object([
			"type": "object",
			"properties": ["index": ["type": "integer", "description": "Zero-based playlist index."]],
			"required": ["index"],
		])),
	]

	// MARK: - Dispatch

	private static func call(name: String, arguments: [String: Value], target: any CogRemoteControlTarget) async throws -> CallTool.Result {
		// Run the whole dispatch on the main actor: the target's ObjC-bridged
		// results aren't Sendable, so nothing may cross isolation mid-call.
		try await MainActor.run {
			try callOnMain(name: name, arguments: arguments, target: target)
		}
	}

	@MainActor private static func callOnMain(name: String, arguments: [String: Value], target: any CogRemoteControlTarget) throws -> CallTool.Result {
		guard let operation = RemoteControlOperation(rawValue: name) else {
			throw MCPError.methodNotFound("Unknown tool: \(name)")
		}
		do {
			let result = try RemoteControlOperations.perform(operation, arguments: MCPArguments(values: arguments), target: target)
			if let message = result.text {
				return text(message)
			}
			if let data = result.data {
				return .init(content: [.image(data: data.bytes.base64EncodedString(), mimeType: data.mimeType, annotations: nil, _meta: nil)], isError: false)
			}
			return try json(result.json ?? [:])
		} catch let error as RemoteControlError {
			switch error {
			case let .invalidParams(message):
				throw MCPError.invalidParams(message)
			case let .unknownOperation(message):
				throw MCPError.methodNotFound(message)
			case let .notFound(message), let .conflict(message):
				return errorText(message)
			}
		}
	}

	// MARK: - Helpers

	private static func text(_ message: String) -> CallTool.Result {
		.init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: false)
	}

	private static func errorText(_ message: String) -> CallTool.Result {
		.init(content: [.text(text: message, annotations: nil, _meta: nil)], isError: true)
	}

	private static func json(_ object: Any) throws -> CallTool.Result {
		let data = try JSONSerialization.data(
			withJSONObject: object,
			options: [.sortedKeys, .withoutEscapingSlashes]
		)
		let string = String(data: data, encoding: .utf8) ?? "{}"
		return .init(content: [.text(text: string, annotations: nil, _meta: nil)], isError: false)
	}
}

/// MCP tool arguments as `RemoteControlArguments`.
@available(macOS 13.0, *)
private struct MCPArguments: RemoteControlArguments {
	let values: [String: Value]

	func number(_ key: String) -> Double? {
		guard let value = values[key] else { return nil }
		return value.doubleValue ?? value.intValue.map(Double.init)
	}

	func integer(_ key: String) -> Int? {
		values[key]?.intValue
	}

	func string(_ key: String) -> String? {
		values[key]?.stringValue
	}

	func boolean(_ key: String) -> Bool? {
		values[key]?.boolValue
	}

	func strings(_ key: String) -> [String]? {
		guard let array = values[key]?.arrayValue else { return nil }
		let strings = array.compactMap(\.stringValue)
		return strings.count == array.count ? strings : nil
	}

	func has(_ key: String) -> Bool {
		values[key] != nil
	}
}
