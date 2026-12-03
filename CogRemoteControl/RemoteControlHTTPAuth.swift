//
//  RemoteControlHTTPAuth.swift
//  CogRemoteControl
//
//  Who may use the HTTP API. Requests from this Mac may go without the
//  token (an option); everything else needs it. Because a web page in any
//  browser on this Mac can also reach localhost, the Host and Origin checks
//  refuse what only a browser would send: a DNS-rebound host name, or a
//  cross-site Origin.
//

import Foundation
import NIOCore
import NIOHTTP1

@available(macOS 13.0, *)
struct RemoteControlHTTPConfiguration: Sendable {
	var port: Int
	/// Listen on every interface rather than loopback only.
	var allowLAN: Bool
	var token: String
	var allowTokenlessLocalhost: Bool
}

@available(macOS 13.0, *)
enum RemoteControlHTTPAuth {
	enum Verdict: Equatable {
		case allowed
		case forbidden(String)
		case unauthorized(String)
	}

	/// Checks one request. `requiresToken` is false for the OpenAPI document,
	/// which every client may read, still subject to the Host and Origin checks.
	static func check(
		head: HTTPRequestHead,
		peer: SocketAddress?,
		configuration: RemoteControlHTTPConfiguration,
		requiresToken: Bool = true
	) -> Verdict {
		guard let hostHeader = head.headers.first(name: "Host"),
		      let host = hostName(ofHostHeader: hostHeader),
		      isAllowedHost(host, configuration: configuration)
		else {
			return .forbidden("Host not allowed.")
		}

		if let origin = head.headers.first(name: "Origin") {
			// Only a browser sends Origin, and this server serves no pages, so
			// anything but this very server (another port of localhost
			// included) is another site's page.
			guard let components = URLComponents(string: origin),
			      let originHost = components.host,
			      originHost.caseInsensitiveCompare(host) == .orderedSame,
			      (components.port ?? 80) == (port(ofHostHeader: hostHeader) ?? 80)
			else {
				return .forbidden("Cross-origin requests are not allowed.")
			}
		}

		guard requiresToken else { return .allowed }

		if configuration.allowTokenlessLocalhost, isLoopback(peer) {
			return .allowed
		}

		guard let authorization = head.headers.first(name: "Authorization") else {
			return .unauthorized("A bearer token is required.")
		}
		let prefix = "Bearer "
		guard authorization.count > prefix.count,
		      authorization.prefix(prefix.count).caseInsensitiveCompare(prefix) == .orderedSame,
		      constantTimeEqual(String(authorization.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces), configuration.token)
		else {
			return .unauthorized("The bearer token is not valid.")
		}
		return .allowed
	}

	/// The host part of a Host header, without port or IPv6 brackets.
	static func hostName(ofHostHeader header: String) -> String? {
		let value = header.trimmingCharacters(in: .whitespaces)
		guard !value.isEmpty else { return nil }
		if value.hasPrefix("[") {
			guard let end = value.firstIndex(of: "]") else { return nil }
			return String(value[value.index(after: value.startIndex) ..< end])
		}
		if let colon = value.lastIndex(of: ":") {
			return String(value[..<colon])
		}
		return value
	}

	private static func port(ofHostHeader header: String) -> Int? {
		let value = header.trimmingCharacters(in: .whitespaces)
		let afterHost: Substring
		if value.hasPrefix("[") {
			guard let end = value.firstIndex(of: "]") else { return nil }
			afterHost = value[value.index(after: end)...]
		} else {
			guard let colon = value.lastIndex(of: ":") else { return nil }
			afterHost = value[colon...]
		}
		guard afterHost.hasPrefix(":") else { return nil }
		return Int(afterHost.dropFirst())
	}

	/// IP literals can't be rebound to another server, and localhost is this
	/// Mac. With LAN access, Bonjour names (`*.local`) are allowed too; they
	/// resolve only on the local network.
	private static func isAllowedHost(_ host: String, configuration: RemoteControlHTTPConfiguration) -> Bool {
		let lowered = host.lowercased()
		if lowered == "localhost" || isIPLiteral(lowered) {
			return true
		}
		if configuration.allowLAN, lowered.hasSuffix(".local") || lowered.hasSuffix(".local.") {
			return true
		}
		return false
	}

	private static func isIPLiteral(_ host: String) -> Bool {
		var v4 = in_addr()
		var v6 = in6_addr()
		// Strip an IPv6 zone ("fe80::1%en0").
		let address = host.split(separator: "%", maxSplits: 1).first.map(String.init) ?? host
		return inet_pton(AF_INET, address, &v4) == 1 || inet_pton(AF_INET6, address, &v6) == 1
	}

	static func isLoopback(_ address: SocketAddress?) -> Bool {
		guard let ip = address?.ipAddress else { return false }
		if ip == "::1" { return true }
		if ip.hasPrefix("127.") { return true }
		if ip.lowercased().hasPrefix("::ffff:127.") { return true }
		return false
	}

	private static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
		let x = Array(a.utf8)
		let y = Array(b.utf8)
		guard !y.isEmpty else { return false }
		var difference = UInt8(x.count == y.count ? 0 : 1)
		for i in 0 ..< max(x.count, y.count) {
			let left = i < x.count ? x[i] : 0
			let right = i < y.count ? y[i] : 0
			difference |= left ^ right
		}
		return difference == 0
	}
}
