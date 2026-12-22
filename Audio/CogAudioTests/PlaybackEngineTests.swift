//
//  PlaybackEngineTests.swift
//  CogAudioTests
//
//  Created by Christopher Snowhill on 9/29/26.
//

@testable import CogAudio
import XCTest

/// Records what the engine tells `AudioPlayer`, and plays the playlist's part
/// in handing out the next track.
final class RecordingHost: NSObject, PlaybackEngineHost {
	var queue: [EngineTrack] = []
	/// What follows a track, by its name, however often it is asked: as a
	/// playlist answers. The engine asks again after a seek, having dropped
	/// the track it had queued, and `queue` hands each track out only once.
	var following: [String: EngineTrack] = [:]
	var log: [String] = []
	var statuses: [CogStatus] = []
	var stopped = false

	private func name(_ userInfo: Any?) -> String { userInfo as? String ?? "nil" }

	func playbackEngineNextTrack(after userInfo: Any?) -> EngineTrack? {
		DispatchQueue.main.sync {
			log.append("next after \(name(userInfo))")
			if let next = following[name(userInfo)] { return next }
			return queue.isEmpty ? nil : queue.removeFirst()
		}
	}

	func playbackEngineDidBeginTrack(_ userInfo: Any?) { log.append("begin \(name(userInfo))") }
	func playbackEngineDidChangeStatus(_ status: CogStatus, userInfo: Any?) { statuses.append(status) }
	func playbackEngineDidStopNaturally(_ userInfo: Any?) {
		log.append("stopped after \(name(userInfo))")
		stopped = true
	}
	func playbackEngineReportPlayCount(_ userInfo: Any?) { log.append("played \(name(userInfo))") }
	func playbackEngineReportScrobble(_ userInfo: Any?) { log.append("scrobble \(name(userInfo))") }
	/// Tracks whose error flag was cleared (each one that opened normally).
	var cleared: [String] = []
	func playbackEngineSetError(_ error: Bool, forTrack userInfo: Any?) {
		if error {
			log.append("error \(name(userInfo))")
		} else {
			cleared.append(name(userInfo))
		}
	}
	func playbackEnginePushInfo(_ info: [AnyHashable: Any], toTrack userInfo: Any?) {
		log.append("info \(name(userInfo)): \(info["title"] as? String ?? "?")")
	}
	func playbackEngineRestartAtCurrentPosition(_ userInfo: Any?) { log.append("restart") }
	func playbackEngineBeginEqualizer(_ equalizer: CogEqualizer) { log.append("eq on") }
	func playbackEngineEndEqualizer(_ equalizer: CogEqualizer) { log.append("eq off") }
	/// Every output status sent, nil when nothing plays.
	var outputStatuses: [[AnyHashable: Any]?] = []
	func playbackEngineOutputStatusDidChange(_ status: [AnyHashable: Any]?) { outputStatuses.append(status) }
}

/// Plays through the machine's real default output at volume zero.
final class PlaybackEngineTests: AudioDefaultsTestCase {
	override var settingsUnderTest: [String] { ["enableDoP", "suspendOutputOnPause", "rubberbandEngine", "tempo"] }

