//
//  RemoteControlHTTPRouter.swift
//  CogRemoteControl
//
//  The HTTP API's routes: method and path template to an operation, and the
//  JSON in and out. openapi.yaml documents the same routes; Debug builds
//  check at server start that the two agree.
//

import Foundation
import NIOHTTP1

/// One response, built on the main actor and written on the event loop.
@available(macOS 13.0, *)
struct RemoteControlHTTPResponse: Sendable {
	var status: HTTPResponseStatus
	var headers: [(String, String)] = []
	var body: Data = .init()

	static func json(_ object: Any, status: HTTPResponseStatus = .ok) -> RemoteControlHTTPResponse {
		let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
		return .init(status: status, headers: [("Content-Type", "application/json; charset=utf-8")], body: data)
	}

	static func error(_ status: HTTPResponseStatus, _ message: String) -> RemoteControlHTTPResponse {
		.json(["error": message], status: status)
	}
}

@available(macOS 13.0, *)
enum RemoteControlHTTPRoute: Sendable {
	/// An operation, with the status a success gets when it returns JSON.
	case operation(RemoteControlOperation, success: HTTPResponseStatus = .ok)
	/// The Server-Sent Events stream.
	case events
	/// Documentation: the OpenAPI document and its Scalar reference. Needs
	/// no token.
	case documentation(RemoteControlDocumentation.Resource)
}

@available(macOS 13.0, *)
enum RemoteControlHTTPRouter {
	/// Every route, in the order openapi.yaml lists them. Path templates
	/// name their parameters in braces, as OpenAPI does.
	static let routes: [(method: HTTPMethod, path: String, route: RemoteControlHTTPRoute)] = [
		(.GET, "/v1/status", .operation(.getStatus)),
		(.GET, "/v1/now-playing", .operation(.nowPlaying)),
		(.GET, "/v1/now-playing/artwork", .operation(.getArtwork)),
		(.GET, "/v1/now-playing/info", .operation(.getTrackInfo)),
		(.PUT, "/v1/now-playing/rating", .operation(.setRating)),
		(.GET, "/v1/signal", .operation(.getSignalPath)),
		(.POST, "/v1/play", .operation(.play)),
		(.POST, "/v1/pause", .operation(.pause)),
		(.POST, "/v1/resume", .operation(.resume)),
		(.POST, "/v1/stop", .operation(.stop)),
		(.POST, "/v1/next", .operation(.next)),
		(.POST, "/v1/previous", .operation(.previous)),
		(.GET, "/v1/volume", .operation(.getVolume)),
		(.PUT, "/v1/volume", .operation(.setVolume)),
		(.GET, "/v1/position", .operation(.getPosition)),
		(.PUT, "/v1/position", .operation(.seek)),
		(.GET, "/v1/shuffle", .operation(.getShuffle)),
		(.PUT, "/v1/shuffle", .operation(.setShuffle)),
		(.GET, "/v1/repeat", .operation(.getRepeat)),
		(.PUT, "/v1/repeat", .operation(.setRepeat)),
		(.GET, "/v1/playlists", .operation(.listPlaylists)),
		(.GET, "/v1/playlists/{id}/entries", .operation(.listPlaylist)),
		(.POST, "/v1/playlists/{id}/show", .operation(.showPlaylist)),
		(.GET, "/v1/playlist", .operation(.listPlaylist)),
		(.POST, "/v1/playlist/entries", .operation(.addToPlaylist, success: .accepted)),
		(.DELETE, "/v1/playlist/entries/{index}", .operation(.removeFromPlaylist)),
		(.POST, "/v1/playlist/entries/{index}/play", .operation(.playPlaylistEntry)),
		(.POST, "/v1/playlist/entries/{index}/queue", .operation(.toggleQueue)),
		(.PUT, "/v1/playlist/entries/{index}/rating", .operation(.setRating)),
		(.GET, "/v1/playlist/entries/{index}/info", .operation(.getTrackInfo)),
		(.GET, "/v1/events", .events),
		(.GET, "/v1/openapi.yaml", .documentation(.openAPI)),
		(.GET, "/v1/docs", .documentation(.page)),
		(.GET, "/v1/docs/api-docs.js", .documentation(.pageScript)),
		(.GET, "/v1/docs/scalar.js", .documentation(.scalar)),
	]

	enum Match {
		case found(RemoteControlHTTPRoute, parameters: [String: String])
		case methodNotAllowed(allowed: [HTTPMethod])
		case notFound
	}

