//
//  HLSSegmentManager.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//
//  Background segment fetcher. Owns a Thread that:
//
//    1. Downloads the next playlist segment using AudioSource and pushes
//       its bytes into the supplied HLSMemorySource.
//    2. Pauses when the memory source already has bufferSize segments
//       queued (backpressure).
//    3. Refreshes the playlist on targetDuration / 2 second intervals
//       when the playlist is live, splicing newly-announced segments
//       onto the end of the existing segment list.
//    4. Marks the memory source EOF when a non-live playlist is fully
//       consumed, so the decoder can drain cleanly.
//
//  All public methods are safe to call from any thread.
//

import CogAudio
import Foundation

// How long the fetch loop sleeps when there's nothing to do (no slot in
// the buffer and no refresh due).
private let kFetchIdleSleep: TimeInterval = 0.05 // 50 ms

// Maximum consecutive segment download failures before we apply
// progressive backoff and (for live streams only) skip past the
// offending segment. We never mark the memory source as EOF on a
// transient error: once the underlying decoder sees EOF it cannot be
// revived, so the right behavior on errors is to keep retrying.
private let kMaxConsecutiveFailures = 5

private func segmentError(_ code: Int, _ message: String) -> NSError {
	return NSError(domain: "HLSSegmentManager", code: code,
	               userInfo: [NSLocalizedDescriptionKey: message])
}

@objc(HLSSegmentManager)
class HLSSegmentManager: NSObject {
	private(set) var playlist: HLSPlaylist
	weak var memorySource: HLSMemorySource?

	// Number of segments to keep buffered ahead of the decoder before
	// applying backpressure. Default: 5.
	var bufferSize: UInt = 5

	// MIME type observed on the most recently downloaded segment.
	private(set) var lastObservedMimeType: String?

	private var fetchThread: Thread?
	private let cond = NSCondition()

	// Guarded by cond:
	private var nextFetchIndex = 0          // next index into playlist.segments to fetch
	private var stopRequested = false
	private var running = false
	private var activeSources: [CogSource] = []

	// Live-stream playlist refresh:
	private var lastRefreshDate: Date?
	private var seenSequenceNumbers: Set<Int> = []

	// Touched only from the fetch thread:
	private var consecutiveFailures = 0

	init(playlist: HLSPlaylist) {
		self.playlist = playlist
		super.init()
		for seg in playlist.segments {
			seenSequenceNumbers.insert(seg.sequenceNumber)
		}
	}

	deinit {
		stop()
	}

	// MARK: - Public

	func totalDuration() -> Double {
		if playlist.isLiveStream { return 0.0 }
		var total = 0.0
		for seg in playlist.segments {
			total += seg.duration
		}
		return total
	}

	func downloadSegment(atIndex index: Int) throws -> Data {
		var seg: HLSSegment?
		if index >= 0 && index < playlist.segments.count {
			seg = playlist.segments[index]
		}
		guard let seg else {
			throw segmentError(1, "Segment index out of range")
		}
		return try downloadSegment(seg)
	}

	func downloadSegment(_ segment: HLSSegment) throws -> Data {
		guard let segURL = segment.url else {
			throw segmentError(2, "Segment has no URL")
		}

		guard let src = AudioSource.audioSource(for: segURL) else {
			throw segmentError(3, "Failed to open segment: \(segURL)")
		}

		cond.lock()
		var cancelled = stopRequested
		if !cancelled {
			activeSources.append(src)
		}
		cond.unlock()

		if cancelled || !src.open(segURL) {
			if !cancelled {
				cond.lock()
				removeActiveSource(src)
				cond.unlock()
			}
			throw segmentError(cancelled ? NSUserCancelledError : 3,
			                   cancelled ? "Segment download cancelled" : "Failed to open segment: \(segURL)")
		}

		let mime = src.mimeType()
		if let mime, !mime.isEmpty {
			segment.mimeType = mime
			lastObservedMimeType = mime
		}

		var data = Data()
		let chunk = 16384
		var buffer = [UInt8](repeating: 0, count: chunk)
		while true {
			let got = src.read(&buffer, amount: chunk)
			if got <= 0 { break }
			data.append(contentsOf: buffer.prefix(got))
		}
		src.close()
		cond.lock()
		removeActiveSource(src)
		cancelled = stopRequested
		cond.unlock()

		if cancelled {
			throw segmentError(NSUserCancelledError, "Segment download cancelled")
		}

		if data.isEmpty {
			throw segmentError(4, "Empty segment: \(segURL)")
		}

		return data
	}

