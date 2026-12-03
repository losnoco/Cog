//
//  RemoteControlBootstrap.swift
//  Cog
//
//  Created by Kevin López Brante on 2026-07-01.
//

import Cocoa
import Combine
import SystemConfiguration

/// Observable facade for the Preferences pane, updated after start/stop.
@available(macOS 13.0, *)
@MainActor final class RemoteControlStatusModel: ObservableObject {
	@Published var isRunning = false
	@Published var lastError: String?
	/// The stdio command MCP clients should launch while the server runs.
	@Published var clientCommand: String?

	@Published var isHTTPRunning = false
	@Published var httpError: String?
	/// Where the HTTP API can be reached while it runs: this Mac's address
	/// first, then the network ones when LAN access is on.
	@Published var httpBaseURLs: [String] = []
	@Published var httpToken = ""
}

/// Owns the adapter and status model, and starts/stops the MCP server based
/// on the `remoteControlEnabled` default. Talks to the CogRemoteControl
/// framework only through its ObjC bridge, loaded at runtime.
@available(macOS 13.0, *)
@MainActor final class RemoteControlBootstrap {
	static let shared = RemoteControlBootstrap()

	/// The bridge class from the embedded CogRemoteControl framework, loaded
	/// on first use. The framework requires macOS 13 while the app runs back
	/// to 10.15, so it must not be linked (dyld loads even weak-linked
	/// frameworks eagerly, and its Swift 5.7 runtime dylibs are missing
	/// before 13, which would abort every launch); a failure to load it here
	/// just surfaces as a Preferences-pane error.
	private static let bridgeClass: CogRemoteControlServerBridging.Type? = {
		guard let frameworkURL = Bundle.main.privateFrameworksURL?
			.appendingPathComponent("CogRemoteControl.framework"),
			let framework = Bundle(url: frameworkURL),
			framework.load()
		else { return nil }
		return NSClassFromString("CogRemoteControlServerBridge") as? CogRemoteControlServerBridging.Type
	}()

	/// The bridge class only if the framework is already loaded, so stop
	/// paths never load the framework just to tear down a server that was
	/// never started.
	private static var bridgeClassIfLoaded: CogRemoteControlServerBridging.Type? {
		NSClassFromString("CogRemoteControlServerBridge") as? CogRemoteControlServerBridging.Type
	}

	static let enabledKey = "remoteControlEnabled"
	static let httpEnabledKey = "remoteControlHTTPEnabled"
	static let httpPortKey = "remoteControlHTTPPort"
	static let httpAllowLANKey = "remoteControlHTTPAllowLAN"
	static let httpTokenlessLocalhostKey = "remoteControlHTTPTokenlessLocalhost"
	static let defaultHTTPPort = 7391

	/// The HTTP API's bearer token lives in the Keychain.
	private static let tokenService = "co.losno.Cog.remoteControlHTTP"
	private static let tokenAccount = "token"

	/// The Unix domain socket the server listens on, shared with the bundled
	/// cog-mcp helper via the app-group container (both declare the group in
	/// their entitlements, so neither trips container-protection prompts).
	private static let appGroupIdentifier = "group.org.cogx.cog"
	private static let socketName = "ipc.sock"

	let statusModel = RemoteControlStatusModel()
	private let adapter = CogRemoteControlAdapter()

	private init() {
		UserDefaults.standard.register(defaults: [
			Self.enabledKey: false,
			Self.httpEnabledKey: false,
			Self.httpPortKey: Self.defaultHTTPPort,
			Self.httpAllowLANKey: false,
			Self.httpTokenlessLocalhostKey: true,
		])
	}

