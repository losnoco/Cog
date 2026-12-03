//
//  RemoteControlWebRemote.swift
//  CogRemoteControl
//
//  Serves the web remote (CogRemoteControl/Web): / is its page, /web/<file>
//  its scripts, styles and icon. Only the files the framework's Web folder
//  holds are served, by exact name. They are not part of the API, so they
//  are neither in openapi.yaml nor in RemoteControlHTTPRouter's routes, and
//  they need no token: the page asks for one when the API does.
//

import Foundation
import NIOHTTP1

@available(macOS 13.0, *)
enum RemoteControlWebRemote {
	/// The Web folder's files by name, read once.
	private static let files: [String: URL] = {
		guard let folder = Bundle(for: RemoteControlServerBridge.self).resourceURL?.appendingPathComponent("Web", isDirectory: true),
		      let urls = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey])
		else { return [:] }
		var files: [String: URL] = [:]
		for url in urls where (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true {
			files[url.lastPathComponent] = url
		}
		return files
	}()

	private static let mimeTypes = [
		"html": "text/html; charset=utf-8",
		"js": "text/javascript; charset=utf-8",
		"css": "text/css; charset=utf-8",
		"png": "image/png",
		"svg": "image/svg+xml",
		"json": "application/json; charset=utf-8",
	]

	/// Whether the path is the web remote's rather than the API's.
	static func handles(_ path: String) -> Bool {
		path == "/" || path.hasPrefix("/web/")
	}

	static func response(method: HTTPMethod, path: String) -> RemoteControlHTTPResponse {
		guard method == .GET || method == .HEAD else {
			var response = RemoteControlHTTPResponse.error(.methodNotAllowed, "Method not allowed.")
			response.headers.append(("Allow", "GET"))
			return response
		}
		let name = path == "/" ? "index.html" : String(path.dropFirst("/web/".count))
		guard let url = files[name],
		      let data = try? Data(contentsOf: url, options: .mappedIfSafe)
		else {
			return .error(.notFound, "No such file.")
		}
		let type = mimeTypes[url.pathExtension.lowercased()] ?? "application/octet-stream"
		return .init(status: .ok, headers: [
			("Content-Type", type),
			("X-Content-Type-Options", "nosniff"),
			("Cache-Control", "no-cache"),
			("Content-Security-Policy", RemoteControlDocumentation.contentSecurityPolicy),
			("Referrer-Policy", "no-referrer"),
		], body: data)
	}
}
