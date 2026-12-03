//
//  RemoteControlEventStream.swift
//  CogRemoteControl
//
//  The HTTP API's Server-Sent Events. While a client listens, the player's
//  state is read on the main actor twice a second and each change is sent
//  as a typed event. Reading rather than observing also catches changes the
//  app posts no notification for (volume, shuffle, repeat set in the UI).
//

import Foundation

@available(macOS 13.0, *)
@MainActor final class RemoteControlEventStream {
	/// Sends one already-framed chunk to a client; called on the main actor,
	/// it hops to the client's event loop itself.
	typealias Writer = @Sendable (String) -> Void

	private static let pollInterval: Duration = .milliseconds(500)
	private static let positionInterval: TimeInterval = 1
	private static let keepaliveInterval: TimeInterval = 15

	private let target: any CogRemoteControlTarget
	private var clients: [UUID: Writer] = [:]
	private var pollTask: Task<Void, Never>?
	private var last: [String: Any]?
	private var lastSignal: Data?
	private var lastPositionSent = Date.distantPast
	private var lastKeepalive = Date()

	init(target: any CogRemoteControlTarget) {
		self.target = target
	}

	/// Adds a client and sends it a snapshot event at once.
	func add(_ id: UUID, writer: @escaping Writer) {
		let status = RemoteControlOperations.status(target)
		writer(Self.frame(event: "snapshot", data: status))
		clients[id] = writer
		if last == nil {
			last = status
			lastSignal = signalData()
		}
		startPolling()
	}

	func remove(_ id: UUID) {
		clients.removeValue(forKey: id)
		if clients.isEmpty {
			stop()
		}
	}

	func stop() {
		clients.removeAll()
		pollTask?.cancel()
		pollTask = nil
		last = nil
		lastSignal = nil
	}

	/// The signal path as compared between polls: the Signal Inspector's
	/// model caches it, so reading it is cheap.
	private func signalData() -> Data? {
		target.remoteSignalPath().flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
	}

	private func startPolling() {
		guard pollTask == nil else { return }
		pollTask = Task { @MainActor [weak self] in
			while !Task.isCancelled {
				try? await Task.sleep(for: Self.pollInterval)
				guard let self, !Task.isCancelled, !self.clients.isEmpty else { return }
				self.poll()
			}
		}
	}

	private func poll() {
		let status = RemoteControlOperations.status(target)
		let previous = last ?? [:]
		last = status
		var events: [(String, [String: Any])] = []

		let nowPlaying = status["now_playing"] as? [String: Any] ?? [:]
		let previousNowPlaying = previous["now_playing"] as? [String: Any] ?? [:]
		let state = nowPlaying["status"] as? String ?? "stopped"
		let previousState = previousNowPlaying["status"] as? String ?? "stopped"

		if Self.trackIdentity(nowPlaying) != Self.trackIdentity(previousNowPlaying) {
			events.append(("track", nowPlaying))
		} else if (nowPlaying["rating"] as? Int) != (previousNowPlaying["rating"] as? Int), let rating = nowPlaying["rating"] as? Int {
			events.append(("rating", ["rating": rating]))
		}
		if state != previousState {
			events.append(("state", ["status": state]))
		}
		if let volume = status["volume"] as? Double,
		   abs(volume - (previous["volume"] as? Double ?? -1)) >= 0.05 {
			events.append(("volume", ["volume": volume]))
		}
		for key in ["shuffle", "repeat"] where (status[key] as? String) != (previous[key] as? String) {
			events.append((key, ["mode": status[key] as? String ?? ""]))
		}
		if (status["shown_playlist"] as? String) != (previous["shown_playlist"] as? String)
			|| (status["playing_playlist"] as? String) != (previous["playing_playlist"] as? String) {
			var playlists: [String: Any] = [:]
			playlists["shown_playlist"] = status["shown_playlist"]
			playlists["playing_playlist"] = status["playing_playlist"]
			events.append(("playlist", playlists))
		}

		let signal = signalData()
		if signal != lastSignal {
			lastSignal = signal
			events.append(("signal", target.remoteSignalPath() ?? [:]))
		}

		let now = Date()
		if state == "playing", let position = nowPlaying["position"] as? Double,
		   now.timeIntervalSince(lastPositionSent) >= Self.positionInterval {
			events.append(("position", ["position": position]))
			lastPositionSent = now
		}

		var chunk = events.map { Self.frame(event: $0.0, data: $0.1) }.joined()
		if chunk.isEmpty, now.timeIntervalSince(lastKeepalive) >= Self.keepaliveInterval {
			chunk = ": keepalive\n\n"
		}
		guard !chunk.isEmpty else { return }
		lastKeepalive = now
		for writer in clients.values {
			writer(chunk)
		}
	}

	/// What makes the current track another one; position and status don't.
	private static func trackIdentity(_ nowPlaying: [String: Any]) -> [String] {
		guard (nowPlaying["status"] as? String ?? "stopped") != "stopped" else { return [] }
		return ["url", "title", "artist", "album"].map { nowPlaying[$0] as? String ?? "" }
			+ [String(describing: nowPlaying["length"] as? Double ?? 0)]
	}

	static func frame(event: String, data: [String: Any]) -> String {
		let json = (try? JSONSerialization.data(withJSONObject: data, options: [.sortedKeys, .withoutEscapingSlashes]))
			.flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
		return "event: \(event)\ndata: \(json)\n\n"
	}
}
