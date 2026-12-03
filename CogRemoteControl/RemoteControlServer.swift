//
//  RemoteControlServer.swift
//  CogRemoteControl
//
//  Created by Kevin López Brante on 2026-07-01.
//

import Foundation

/// Public facade the host app uses to run the MCP server and the HTTP API.
/// MCP listens on a Unix domain socket in the user-owned app-group
/// container; that file being reachable only by this user's processes, plus
/// opt-in, is its security boundary. The HTTP API's is the bearer token and
/// the checks in RemoteControlHTTPAuth.
@available(macOS 13.0, *)
public actor RemoteControlServer {
	public static let shared = RemoteControlServer()

	private var app: RemoteControlSocketApp?

	private init() {}

	public var isRunning: Bool { app != nil }

	/// Starts the server on the given Unix domain socket path. Throws if the
	/// socket can't be bound. No-op if already running.
	public func start(socketPath: String, target: any CogRemoteControlTarget) async throws {
		guard app == nil else { return }

		let app = RemoteControlSocketApp(socketPath: socketPath) {
			await RemoteControlTools.makeServer(target: target)
		}
		try await app.start()
		self.app = app
	}

	public func stop() async {
		guard let app else { return }
		self.app = nil
		await app.stop()
	}

	// MARK: - HTTP API

	private var httpApp: RemoteControlHTTPApp?
	/// The last start or stop; each waits for the one before, so settings
	/// changed in quick succession can't interleave across the actor's awaits.
	private var httpTransition: Task<Void, Never>?

	public var isHTTPRunning: Bool { httpApp != nil }

	/// Starts the HTTP API, replacing a running one (so new settings take
	/// effect). Throws if the port can't be bound.
	func startHTTP(configuration: RemoteControlHTTPConfiguration, target: any CogRemoteControlTarget) async throws {
		try await serialized {
			await self.stopHTTPNow()
			let app = await RemoteControlHTTPApp(configuration: configuration, target: target)
			try await app.start()
			await self.setHTTPApp(app)
		}
	}

	public func stopHTTP() async {
		try? await serialized {
			await self.stopHTTPNow()
		}
	}

	private func serialized(_ work: @escaping @Sendable () async throws -> Void) async throws {
		let previous = httpTransition
		let task = Task {
			await previous?.value
			try await work()
		}
		httpTransition = Task { _ = try? await task.value }
		try await task.value
	}

	private func setHTTPApp(_ app: RemoteControlHTTPApp) {
		httpApp = app
	}

	private func stopHTTPNow() async {
		guard let httpApp else { return }
		self.httpApp = nil
		await httpApp.stop()
	}
}