	private var socketPath: String? {
		FileManager.default
			.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)?
			.appendingPathComponent(Self.socketName).path
	}

	func autostartIfNeeded() {
		if UserDefaults.standard.bool(forKey: Self.enabledKey) {
			start()
		}
		if UserDefaults.standard.bool(forKey: Self.httpEnabledKey) {
			startHTTP()
		}
	}

	/// Called by the Preferences pane when the toggle changes.
	func applyEnabledChange(_ enabled: Bool) {
		if enabled {
			start()
		} else {
			stop()
		}
	}

	/// The command MCP clients should launch to reach the running server:
	/// the bundled stdio bridge.
	private func clientCommand() -> String {
		Bundle.main.bundleURL
			.appendingPathComponent("Contents/Helpers/cog-mcp").path
	}

	private func start() {
		guard let socketPath else {
			statusModel.isRunning = false
			statusModel.clientCommand = nil
			statusModel.lastError = NSLocalizedString("The shared app-group folder is unavailable.", comment: "Remote Control error")
			return
		}
		guard let bridge = Self.bridgeClass else {
			statusModel.isRunning = false
			statusModel.clientCommand = nil
			statusModel.lastError = NSLocalizedString("The Remote Control component could not be loaded.", comment: "Remote Control error")
			return
		}
		bridge.start(withSocketPath: socketPath, target: adapter) { [weak self] errorDescription in
			Task { @MainActor in
				guard let self else { return }
				let statusModel = self.statusModel
				statusModel.isRunning = errorDescription == nil
				statusModel.clientCommand = errorDescription == nil ? self.clientCommand() : nil
				statusModel.lastError = errorDescription
			}
		}
	}

	private func stop() {
		Self.bridgeClassIfLoaded?.stop(completion: nil)
		statusModel.isRunning = false
		statusModel.clientCommand = nil
		statusModel.lastError = nil
	}

	/// Best-effort shutdown for app termination.
	func shutdown() {
		Self.bridgeClassIfLoaded?.stop(completion: nil)
		Self.bridgeClassIfLoaded?.stopHTTP(completion: nil)
	}

	// MARK: - HTTP API

	/// Called by the Preferences pane when any HTTP setting changes: starts,
	/// restarts with the new settings, or stops the API.
	func applyHTTPSettingsChange() {
		if UserDefaults.standard.bool(forKey: Self.httpEnabledKey) {
			startHTTP()
		} else {
			stopHTTP()
		}
	}

	/// Replaces the token, which signs out every client, and restarts the API
	/// if it runs.
	func regenerateHTTPToken() {
		_ = KeychainHelper.save(Self.makeToken(), service: Self.tokenService, account: Self.tokenAccount)
		statusModel.httpToken = httpToken()
		applyHTTPSettingsChange()
	}

	/// Shows the token in the Preferences pane, making it if there is none.
	func loadHTTPTokenForDisplay() {
		statusModel.httpToken = httpToken()
	}

	/// The stored token, made on first use.
	private func httpToken() -> String {
		if let token = KeychainHelper.load(service: Self.tokenService, account: Self.tokenAccount), !token.isEmpty {
			return token
		}
		let token = Self.makeToken()
		_ = KeychainHelper.save(token, service: Self.tokenService, account: Self.tokenAccount)
		return token
	}

	/// 32 random bytes, base64url without padding.
	private static func makeToken() -> String {
		var bytes = [UInt8](repeating: 0, count: 32)
		let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
		precondition(status == errSecSuccess, "SecRandomCopyBytes failed")
		return Data(bytes).base64EncodedString()
			.replacingOccurrences(of: "+", with: "-")
			.replacingOccurrences(of: "/", with: "_")
			.replacingOccurrences(of: "=", with: "")
	}

	static var httpPort: Int {
		let port = UserDefaults.standard.integer(forKey: httpPortKey)
		return (1024 ... 65535).contains(port) ? port : defaultHTTPPort
	}

	private func startHTTP() {
		let defaults = UserDefaults.standard
		let port = Self.httpPort
		let allowLAN = defaults.bool(forKey: Self.httpAllowLANKey)
		let token = httpToken()
		statusModel.httpToken = token
		guard let bridge = Self.bridgeClass else {
			statusModel.isHTTPRunning = false
			statusModel.httpBaseURLs = []
			statusModel.httpError = NSLocalizedString("The Remote Control component could not be loaded.", comment: "Remote Control error")
			return
		}
		bridge.startHTTP(
			withPort: port,
			allowLAN: allowLAN,
			token: token,
			allowTokenlessLocalhost: defaults.bool(forKey: Self.httpTokenlessLocalhostKey),
			target: adapter
		) { [weak self] errorDescription in
			Task { @MainActor in
				guard let self else { return }
				let statusModel = self.statusModel
				statusModel.isHTTPRunning = errorDescription == nil
				statusModel.httpBaseURLs = errorDescription == nil ? Self.baseURLs(port: port, allowLAN: allowLAN) : []
				statusModel.httpError = errorDescription.map {
					String(format: NSLocalizedString("The HTTP API could not start on port %ld: %@", comment: "Remote Control error"), port, $0)
				}
			}
		}
	}

	private func stopHTTP() {
		Self.bridgeClassIfLoaded?.stopHTTP(completion: nil)
		statusModel.isHTTPRunning = false
		statusModel.httpBaseURLs = []
		statusModel.httpError = nil
	}

	/// localhost, then (with LAN access) the Bonjour name and each IPv4
	/// address of the network interfaces that are up.
	private static func baseURLs(port: Int, allowLAN: Bool) -> [String] {
		var hosts = ["localhost"]
		if allowLAN {
			if let name = SCDynamicStoreCopyLocalHostName(nil) as String? {
				hosts.append("\(name).local")
			}
			hosts.append(contentsOf: lanAddresses())
		}
		return hosts.map { "http://\($0):\(port)" }
	}

	private static func lanAddresses() -> [String] {
		var addresses: [String] = []
		var list: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&list) == 0, let first = list else { return [] }
		defer { freeifaddrs(list) }
		for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
			let interface = pointer.pointee
			let flags = Int32(interface.ifa_flags)
			guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
			      flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0
			else { continue }
			var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
			if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
				let string = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
				if !string.hasPrefix("169.254."), !addresses.contains(string) {
					addresses.append(string)
				}
			}
		}
		return addresses
	}
}
