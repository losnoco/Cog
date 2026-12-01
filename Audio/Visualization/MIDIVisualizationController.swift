//
//  MIDIVisualizationController.swift
//  CogAudio
//
//  Created by Christopher Snowhill on 9/27/25.
//  Copyright 2025 Christopher Snowhill. All rights reserved.
//

import Foundation

private let CogPlaybackDidPrebufferNotification = Notification.Name("CogPlaybackDidPrebufferNotification")
private let CogPlaybackDidBeginNotificiation = Notification.Name("CogPlaybackDidBeginNotificiation")
private let CogPlaybackDidStopNotificiation = Notification.Name("CogPlaybackDidStopNotificiation")

private func getPlaylistEntryURL(_ object: Any?) -> URL? {
	if let object = object as? NSObject, object.responds(to: Selector(("url"))) {
		return object.perform(Selector(("url")))?.takeUnretainedValue() as? URL
	}
	return nil
}

@objc(MIDIEvent)
public class MIDIEvent: NSObject {
	@objc public var url: URL?
	@objc public var timestamp: UInt64 = 0 // milliseconds
	@objc public var which: UInt32 = 0 // which port
}

@objc(SCVisEvent)
public class SCVisEvent: MIDIEvent {
	@objc public var state: Data?

	@objc(initWithUrl:whichPort:state:stateSize:timestamp:)
	public init(url: URL, whichPort which: UInt32, state: UnsafeRawPointer, stateSize size: Int, timestamp: UInt64) {
		super.init()
		self.url = url
		self.timestamp = timestamp
		self.which = which
		self.state = Data(bytes: state, count: size)
	}
}

private class MIDIFileEventContainer {
	var url: URL?
	var events: [MIDIEvent] = []
}

@objc(MIDIVisualizationController)
public class MIDIVisualizationController: NSObject {
	weak var controller: VisualizationController?

	private var cleanupTimer: Timer?

	private var observersAdded = false
	private var prebuffered = false

	private var currentTrackURL: URL?
	private var files: [MIDIFileEventContainer] = []

	private let lock = NSLock()