	static func match(method: HTTPMethod, path: String) -> Match {
		let segments = split(path)
		var allowed: [HTTPMethod] = []
		for candidate in routes {
			guard let parameters = bind(template: split(candidate.path), to: segments) else { continue }
			if candidate.method == method || (method == .HEAD && candidate.method == .GET) {
				return .found(candidate.route, parameters: parameters)
			}
			allowed.append(candidate.method)
		}
		return allowed.isEmpty ? .notFound : .methodNotAllowed(allowed: allowed)
	}

	private static func split(_ path: String) -> [Substring] {
		path.split(separator: "/", omittingEmptySubsequences: true)
	}

	private static func bind(template: [Substring], to segments: [Substring]) -> [String: String]? {
		guard template.count == segments.count else { return nil }
		var parameters: [String: String] = [:]
		for (expected, actual) in zip(template, segments) {
			if expected.hasPrefix("{"), expected.hasSuffix("}") {
				let name = String(expected.dropFirst().dropLast())
				parameters[name] = String(actual).removingPercentEncoding ?? String(actual)
			} else if expected != actual {
				return nil
			}
		}
		return parameters
	}

	// MARK: - Operations

	/// Runs an operation route. `body` has already been checked to be a JSON
	/// object, or is empty.
	@MainActor static func perform(
		_ operation: RemoteControlOperation,
		success: HTTPResponseStatus,
		parameters: [String: String],
		query: [String: String],
		body: [String: Any],
		target: any CogRemoteControlTarget
	) -> RemoteControlHTTPResponse {
		var values: [String: Any] = body
		for (key, value) in query where values[key] == nil {
			values[key] = value
		}
		// Path parameters win: they name what the request is about.
		for (key, value) in parameters {
			values[key] = value
		}
		// /v1/playlists/{id}/entries lists that playlist.
		if operation == .listPlaylist, let id = parameters["id"] {
			values["playlist"] = id
		}

		do {
			let result = try RemoteControlOperations.perform(operation, arguments: HTTPArguments(values: values), target: target)
			if let data = result.data {
				return .init(status: .ok, headers: [("Content-Type", data.mimeType), ("Cache-Control", "no-cache")], body: data.bytes)
			}
			guard let json = result.json else {
				return .init(status: .noContent)
			}
			return .json(json, status: success)
		} catch let error as RemoteControlError {
			switch error {
			case let .invalidParams(message):
				return .error(.badRequest, message)
			case let .notFound(message):
				return .error(.notFound, message)
			case let .conflict(message):
				return .error(.conflict, message)
			case let .unknownOperation(message):
				return .error(.notFound, message)
			}
		} catch {
			return .error(.internalServerError, error.localizedDescription)
		}
	}
}

/// Request values (path, query and JSON body) as `RemoteControlArguments`.
/// Path and query values are strings, so numbers are also read from strings.
@available(macOS 13.0, *)
struct HTTPArguments: RemoteControlArguments {
	let values: [String: Any]

	private static func isBool(_ number: NSNumber) -> Bool {
		CFGetTypeID(number) == CFBooleanGetTypeID()
	}

	func number(_ key: String) -> Double? {
		switch values[key] {
		case let number as NSNumber where !Self.isBool(number):
			return number.doubleValue
		case let string as String:
			return Double(string).flatMap { $0.isFinite ? $0 : nil }
		default:
			return nil
		}
	}

	func integer(_ key: String) -> Int? {
		switch values[key] {
		case let number as NSNumber where !Self.isBool(number):
			let value = number.doubleValue
			guard value.rounded() == value, abs(value) < 1e15 else { return nil }
			return Int(value)
		case let string as String:
			return Int(string)
		default:
			return nil
		}
	}

	func string(_ key: String) -> String? {
		values[key] as? String
	}

	func boolean(_ key: String) -> Bool? {
		switch values[key] {
		case let number as NSNumber where Self.isBool(number):
			return number.boolValue
		case let string as String:
			switch string.lowercased() {
			case "true", "1", "yes", "": return true
			case "false", "0", "no": return false
			default: return nil
			}
		default:
			return nil
		}
	}

	func strings(_ key: String) -> [String]? {
		guard let array = values[key] as? [Any] else { return nil }
		let strings = array.compactMap { $0 as? String }
		return strings.count == array.count ? strings : nil
	}

	func has(_ key: String) -> Bool {
		values[key] != nil
	}
}