	func startFetching(fromIndex index: Int) {
		cond.lock()
		nextFetchIndex = index
		stopRequested = false
		lastRefreshDate = Date()
		let needSpawn = !running
		running = true
		cond.broadcast()
		cond.unlock()

		if needSpawn {
			let t = Thread(target: self, selector: #selector(fetchLoop), object: nil)
			t.name = "org.cogx.cog.hls-fetcher"
			fetchThread = t
			t.start()
		}
	}

	func stop() {
		interrupt()

		cond.lock()
		let t = fetchThread
		cond.unlock()

		// Wait for the thread to exit. Thread doesn't have a direct join,
		// so spin on the isFinished flag. Active HTTP reads have already
		// been interrupted, so this no longer waits for network I/O.
		if let t, t != Thread.current {
			while !t.isFinished {
				Thread.sleep(forTimeInterval: 0.01)
			}
		}

		cond.lock()
		running = false
		fetchThread = nil
		cond.unlock()
	}

	func interrupt() {
		cond.lock()
		stopRequested = true
		let sources = activeSources
		cond.broadcast()
		cond.unlock()

		for src in sources {
			if let obj = src as? NSObject, obj.responds(to: Selector(("interrupt"))) {
				obj.perform(Selector(("interrupt")))
			} else {
				src.close()
			}
		}
	}

	// MARK: - Background fetch loop

	@objc private func fetchLoop() {
		fetchLoop: while true {
			cond.lock()
			let stop = stopRequested
			cond.unlock()
			if stop { break }

			var didWork = false

			// 1. Live playlist refresh, if due.
			if playlist.isLiveStream && isRefreshDue() {
				refreshLivePlaylist()
				didWork = true
			}

			// 2. Fetch the next segment if we have room in the buffer.
			let mem = memorySource
			let buffered = mem?.bufferedSegmentCount() ?? 0
			if buffered < Int(bufferSize) {
				var next: HLSSegment?
				cond.lock()
				if nextFetchIndex < playlist.segments.count {
					next = playlist.segments[nextFetchIndex]
				}
				cond.unlock()

				if let next {
					do {
						let data = try downloadSegment(next)
						mem?.appendData(data)
						cond.lock()
						nextFetchIndex += 1
						cond.unlock()
						consecutiveFailures = 0
						didWork = true
					} catch {
						cond.lock()
						let stopping = stopRequested
						cond.unlock()
						if stopping { break fetchLoop }
						NSLog("HLS: segment fetch failed (%@): %@", next.url?.absoluteString ?? "", error.localizedDescription)
						handleFetchFailure()
					}
				} else if !playlist.isLiveStream {
					// VOD playlist exhausted -- nothing more will arrive.
					mem?.markEndOfStream()
					break
				}
			}

			if !didWork {
				// Either the buffer is full or the live playlist has no
				// new segments yet; sleep briefly and try again.
				Thread.sleep(forTimeInterval: kFetchIdleSleep)
			}
		}

		cond.lock()
		running = false
		cond.unlock()
	}

	private func isRefreshDue() -> Bool {
		let interval = max(Double(playlist.targetDuration) / 2.0, 1.0)
		guard let lastRefreshDate else { return true }
		return Date().timeIntervalSince(lastRefreshDate) >= interval
	}

	private func refreshLivePlaylist() {
		lastRefreshDate = Date()

		guard let playlistURL = playlist.url, let src = AudioSource.audioSource(for: playlistURL) else {
			NSLog("HLS: failed to reopen playlist for refresh")
			return
		}

		cond.lock()
		var cancelled = stopRequested
		if !cancelled {
			activeSources.append(src)
		}
		cond.unlock()

		if cancelled || !src.open(playlistURL) {
			if !cancelled {
				cond.lock()
				removeActiveSource(src)
				cond.unlock()
				NSLog("HLS: failed to reopen playlist for refresh: %@", playlistURL.absoluteString)
			}
			return
		}

		let fresh = try? HLSPlaylistParser.parsePlaylist(from: src)
		src.close()
		cond.lock()
		removeActiveSource(src)
		cancelled = stopRequested
		cond.unlock()
		if cancelled { return }

		guard let fresh else {
			NSLog("HLS: playlist refresh failed to parse")
			return
		}

		if fresh.hasEndList {
			// The publisher just declared the stream finite. Adopt the new
			// playlist exactly and let the loop drain it.
			playlist.isLiveStream = false
			playlist.hasEndList = true
		}

		var appended: [HLSSegment] = []
		for seg in fresh.segments {
			let key = seg.sequenceNumber
			if seenSequenceNumbers.contains(key) { continue }
			appended.append(seg)
			seenSequenceNumbers.insert(key)
		}

		if appended.isEmpty { return }

		playlist.segments.append(contentsOf: appended)
	}

	private func handleFetchFailure() {
		consecutiveFailures += 1

		// Progressive backoff: 0.5s, 1s, 2s, 4s, 8s, then cap. Never longer
		// than 8s so that we recover briskly when the network returns.
		var backoff = 0.5 * Double(1 << min(consecutiveFailures - 1, 4))
		if backoff > 8.0 { backoff = 8.0 }
		Thread.sleep(forTimeInterval: backoff)

		if consecutiveFailures >= kMaxConsecutiveFailures && playlist.isLiveStream {
			// Live stream: skip past the bad segment so we can keep up
			// with the broadcast. We deliberately do NOT mark the memory
			// source as EOF because the underlying decoder cannot be
			// revived after EOF and there's still useful data ahead.
			NSLog("HLS: live stream skipping past unreachable segment")
			cond.lock()
			nextFetchIndex += 1
			cond.unlock()
			consecutiveFailures = 0
		}
		// VOD: keep retrying indefinitely. The user controls when to stop.
	}

	// Caller holds cond.
	private func removeActiveSource(_ src: CogSource) {
		activeSources.removeAll { ($0 as AnyObject) === (src as AnyObject) }
	}
}
