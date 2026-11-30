//
//  HLSPlaylistParser.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//
//  RFC 8216 compliant m3u8 parser. Handles attribute lists with quoted
//  strings (so CODECS="mp4a.40.2,avc1.42E01E" parses correctly), forward-
//  applied EXT-X-KEY / EXT-X-MAP, EXT-X-DISCONTINUITY-SEQUENCE, and the
//  usual VOD / live distinction.
//

import CogAudio
import Foundation

let HLSParserErrorDomain = "HLSParserErrorDomain"

enum HLSParserErrorCode: Int {
	case readFailed = 1
	case encoding = 2
	case missingHeader = 3
	case empty = 4
}

private func parserError(_ code: HLSParserErrorCode, _ message: String) -> NSError {
	return NSError(domain: HLSParserErrorDomain, code: code.rawValue,
	               userInfo: [NSLocalizedDescriptionKey: message])
}

class HLSPlaylistParser {
	// Reads the entire source and parses it as an m3u8 playlist. The base URL
	// for resolving relative URIs is taken from source.url().
	static func parsePlaylist(from source: CogSource) throws -> HLSPlaylist {
		let str = try readPlaylistString(source)
		return try parsePlaylistString(str, baseURL: source.url())
	}

	// Parses an m3u8 playlist already in memory. baseURL is used to resolve
	// relative segment / variant URIs.
	static func parsePlaylistString(_ playlistString: String, baseURL: URL) throws -> HLSPlaylist {
		let playlist = HLSPlaylist()
		playlist.url = baseURL

		var segments: [HLSSegment] = []
		var variants: [HLSVariant] = []

		var pendingSegment: HLSSegment?        // EXTINF -> URI
		var pendingVariant: HLSVariant?        // EXT-X-STREAM-INF -> URI

		// Forward-applied state: tags before #EXTINF apply to the next segment
		// AND all subsequent segments until another tag of the same kind
		// supersedes them.
		var currentMapURL: URL?
		var keyEncrypted = false
		var keyMethod: String?
		var keyURL: URL?
		var keyIV: Data?
		var pendingDiscontinuity = false

		var sawHeader = false
		var isMaster = false

		let lines = playlistString.components(separatedBy: .newlines)

		for rawLine in lines {
			let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
			if line.isEmpty { continue }

			if !sawHeader {
				if line == "#EXTM3U" {
					sawHeader = true
					continue
				} else {
					throw parserError(.missingHeader, "Missing #EXTM3U header")
				}
			}

			// URI line (no leading '#') -- terminates a pending segment or
			// variant declaration.
			if !line.hasPrefix("#") {
				guard let url = resolveURL(line, againstBaseURL: baseURL) else {
					continue
				}

				if let variant = pendingVariant {
					variant.url = url
					variants.append(variant)
					pendingVariant = nil
					isMaster = true
				} else if let segment = pendingSegment {
					segment.url = url
					segment.sequenceNumber = playlist.mediaSequence + segments.count
					segment.discontinuitySequence = playlist.discontinuitySequence
					if let currentMapURL { segment.mapSectionURL = currentMapURL }
					if keyEncrypted {
						segment.encrypted = true
						segment.encryptionMethod = keyMethod
						segment.encryptionKeyURL = keyURL
						segment.iv = keyIV
					}
					if pendingDiscontinuity {
						segment.discontinuity = true
						playlist.discontinuitySequence += 1
						pendingDiscontinuity = false
					}
					segments.append(segment)
					pendingSegment = nil
				}
				continue
			}

			// At this point we have a tag line. Find the colon that separates
			// the tag name from its value, but allow tags without a value
			// (e.g. #EXT-X-ENDLIST).
			let tag: String
			let value: String
			if let colon = line.firstIndex(of: ":") {
				tag = String(line[line.startIndex..<colon])
				value = String(line[line.index(after: colon)...])
			} else {
				tag = line
				value = ""
			}

			switch tag {
			case "#EXT-X-VERSION":
				playlist.version = (value as NSString).integerValue
			case "#EXT-X-TARGETDURATION":
				playlist.targetDuration = (value as NSString).integerValue
			case "#EXT-X-MEDIA-SEQUENCE":
				playlist.mediaSequence = (value as NSString).integerValue
			case "#EXT-X-DISCONTINUITY-SEQUENCE":
				playlist.discontinuitySequence = (value as NSString).integerValue
			case "#EXT-X-PLAYLIST-TYPE":
				let t = value.trimmingCharacters(in: .whitespaces)
				if t.caseInsensitiveCompare("VOD") == .orderedSame {
					playlist.type = .vod
					playlist.isLiveStream = false
				} else if t.caseInsensitiveCompare("EVENT") == .orderedSame {
					playlist.type = .event
					// EVENT playlists are still "live" in the sense that more
					// segments may be added; isLiveStream stays true.
				}
			case "#EXT-X-ENDLIST":
				playlist.hasEndList = true
				playlist.isLiveStream = false
			case "#EXTINF":
				// "#EXTINF:duration[,title]"
				let segment = HLSSegment()
				if let comma = value.firstIndex(of: ",") {
					segment.duration = (String(value[value.startIndex..<comma]) as NSString).doubleValue
					segment.title = String(value[value.index(after: comma)...])
				} else {
					segment.duration = (value as NSString).doubleValue
				}
				pendingSegment = segment
			case "#EXT-X-DISCONTINUITY":
				pendingDiscontinuity = true
			case "#EXT-X-KEY":
				let attrs = parseAttributeList(value)
				let method = attrs["METHOD"]
				if method == nil || method?.caseInsensitiveCompare("NONE") == .orderedSame {
					keyEncrypted = false
					keyMethod = nil
					keyURL = nil
					keyIV = nil
				} else {
					keyEncrypted = true
					keyMethod = method
					if let uri = attrs["URI"] {
						keyURL = resolveURL(uri, againstBaseURL: baseURL)
					} else {
						keyURL = nil
					}
					if let iv = attrs["IV"] {
						keyIV = dataFromHexString(iv)
					} else {
						keyIV = nil
					}
				}
			case "#EXT-X-MAP":
				let attrs = parseAttributeList(value)
				if let uri = attrs["URI"] {
					currentMapURL = resolveURL(uri, againstBaseURL: baseURL)
				} else {
					currentMapURL = nil
				}
			case "#EXT-X-STREAM-INF":
				let variant = HLSVariant()
				variant.playlistURL = baseURL
				let attrs = parseAttributeList(value)
				variant.bandwidth = (attrs["BANDWIDTH"] as NSString?)?.integerValue ?? 0
				variant.averageBandwidth = (attrs["AVERAGE-BANDWIDTH"] as NSString?)?.integerValue ?? 0
				variant.codecs = attrs["CODECS"]
				variant.resolution = attrs["RESOLUTION"]
				pendingVariant = variant
			case "#EXT-X-MEDIA", "#EXT-X-I-FRAME-STREAM-INF", "#EXT-X-INDEPENDENT-SEGMENTS",
			     "#EXT-X-START", "#EXT-X-PROGRAM-DATE-TIME", "#EXT-X-BYTERANGE",
			     "#EXT-X-ALLOW-CACHE", "#EXT-X-GAP", "#EXT-X-BITRATE":
				// Parsed but not used yet. Recognized so the parser doesn't
				// log "unknown tag" noise.
				break
			default:
				// Unrecognized #EXT tags and plain '#' comments are ignored.
				break
			}
		}

		if !sawHeader {
			throw parserError(.missingHeader, "Missing #EXTM3U header")
		}

		if segments.isEmpty && variants.isEmpty {
			throw parserError(.empty, "Playlist contains no segments or variants")
		}

		playlist.isMasterPlaylist = isMaster
		playlist.segments = segments
		playlist.variants = variants

		return playlist
	}

