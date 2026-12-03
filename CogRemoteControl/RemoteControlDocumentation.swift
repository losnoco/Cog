//
//  RemoteControlDocumentation.swift
//  CogRemoteControl
//
//  Serves the HTTP API's documentation from the framework's resources:
//  openapi.yaml, the API's reference, and a page that renders it with
//  Scalar (ThirdParty/Scalar). In Debug builds, checks that openapi.yaml
//  lists exactly the routes RemoteControlHTTPRouter serves.
//

import Foundation

@available(macOS 13.0, *)
enum RemoteControlDocumentation {
	enum Resource: Sendable {
		case openAPI
		case page
		case pageScript
		case scalar

		fileprivate var file: (name: String, extension: String, mimeType: String) {
			switch self {
			case .openAPI: return ("openapi", "yaml", "application/yaml; charset=utf-8")
			case .page: return ("api-docs", "html", "text/html; charset=utf-8")
			case .pageScript: return ("api-docs", "js", "text/javascript; charset=utf-8")
			case .scalar: return ("standalone", "js", "text/javascript; charset=utf-8")
			}
		}
	}

	/// The page loads only its own scripts and talks only to this server, so
	/// nothing in Scalar can reach anywhere else. The web remote's pages use
	/// it too.
	static let contentSecurityPolicy = [
		"default-src 'none'",
		"script-src 'self'",
		"style-src 'self' 'unsafe-inline'",
		"img-src 'self' data: blob:",
		"font-src 'self' data:",
		"connect-src 'self'",
		"base-uri 'none'",
		"form-action 'none'",
		"frame-ancestors 'none'",
	].joined(separator: "; ")

	private static let bundle = Bundle(for: RemoteControlServerBridge.self)

	static func data(for resource: Resource) -> Data? {
		let file = resource.file
		return bundle.url(forResource: file.name, withExtension: file.extension)
			.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
	}

	static func response(for resource: Resource) -> RemoteControlHTTPResponse {
		guard let data = data(for: resource) else {
			return .error(.internalServerError, "The documentation is missing from the app.")
		}
		var headers = [("Content-Type", resource.file.mimeType), ("X-Content-Type-Options", "nosniff")]
		if resource == .page {
			headers.append(("Content-Security-Policy", contentSecurityPolicy))
			headers.append(("Referrer-Policy", "no-referrer"))
		}
		return .init(status: .ok, headers: headers, body: data)
	}

	/// "METHOD /path" for each operation the document lists under `paths`.
	/// Not a YAML parser: it reads the layout openapi.yaml keeps, paths at
	/// two spaces of indentation and their methods at four.
	static func documentedRoutes(in yaml: String) -> Set<String> {
		let methods: Set<String> = ["get", "put", "post", "delete", "patch", "head", "options"]
		var routes = Set<String>()
		var inPaths = false
		var path: String?
		for line in yaml.split(separator: "\n", omittingEmptySubsequences: false) {
			if !line.hasPrefix(" "), !line.isEmpty, !line.hasPrefix("#") {
				inPaths = line.hasPrefix("paths:")
				path = nil
				continue
			}
			guard inPaths else { continue }
			if line.hasPrefix("  /"), line.hasSuffix(":") {
				path = String(line.dropFirst(2).dropLast())
			} else if line.hasPrefix("    "), !line.hasPrefix("     "), let path {
				let key = line.dropFirst(4).split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
				if methods.contains(key) {
					routes.insert("\(key.uppercased()) \(path)")
				}
			}
		}
		return routes
	}

	#if DEBUG
	static func assertMatchesRoutes() {
		guard let document = data(for: .openAPI), let yaml = String(data: document, encoding: .utf8) else {
			assertionFailure("openapi.yaml is missing from CogRemoteControl.framework's resources")
			return
		}
		let documented = documentedRoutes(in: yaml)
		let served = Set(RemoteControlHTTPRouter.routes.map { "\($0.method.rawValue) \($0.path)" })
		let undocumented = served.subtracting(documented).sorted()
		let unserved = documented.subtracting(served).sorted()
		assert(undocumented.isEmpty && unserved.isEmpty,
		       "openapi.yaml and RemoteControlHTTPRouter.routes differ. Not documented: \(undocumented); not served: \(unserved)")
	}
	#endif
}