	@objc(initWithController:)
	public init(controller c: Any) {
		super.init()
		controller = c as? VisualizationController

		cleanupTimer = Timer(timeInterval: 30.0, target: self, selector: #selector(cleanup(_:)), userInfo: nil, repeats: true)
		RunLoop.current.add(cleanupTimer!, forMode: .common)

		addObservers()
	}

	deinit {
		removeObservers()
		cleanupTimer?.invalidate()
		cleanupTimer = nil
	}

	@objc private func cleanup(_ sender: Any?) {
		lock.lock()
		defer { lock.unlock() }
		var idx = 0
		var fileCount = files.count
		while idx < fileCount {
			let file = files[idx]
			let events = file.events
			let count = events.count
			if count > 0 {
				let timestampEnd = events.last!.timestamp
				let duration = timestampEnd - events.first!.timestamp
				let maxDuration: UInt64 = 120 * 1000
				if duration > maxDuration {
					var i = 0
					let wantedStart = timestampEnd - maxDuration
					for event in events {
						if event.timestamp > wantedStart { break }
						i += 1
					}
					if i < count {
						file.events = Array(events[i..<count])
					} else if idx > 0 {
						file.events = []
					} else {
						files.removeFirst()
						fileCount -= 1
						if let currentTrackURL, currentTrackURL == file.url {
							self.currentTrackURL = fileCount > 0 ? files[0].url : nil
						}
						continue
					}
				}
			}
			idx += 1
		}
	}

	private func addObservers() {
		if !observersAdded {
			let defaultCenter = NotificationCenter.default
			defaultCenter.addObserver(self, selector: #selector(playbackDidBegin(_:)), name: CogPlaybackDidBeginNotificiation, object: nil)
			defaultCenter.addObserver(self, selector: #selector(playbackDidStop(_:)), name: CogPlaybackDidStopNotificiation, object: nil)
			defaultCenter.addObserver(self, selector: #selector(playbackPrebuffered(_:)), name: CogPlaybackDidPrebufferNotification, object: nil)

			observersAdded = true
		}
	}

	private func removeObservers() {
		if observersAdded {
			let defaultCenter = NotificationCenter.default
			defaultCenter.removeObserver(self, name: CogPlaybackDidBeginNotificiation, object: nil)
			defaultCenter.removeObserver(self, name: CogPlaybackDidStopNotificiation, object: nil)
			defaultCenter.removeObserver(self, name: CogPlaybackDidPrebufferNotification, object: nil)

			observersAdded = false
		}
	}

	@objc private func playbackDidBegin(_ notification: Notification) {
		guard let url = getPlaylistEntryURL(notification.object) else { return }

		lock.lock()
		defer { lock.unlock() }
		while !files.isEmpty {
			let file = files[0]
			if let currentTrackURL, file.url == currentTrackURL {
				self.currentTrackURL = nil
				removeTrack(file.url!)
				continue
			} else if file.url == url {
				currentTrackURL = file.url
				break
			} else {
				// track(s) buffered, but current track doesn't match them
				currentTrackURL = nil
				break
			}
		}
	}

	@objc private func playbackDidStop(_ notification: Notification) {
		prebuffered = false
		lock.lock()
		files.removeAll()
		currentTrackURL = nil
		lock.unlock()
	}

	@objc private func playbackPrebuffered(_ notification: Notification) {
		prebuffered = true
		lock.lock()
		if currentTrackURL == nil && !files.isEmpty {
			currentTrackURL = files[0].url
		}
		lock.unlock()
	}

	@objc public func currentTrack() -> URL? {
		lock.lock()
		let track = currentTrackURL
		lock.unlock()
		return track
	}

	// Caller holds lock.
	private func removeTrack(_ url: URL) {
		assert(url == files[0].url)
		files.removeFirst()
	}

	private func addTrack(_ url: URL) {
		let file = MIDIFileEventContainer()
		file.url = url
		files.append(file)
	}

	@objc public func currentTimestamp() -> UInt64 {
		if !prebuffered { return 0 }

		lock.lock()
		if currentTrackURL == nil {
			lock.unlock()
			return 0
		}
		lock.unlock()

		var currentTimestamp: UInt64 = 0
		let latency = controller?.getFullLatency() ?? 0
		let mslatency = UInt64(floor(latency * 1000.0))
		lock.lock()
		if !files.isEmpty {
			let events = files[0].events
			if !events.isEmpty {
				let event = events.last!
				currentTimestamp = event.timestamp
				if currentTimestamp > mslatency {
					currentTimestamp -= mslatency
				} else {
					currentTimestamp = 0
				}
			}
		}
		lock.unlock()
		return currentTimestamp
	}

	@objc public func flushEvents() {
		prebuffered = false
		lock.lock()
		files.removeAll()
		currentTrackURL = nil
		lock.unlock()
	}

	@objc public func eventsForTimestamp(_ timestamp: UInt64) -> [MIDIEvent]? {
		if !prebuffered || currentTrackURL == nil { return nil }

		lock.lock()
		defer { lock.unlock() }
		let events = !files.isEmpty ? files[0].events : []
		if events.isEmpty { return nil }

		var i = 0
		for event in events {
			if event.timestamp > timestamp { break }
			i += 1
		}

		if i == 0 { return nil }

		let count = events.count
		let ret = Array(events[0..<i])
		if i < count {
			files[0].events = Array(events[i..<count])
		} else {
			files[0].events = []
		}

		return ret
	}

	@objc public func postEvent(_ event: MIDIEvent) {
		lock.lock()
		defer { lock.unlock() }

		// Find the file whose event list this event extends (empty, or at
		// least as new as its last event); otherwise start a new file.
		var targetIndex: Int?
		for (idx, file) in files.enumerated() {
			if file.url == event.url {
				if file.events.isEmpty {
					targetIndex = idx
					break
				}
				if let last = file.events.last, event.timestamp >= last.timestamp {
					targetIndex = idx
					break
				}
			}
		}
		if targetIndex == nil {
			addTrack(event.url!)
			targetIndex = files.count - 1
		}

		files[targetIndex!].events.append(event)

		if prebuffered && currentTrackURL == nil {
			currentTrackURL = event.url
		}
	}
}