	// MARK: - Helpers

	// Read the full contents of a CogSource into memory, then decode as UTF-8.
	// HLS playlists are required to be UTF-8 (RFC 8216 §4).
	private static func readPlaylistString(_ source: CogSource) throws -> String {
		var data = Data()
		let chunk = 4096
		var buffer = [UInt8](repeating: 0, count: chunk)
		while true {
			let bytesRead = source.read(&buffer, amount: chunk)
			if bytesRead <= 0 { break }
			data.append(contentsOf: buffer.prefix(bytesRead))
		}

		if data.isEmpty {
			throw parserError(.readFailed, "Failed to read playlist")
		}

		// Strip a leading UTF-8 BOM if the publisher accidentally added one.
		var offset = 0
		if data.count >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
			offset = 3
		}
		let payload = data.subdata(in: offset..<data.count)

		if let str = String(data: payload, encoding: .utf8) {
			return str
		}
		// Fallback: try ISO Latin-1 so we at least don't fail outright.
		if let str = String(data: payload, encoding: .isoLatin1) {
			return str
		}

		throw parserError(.encoding, "Failed to decode playlist text")
	}

	// Parse an attribute-list per RFC 8216 §4.2. Splits at top-level commas
	// (not inside double quotes), and strips quotes from quoted values.
	// Returns the dict keyed by the attribute name as written (uppercase in
	// practice).
	private static func parseAttributeList(_ attrs: String) -> [String: String] {
		var out: [String: String] = [:]
		let ns = attrs as NSString
		let len = ns.length
		var i = 0

		while i < len {
			// Skip leading whitespace before the key.
			while i < len {
				let c = ns.character(at: i)
				if c == 0x20 || c == 0x09 {
					i += 1
				} else {
					break
				}
			}
			if i >= len { break }

			// Read key up to '=' or ','.
			let keyStart = i
			while i < len {
				let c = ns.character(at: i)
				if c == 0x3D || c == 0x2C { break }
				i += 1
			}
			let key = ns.substring(with: NSRange(location: keyStart, length: i - keyStart))
				.trimmingCharacters(in: .whitespaces)

			var value = ""
			if i < len && ns.character(at: i) == 0x3D {
				i += 1 // skip '='
				if i < len && ns.character(at: i) == 0x22 {
					// Quoted string. Read up to the closing quote, no escape
					// sequence per RFC 8216 (the value cannot contain ").
					i += 1
					let valStart = i
					while i < len && ns.character(at: i) != 0x22 {
						i += 1
					}
					value = ns.substring(with: NSRange(location: valStart, length: i - valStart))
					if i < len { i += 1 } // skip closing quote
				} else {
					// Unquoted: read up to ','.
					let valStart = i
					while i < len && ns.character(at: i) != 0x2C {
						i += 1
					}
					value = ns.substring(with: NSRange(location: valStart, length: i - valStart))
						.trimmingCharacters(in: .whitespaces)
				}
			}

			if !key.isEmpty {
				out[key] = value
			}

			// Skip a trailing comma so the next iteration starts on the next
			// attribute.
			if i < len && ns.character(at: i) == 0x2C { i += 1 }
		}

		return out
	}

	// HLS hex literals look like 0xABCDEF... -- decode into bytes.
	private static func dataFromHexString(_ hex: String) -> Data? {
		var s = hex
		if s.hasPrefix("0x") || s.hasPrefix("0X") {
			s = String(s.dropFirst(2))
		}
		if s.count % 2 == 1 {
			s = "0" + s
		}

		var data = Data()
		let ns = s as NSString
		var i = 0
		while i + 2 <= ns.length {
			let byteStr = ns.substring(with: NSRange(location: i, length: 2))
			var byteVal: UInt32 = 0
			if !Scanner(string: byteStr).scanHexInt32(&byteVal) {
				return nil
			}
			data.append(UInt8(byteVal & 0xFF))
			i += 2
		}
		return data
	}

	private static func resolveURL(_ uri: String, againstBaseURL baseURL: URL) -> URL? {
		let trimmed = uri.trimmingCharacters(in: .whitespaces)
		if trimmed.isEmpty { return nil }

		if let url = URL(string: trimmed, relativeTo: baseURL) {
			return url.absoluteURL
		}
		// Fallback: percent-encode, in case the URI has spaces or other
		// characters that URL refuses to parse.
		if let escaped = trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
		   let url = URL(string: escaped, relativeTo: baseURL) {
			return url.absoluteURL
		}
		return nil
	}
}