	private func runMainLoop(until condition: () -> Bool, timeout: TimeInterval) {
		let deadline = Date().addingTimeInterval(timeout)
		while !condition() && Date() < deadline {
			RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.01))
		}
	}

	func testTwoTracksPlayThroughAndAreAnnouncedAndCounted() throws {
		let samples = SeamSignal.loopable(frames: 24000, sampleRate: 48000) // 0.5 s
		let decoders = ["a", "b"].reduce(into: [URL: MemoryDecoder]()) { map, name in
			map[URL(string: "memory://\(name)")!] = MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2)
		}
		let host = RecordingHost()
		host.queue = [EngineTrack(url: URL(string: "memory://b")!, userInfo: "b", gain: 1)]

		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { track in
			decoders[track.url].map { MemoryDecoder(samples: $0.samples, sampleRate: $0.sampleRate, channels: $0.channels) }
		}
		engine.volume = 0
		engine.setScrobbleThreshold(0.25)

		XCTAssertTrue(engine.play(URL(string: "memory://a")!, userInfo: "a", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { host.stopped }, timeout: 10)

		XCTAssertTrue(host.stopped)
		XCTAssertEqual(host.statuses.first, .playing)
		XCTAssertEqual(host.statuses.last, .stopped)
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, [
			"scrobble a",
			"played a",
			"begin b",
			"scrobble b",
			"played b",
			"stopped after b",
		])
	}

	func testPlaybackPositionAdvancesAndSeeks() throws {
		let samples = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { _ in MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2) }
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://long")!, userInfo: "long", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, 0.3)

		engine.seek(to: 7)
		XCTAssertEqual(engine.amountPlayed, 7)
		runMainLoop(until: { engine.amountPlayed > 7.2 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, 7.2)
		XCTAssertLessThan(engine.amountPlayed, 9)

		engine.pause()
		XCTAssertEqual(host.statuses.last, .paused)
		runMainLoop(until: { false }, timeout: 0.4)
		let paused = engine.amountPlayed
		runMainLoop(until: { false }, timeout: 0.3)
		XCTAssertEqual(engine.amountPlayed, paused, accuracy: 0.01, "position holds while paused")

		engine.resume()
		runMainLoop(until: { engine.amountPlayed > paused + 0.2 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, paused + 0.2)

		engine.stop()
		XCTAssertEqual(host.statuses.last, .stopped)
		XCTAssertFalse(host.stopped, "a user stop is not a natural stop")
	}

	/// Last.fm and ListenBrainz count a play once half the track (or 4
	/// minutes) has been heard: seeking past the threshold is not listening,
	/// and neither is reaching the end of a track that was mostly skipped.
	func testSeekingPastTheScrobbleThresholdDoesNotScrobble() throws {
		let samples = SeamSignal.loopable(frames: 192000, sampleRate: 48000) // 4 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { _ in MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2) }
		engine.volume = 0
		engine.setScrobbleThreshold(2)

		XCTAssertTrue(engine.play(URL(string: "memory://skipped")!, userInfo: "skipped", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.1 }, timeout: 5)
		engine.seek(to: 3)
		runMainLoop(until: { host.stopped }, timeout: 10)

		XCTAssertTrue(host.stopped)
		XCTAssertFalse(host.log.contains("scrobble skipped"), "about a second heard of a 2 s threshold")
	}

	/// Playing another track while one plays switches the running pipeline
	/// to it (and crossfades) instead of building a new one.
	func testANewTrackWhilePlayingSwitchesInPlace() throws {
		let long = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let short = SeamSignal.loopable(frames: 144000, sampleRate: 48000) // 3 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { track in
			MemoryDecoder(samples: track.url.host == "b" ? short : long, sampleRate: 48000, channels: 2)
		}
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://a")!, userInfo: "a", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, 0.3)

		XCTAssertTrue(engine.play(URL(string: "memory://b")!, userInfo: "b", rgInfo: nil, startPaused: false, seekTo: 2))
		XCTAssertEqual(engine.pipelineBuilds, 1, "switched in place")
		XCTAssertEqual(engine.amountPlayed, 2)
		runMainLoop(until: { engine.amountPlayed > 2.2 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, 2.2)
		XCTAssertLessThan(engine.amountPlayed, 3)

		runMainLoop(until: { host.stopped }, timeout: 5)
		XCTAssertTrue(host.stopped, "the new track plays to its end")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["played b", "stopped after b"], "a is not counted, b is")

		// Paused, a new track is a fresh start, as before.
		XCTAssertTrue(engine.play(URL(string: "memory://a")!, userInfo: "a", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)
		engine.pause()
		XCTAssertTrue(engine.play(URL(string: "memory://b")!, userInfo: "b", rgInfo: nil, startPaused: false, seekTo: 0))
		XCTAssertEqual(engine.pipelineBuilds, 3)
		engine.stop()
	}

	/// Playing a track no decoder takes, while another plays: it is flagged
	/// and skipped, and the track after it is announced as what plays, or
	/// playback stops if nothing follows.
	func testAnUnopenableTrackWhilePlayingMovesOnToTheNext() throws {
		let long = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let short = SeamSignal.loopable(frames: 48000, sampleRate: 48000) // 1 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { track in
			switch track.url.host {
			case "broken": return nil
			case "c": return MemoryDecoder(samples: short, sampleRate: 48000, channels: 2)
			default: return MemoryDecoder(samples: long, sampleRate: 48000, channels: 2)
			}
		}
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://a")!, userInfo: "a", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)

		host.queue = [EngineTrack(url: URL(string: "memory://c")!, userInfo: "c", gain: 1)]
		_ = engine.play(URL(string: "memory://broken")!, userInfo: "broken", rgInfo: nil, startPaused: false, seekTo: 0)
		runMainLoop(until: { host.stopped }, timeout: 8)
		XCTAssertTrue(host.stopped, "c plays to its end")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["error broken", "begin c", "played c", "stopped after c"])

		// With nothing after it, playback stops.
		host.stopped = false
		host.log = []
		XCTAssertTrue(engine.play(URL(string: "memory://a")!, userInfo: "a", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)
		_ = engine.play(URL(string: "memory://broken")!, userInfo: "broken", rgInfo: nil, startPaused: false, seekTo: 0)
		runMainLoop(until: { host.stopped }, timeout: 8)
		XCTAssertTrue(host.stopped, "nothing follows the broken track")
		XCTAssertEqual(host.statuses.last, .stopped)
		engine.stop()

		// Started on from a stop (or a pause), where a pipeline is built for
		// it: the same.
		host.stopped = false
		host.log = []
		host.queue = [EngineTrack(url: URL(string: "memory://c")!, userInfo: "c", gain: 1)]
		_ = engine.play(URL(string: "memory://broken")!, userInfo: "broken", rgInfo: nil, startPaused: false, seekTo: 0)
		runMainLoop(until: { host.stopped }, timeout: 8)
		XCTAssertTrue(host.stopped, "c plays to its end")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["error broken", "begin c", "played c", "stopped after c"])
		engine.stop()
	}

	/// A DSD track after a PCM one needs a DoP carrier: the stream ends
	/// before it and the engine rebuilds, announcing it once heard. The DSD
	/// is at 16 times the device's own rate, so the device keeps its rate,
	/// and its payload is DoP idle, as the carrier ignores the volume.
	func testADSDTrackAfterPCMIsHandedToANewPipeline() throws {
		UserDefaults.standard.set(true, forKey: "enableDoP")
		defer { UserDefaults.standard.removeObject(forKey: "enableDoP") }
		let device = try DeviceOutput()
		try device.selectDevice(nil)
		let rate = device.format.sampleRate
		let channels = device.format.channels

		let pcm = SeamSignal.loopable(frames: 24000, sampleRate: 48000) // 0.5 s
		let dsd = [UInt8](repeating: 0x69, count: Int(rate * 16 / 8 / 2) * channels) // 0.5 s
		let host = RecordingHost()
		host.queue = [EngineTrack(url: URL(string: "memory://dsd")!, userInfo: "dsd", gain: 1)]
		let engine = PlaybackEngine()
		engine.host = host
		engine.allowsDeviceRateChanges = false
		engine.requiresExclusiveDoP = false
		engine.opener = { track in
			track.url.host == "dsd" ? DSDMemoryDecoder(bytes: dsd, bitRate: rate * 16, channels: channels)
				: MemoryDecoder(samples: pcm, sampleRate: 48000, channels: 2)
		}
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://pcm")!, userInfo: "pcm", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { host.stopped }, timeout: 10)

		XCTAssertTrue(host.stopped)
		XCTAssertEqual(engine.pipelineBuilds, 2, "rebuilt for the DSD track")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["played pcm", "begin dsd", "played dsd", "stopped after dsd"])

		// With DoP off, the DSD is converted to PCM in the same stream.
		UserDefaults.standard.set(false, forKey: "enableDoP")
		host.stopped = false
		host.log.removeAll()
		host.queue = [EngineTrack(url: URL(string: "memory://dsd")!, userInfo: "dsd", gain: 1)]
		XCTAssertTrue(engine.play(URL(string: "memory://pcm")!, userInfo: "pcm", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { host.stopped }, timeout: 10)
		XCTAssertEqual(engine.pipelineBuilds, 3, "one pipeline for both")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["played pcm", "begin dsd", "played dsd", "stopped after dsd"])

		// DoP needs the device exclusively, which the system default device
		// is never taken; so there, too, the DSD is PCM in the same stream.
		UserDefaults.standard.set(true, forKey: "enableDoP")
		engine.requiresExclusiveDoP = true
		host.stopped = false
		host.log.removeAll()
		host.queue = [EngineTrack(url: URL(string: "memory://dsd")!, userInfo: "dsd", gain: 1)]
		XCTAssertTrue(engine.play(URL(string: "memory://pcm")!, userInfo: "pcm", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { host.stopped }, timeout: 10)
		XCTAssertEqual(engine.pipelineBuilds, 4, "not taken exclusively, so no DoP")
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["played pcm", "begin dsd", "played dsd", "stopped after dsd"])
	}

	/// The reconfiguration a handoff rebuilds the device with raises a format
	/// notification while the old track is still the current one. Judged
	/// against that old track it reads as a device change and restarts it; at
	/// its end it hands off again, and the transition bounces back and forth
	/// (issue 556). It must be judged against the track the pipeline was
	/// rebuilt for, and leave the handoff alone.
	func testTheHandoffsOwnFormatChangeDoesNotRestartTheOldTrack() throws {
		UserDefaults.standard.set(true, forKey: "enableDoP")
		defer { UserDefaults.standard.removeObject(forKey: "enableDoP") }
		let device = try DeviceOutput()
		try device.selectDevice(nil)
		let rate = device.format.sampleRate
		let channels = device.format.channels

		let pcm = SeamSignal.loopable(frames: 24000, sampleRate: 48000) // 0.5 s
		let dsd = [UInt8](repeating: 0x69, count: Int(rate * 16 / 8 / 2) * channels) // 0.5 s
		let host = RecordingHost()
		host.queue = [EngineTrack(url: URL(string: "memory://dsd")!, userInfo: "dsd", gain: 1)]
		let engine = PlaybackEngine()
		engine.host = host
		engine.allowsDeviceRateChanges = false
		engine.requiresExclusiveDoP = false
		engine.opener = { track in
			track.url.host == "dsd" ? DSDMemoryDecoder(bytes: dsd, bitRate: rate * 16, channels: channels)
				: MemoryDecoder(samples: pcm, sampleRate: 48000, channels: 2)
		}
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://pcm")!, userInfo: "pcm", rgInfo: nil, startPaused: false, seekTo: 0))
		// The rebuild for the DSD track is done and prebuffering; the PCM
		// track stays current until the DSD is heard.
		runMainLoop(until: { engine.pipelineBuilds == 2 }, timeout: 10)
		XCTAssertFalse(host.log.contains("begin dsd"), "the DSD is not heard yet")
		// The notification the rebuild's own reconfiguration raises.
		engine.deviceChanged(.format)
		XCTAssertFalse(host.log.contains("restart"), "the handoff's own format change is not a device change")

		runMainLoop(until: { host.stopped }, timeout: 10)
		XCTAssertTrue(host.stopped)
		XCTAssertEqual(host.log.filter { !$0.hasPrefix("next") }, ["played pcm", "begin dsd", "played dsd", "stopped after dsd"])
	}

	/// Paused, the device keeps running on held silence until the suspend
	/// delay passes (as OutputCoreAudio's idle timer), or indefinitely with
	/// `suspendOutputOnPause` off; resuming carries on from the same place.
	func testPausingHoldsTheDeviceThenSuspendsIt() throws {
		let samples = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { _ in MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2) }
		engine.volume = 0
		engine.suspendDelay = 0.5

		XCTAssertTrue(engine.play(URL(string: "memory://long")!, userInfo: "long", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)
		engine.pause()
		runMainLoop(until: { false }, timeout: 0.3)
		XCTAssertTrue(engine.isDeviceRunning, "held, not stopped")
		let paused = engine.amountPlayed
		runMainLoop(until: { !engine.isDeviceRunning }, timeout: 3)
		XCTAssertFalse(engine.isDeviceRunning, "suspended after the delay")
		XCTAssertEqual(engine.amountPlayed, paused, accuracy: 0.01)

		engine.resume()
		XCTAssertTrue(engine.isDeviceRunning)
		runMainLoop(until: { engine.amountPlayed > paused + 0.2 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, paused + 0.2)

		UserDefaults.standard.set(false, forKey: "suspendOutputOnPause")
		defer { UserDefaults.standard.removeObject(forKey: "suspendOutputOnPause") }
		engine.pause()
		runMainLoop(until: { false }, timeout: 1.2)
		XCTAssertTrue(engine.isDeviceRunning, "never suspended with the setting off")
		engine.stop()
	}

	/// An interruption pauses, for all to see, as it may never end; one that
	/// ends with leave to resume plays on, but not after a pause of the
	/// listener's own.
	func testAnInterruptionPausesAndItsEndResumes() throws {
		let samples = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { _ in MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2) }
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://long")!, userInfo: "long", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.3 }, timeout: 5)

		engine.deviceChanged(.interrupted)
		XCTAssertEqual(host.statuses.last, .paused)
		// The position is as of the last tick: let it catch up.
		runMainLoop(until: { false }, timeout: 0.3)
		let paused = engine.amountPlayed
		runMainLoop(until: { false }, timeout: 0.3)
		XCTAssertEqual(engine.amountPlayed, paused, accuracy: 0.01, "held")

		engine.deviceChanged(.interruptionEnded)
		XCTAssertEqual(host.statuses.last, .playing)
		runMainLoop(until: { engine.amountPlayed > paused + 0.2 }, timeout: 5)
		XCTAssertGreaterThan(engine.amountPlayed, paused + 0.2)

		engine.pause()
		engine.deviceChanged(.interrupted)
		engine.deviceChanged(.interruptionEnded)
		XCTAssertEqual(host.statuses.last, .paused, "paused by the listener, so it stays paused")
		engine.stop()
	}

	/// An unreadable file plays as the silence standing in for it, flagged
	/// as an error; a readable one has any old error cleared, as InputNode
	/// did on starting each track.
	func testSilenceStandingInForAFileIsFlagged() throws {
		let samples = SeamSignal.loopable(frames: 12000, sampleRate: 48000)
		let host = RecordingHost()
		host.queue = [EngineTrack(url: URL(string: "memory://missing")!, userInfo: "missing", gain: 1)]
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { track in
			track.url.host == "missing" ? SilentMemoryDecoder(frames: 12000) : MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2)
		}
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://fine")!, userInfo: "fine", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { host.stopped }, timeout: 10)
		XCTAssertTrue(host.log.contains("error missing"))
		XCTAssertFalse(host.log.contains("error fine"))
		XCTAssertEqual(host.cleared, ["fine"])
	}

	/// Visualizations wait for the prebuffer notification: it comes once
	/// audio reaches the device, and again after a seek, a resume and on
	/// each new track.
	func testPrebufferingIsAnnounced() throws {
		let long = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let short = SeamSignal.loopable(frames: 24000, sampleRate: 48000) // 0.5 s
		let host = RecordingHost()
		// Asked for more than once: the deep ring can hold all of `long`, so
		// the feeder has reached its end, and asked what follows, before the
		// first seek makes it ask again.
		host.following = ["long": EngineTrack(url: URL(string: "memory://next")!, userInfo: "next", gain: 1)]
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { track in
			MemoryDecoder(samples: track.url.host == "next" ? short : long, sampleRate: 48000, channels: 2)
		}
		engine.volume = 0

		var posted = 0
		let observer = NotificationCenter.default.addObserver(forName: Notification.Name("CogPlaybackDidPrebufferNotification"), object: nil, queue: nil) { _ in
			posted += 1
		}
		defer { NotificationCenter.default.removeObserver(observer) }

		XCTAssertTrue(engine.play(URL(string: "memory://long")!, userInfo: "long", rgInfo: nil, startPaused: false, seekTo: 0))
		XCTAssertEqual(posted, 0, "not before audio is heard")
		runMainLoop(until: { posted == 1 }, timeout: 5)
		XCTAssertEqual(posted, 1, "on starting")

		engine.seek(to: 5)
		runMainLoop(until: { posted == 2 }, timeout: 5)
		XCTAssertEqual(posted, 2, "after seeking")

		engine.pause()
		runMainLoop(until: { false }, timeout: 0.3)
		XCTAssertEqual(posted, 2, "not while paused")
		engine.resume()
		XCTAssertEqual(posted, 3, "on resuming")

		engine.seek(to: 9.5)
		runMainLoop(until: { host.stopped }, timeout: 10)
		XCTAssertTrue(host.log.contains("begin next"))
		XCTAssertEqual(posted, 5, "after the seek, and for the next track")
	}

	/// At tempo 2 the playback position runs at twice the wall clock: the
	/// stretch map, not the rendered frame count, gives track time.
	func testThePositionFollowsTheTempo() throws {
		UserDefaults.standard.set("faster", forKey: "rubberbandEngine")
		UserDefaults.standard.set(2.0, forKey: "tempo")
		defer {
			UserDefaults.standard.removeObject(forKey: "rubberbandEngine")
			UserDefaults.standard.removeObject(forKey: "tempo")
		}
		let samples = SeamSignal.loopable(frames: 480000, sampleRate: 48000) // 10 s
		let host = RecordingHost()
		let engine = PlaybackEngine()
		engine.host = host
		engine.opener = { _ in MemoryDecoder(samples: samples, sampleRate: 48000, channels: 2) }
		engine.volume = 0

		XCTAssertTrue(engine.play(URL(string: "memory://fast")!, userInfo: "fast", rgInfo: nil, startPaused: false, seekTo: 0))
		runMainLoop(until: { engine.amountPlayed > 0.5 }, timeout: 5)
		let start = (Date(), engine.amountPlayed)
		runMainLoop(until: { false }, timeout: 1.5)
		let rate = (engine.amountPlayed - start.1) / Date().timeIntervalSince(start.0)
		engine.stop()
		XCTAssertEqual(rate, 2, accuracy: 0.25, "track seconds per wall-clock second")
	}
}

/// What BufferChain substitutes for an unreadable file, as far as the
/// engine can tell: audio from a decoder that says it is silence.
final class SilentMemoryDecoder: NSObject, CogDecoder {
	private let decoder: MemoryDecoder

	init(frames: Int) {
		decoder = MemoryDecoder(samples: [Float](repeating: 0, count: frames * 2), sampleRate: 48000, channels: 2)
	}

	static func mimeTypes() -> [Any]! { [] }
	static func fileTypes() -> [Any]! { [] }
	static func fileTypeAssociations() -> [Any]! { [] }
	static func priority() -> Float { 1 }

	func properties() -> [AnyHashable: Any]! { decoder.properties() }
	func metadata() -> [AnyHashable: Any]! { [:] }
	func readAudio() -> AudioChunk! { decoder.readAudio() }
	func open(_ source: CogSource!) -> Bool { true }
	func seek(_ frame: Int) -> Int { decoder.seek(frame) }
	func close() {}
	func isSilence() -> Bool { true }
}
