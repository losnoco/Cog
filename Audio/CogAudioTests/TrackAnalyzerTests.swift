//
//  TrackAnalyzerTests.swift
//  CogAudioTests
//
//  The track reader that the waveform scanner and the analyzer share, and
//  Music Understanding run over tracks decoded the way Cog decodes them.
//

@testable import CogAudio
import XCTest
#if canImport(MusicUnderstanding)
import MusicUnderstanding
#endif

/// A whole track in memory, interleaved float, handed over in uneven
/// chunks as plugins do.
final class MemoryTrackDecoder: NSObject, CogDecoder {
	let samples: [Float]
	let rate: Double
	let channels: Int
	let seekable: Bool
	/// How many frames a chunk holds, as a plugin's own block size does.
	let chunkFrames: Int
	private var position = 0

	init(samples: [Float], rate: Double, channels: Int, seekable: Bool, chunkFrames: Int = 1777) {
		self.samples = samples
		self.rate = rate
		self.channels = channels
		self.seekable = seekable
		self.chunkFrames = chunkFrames
	}

	var frameCount: Int { samples.count / channels }

	static func mimeTypes() -> [Any]! { [] }
	static func fileTypes() -> [Any]! { [] }
	static func fileTypeAssociations() -> [Any]! { [] }
	static func priority() -> Float { 1 }

	func properties() -> [AnyHashable: Any]! {
		["sampleRate": rate, "channels": channels, "bitsPerSample": 32, "floatingPoint": true, "encoding": "lossless",
		 "totalFrames": frameCount, "seekable": seekable]
	}

	func metadata() -> [AnyHashable: Any]! { [:] }

	func readAudio() -> AudioChunk! {
		let chunk = AudioChunk()
		guard position < frameCount else { return chunk }
		let count = min(chunkFrames, frameCount - position)
		let bytesPerFrame = UInt32(4 * channels)
		chunk.format = AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
		                                           mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1, mBytesPerFrame: bytesPerFrame,
		                                           mChannelsPerFrame: UInt32(channels), mBitsPerChannel: 32, mReserved: 0)
		samples.withUnsafeBufferPointer { chunk.assignSamples($0.baseAddress! + position * channels, frameCount: count) }
		position += count
		return chunk
	}

	func open(_ source: CogSource!) -> Bool { true }
	func seek(_ frame: Int) -> Int {
		guard seekable else { return -1 }
		position = min(frame, frameCount)
		return position
	}
	func close() {}
}

enum TestSignal {
	/// A sine on every channel, at `amplitude` (peak, linear).
	static func sine(seconds: Double, rate: Double, channels: Int, frequency: Double, amplitude: Float) -> [Float] {
		let frames = Int(seconds * rate)
		var samples = [Float](repeating: 0, count: frames * channels)
		for frame in 0..<frames {
			let value = amplitude * Float(sin(2 * Double.pi * frequency * Double(frame) / rate))
			for channel in 0..<channels {
				samples[frame * channels + channel] = value
			}
		}
		return samples
	}

	/// I–IV–V–I in C major, two seconds a chord, over and over: something
	/// with a key, which a beat alone has not.
	static func chords(seconds: Double, rate: Double, channels: Int) -> [Float] {
		let progression: [[Double]] = [[261.63, 329.63, 392.00, 130.81], [349.23, 440.00, 523.25, 174.61],
		                               [392.00, 493.88, 587.33, 98.00], [261.63, 329.63, 392.00, 130.81]]
		let frames = Int(seconds * rate)
		var samples = [Float](repeating: 0, count: frames * channels)
		for frame in 0..<frames {
			let t = Double(frame) / rate
			let chord = progression[Int(t / 2) % progression.count]
			let inChord = t.truncatingRemainder(dividingBy: 2)
			let envelope = min(1, inChord * 50) * exp(-inChord * 0.8)
			var value = 0.0
			for frequency in chord {
				value += sin(2 * .pi * frequency * t) + 0.3 * sin(4 * .pi * frequency * t)
			}
			let sample = Float(0.12 * envelope * value)
			for channel in 0..<channels {
				samples[frame * channels + channel] = sample
			}
		}
		return samples
	}

	/// A kick-like thump on every beat and a hat between, over a bass note:
	/// a plain beat at `bpm`, accented every four.
	static func beat(seconds: Double, rate: Double, bpm: Double) -> [Float] {
		let frames = Int(seconds * rate)
		var samples = [Float](repeating: 0, count: frames * 2)
		// Repeatable noise for the hi-hat, independent of test order.
		var noise: UInt32 = 0xC06
		let beat = 60 / bpm * rate
		for frame in 0..<frames {
			let t = Double(frame) / rate
			let inBeat = Double(frame).truncatingRemainder(dividingBy: beat)
			let beatIndex = Int(Double(frame) / beat)
			let accent: Double = beatIndex % 4 == 0 ? 1 : 0.7
			let kickTime = inBeat / rate
			let kick = accent * exp(-kickTime * 30) * sin(2 * .pi * (50 + 100 * exp(-kickTime * 40)) * kickTime)
			let hatTime = (inBeat - beat / 2) / rate
			noise = noise &* 1664525 &+ 1013904223
			let hat = hatTime >= 0 ? 0.15 * exp(-hatTime * 200) * (Double(noise) / Double(UInt32.max) * 2 - 1) : 0
			let bass = 0.1 * sin(2 * .pi * 55 * t)
			let value = Float(0.6 * kick + hat + bass)
			samples[frame * 2] = value
			samples[frame * 2 + 1] = value
		}
		return samples
	}
}

final class TrackReaderTests: XCTestCase {
	func testCancelWhileOpeningSuppressesStaleCallbacks() {
		let url = URL(fileURLWithPath: "/test.wav")
		let opened = expectation(description: "Inside the opener")
		let resume = DispatchSemaphore(value: 0)
		let scanner = WaveformScanner(url: url) { _ in
			opened.fulfill()
			_ = resume.wait(timeout: .now() + 5)
			return nil
		}
		scanner.start(progress: { _ in XCTFail("Late progress") }, completion: { _ in XCTFail("Late completion") })
		wait(for: [opened], timeout: 5)
		scanner.cancel()
		resume.signal()

		// The next scan drains the serial scanner queue and the main queue.
		let drained = expectation(description: "Next scan completed")
		WaveformScanner(url: url, opener: { _ in nil }).start(progress: { _ in }) { result in
			XCTAssertNil(result)
			drained.fulfill()
		}
		wait(for: [drained], timeout: 5)
	}

	/// The scanner reads a seekable track in segments at once and an
	/// unseekable one from start to end: both must come out the same.
	func testASegmentedScanMatchesAWholeOne() throws {
		var samples = TestSignal.sine(seconds: 60, rate: 44100, channels: 2, frequency: 440, amplitude: 1)
		for frame in 0..<(samples.count / 2) {
			let ramp = Float(frame) / Float(samples.count / 2)
			samples[frame * 2] *= ramp
			samples[frame * 2 + 1] *= ramp
		}
		let url = URL(fileURLWithPath: "/tmp/memory.wav")
		func scan(seekable: Bool) throws -> Waveform {
			let scanner = WaveformScanner(url: url, opener: { url in
				TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: samples, rate: 44100, channels: 2, seekable: seekable))
			})
			let done = expectation(description: "scanned")
			var result: Waveform?
			scanner.start(progress: { _ in }) { waveform in
				result = waveform
				done.fulfill()
			}
			wait(for: [done], timeout: 30)
			return try XCTUnwrap(result)
		}
		let segmented = try scan(seekable: true)
		let whole = try scan(seekable: false)
		XCTAssertEqual(segmented.scanned, whole.scanned)
		for i in 0..<Waveform.bucketCount {
			XCTAssertEqual(segmented.maximum[i], whole.maximum[i], accuracy: 1e-4, "bucket \(i)")
			XCTAssertEqual(segmented.rms[i], whole.rms[i], accuracy: 1e-4, "bucket \(i)")
		}
		// The ramp rises across the track.
		XCTAssertLessThan(whole.maximum[10], whole.maximum[Waveform.bucketCount - 10])
	}

	func testTheReaderStopsAtItsLimit() {
		let samples = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 440, amplitude: 0.5)
		let reader = TrackReader(url: URL(fileURLWithPath: "/tmp/memory.wav"), source: nil,
		                         decoder: MemoryTrackDecoder(samples: samples, rate: 48000, channels: 2, seekable: true))
		XCTAssertEqual(reader.seek(to: 24000), 24000)
		reader.limit(to: 36000)
		var counted = 0
		var step = TrackReader.Step.block
		while step == .block {
			step = reader.read { counted += $0.counted }
		}
		XCTAssertEqual(step, .reachedEnd)
		XCTAssertEqual(counted, 12000)
	}
}

#if canImport(MusicUnderstanding)
@available(macOS 27, iOS 27, *)
final class TrackAnalyzerTests: XCTestCase {
	private func analyze(_ samples: [Float], rate: Double, channels: Int, chunkFrames: Int = 1777, types: Set<AnalysisType> = TrackAnalyzer.allTypes) async -> TrackAnalysis? {
		let analyzer = TrackAnalyzer(url: URL(fileURLWithPath: "/tmp/memory.wav"), opener: { url in
			TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: samples, rate: rate, channels: channels, seekable: false, chunkFrames: chunkFrames))
		})
		return await analyzer.analyze(for: types)
	}

	/// A 1 kHz sine at −20 dBFS on both channels measures −20 LUFS by
	/// BS.1770 (−23 per channel, +3 for two): the samples reach the session
	/// at the right scale, rate and channel count.
	func testLoudnessOfAKnownSine() async throws {
		let amplitude = Float(pow(10, -20.0 / 20))
		let samples = TestSignal.sine(seconds: 20, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 48000, channels: 2, types: [.loudness]))
		let loudness = try XCTUnwrap(analysis.integratedLoudness)
		XCTAssertEqual(loudness, -20, accuracy: 0.5)
		XCTAssertEqual(try XCTUnwrap(analysis.replayGain), 2, accuracy: 0.5)
		XCTAssertEqual(analysis.duration, 20, accuracy: 0.01)
	}

	/// A GSF track: 32.768 kHz, in the 1024-frame blocks its decoder hands
	/// over. The session's own converter spun forever on these, so the feed
	/// resamples to the models' rate and fills whole buffers.
	func testATrackAtAGSFRateFinishes() async throws {
		let samples = TestSignal.beat(seconds: 200, rate: 32768, bpm: 120)
		let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 32768, channels: 2, chunkFrames: 1024))
		XCTAssertEqual(analysis.duration, 200, accuracy: 0.05)
		XCTAssertNotNil(analysis.beatsPerMinute)
	}

	func testTempoOfAPlainBeat() async throws {
		let samples = TestSignal.beat(seconds: 30, rate: 44100, bpm: 120)
		let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 44100, channels: 2, types: [.rhythm]))
		let bpm = try XCTUnwrap(analysis.beatsPerMinute)
		XCTAssertEqual(bpm, 120, accuracy: 2)
		XCTAssertGreaterThan(analysis.beats.values.count, 50)
		// Two seconds a beat apart, near enough.
		let beats = analysis.beats.values
		XCTAssertEqual(Double(beats[beats.count / 2] - beats[beats.count / 2 - 1]), 0.5, accuracy: 0.03)
	}

	/// Surround at a high rate is folded to stereo and analyzed as is.
	func testSurroundAtAHighRate() async throws {
		let samples = TestSignal.sine(seconds: 10, rate: 96000, channels: 6, frequency: 1000, amplitude: 0.1)
		let analysis = await analyze(samples, rate: 96000, channels: 6)
		XCTAssertNotNil(analysis)
		XCTAssertEqual(analysis?.duration ?? 0, 10, accuracy: 0.01)
	}

	func testTheKeyOfAProgression() async throws {
		for channels in [1, 2] {
			let samples = TestSignal.chords(seconds: 32, rate: 44100, channels: channels)
			let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 44100, channels: channels, types: [.key]))
			let key = try XCTUnwrap(analysis.key, "\(channels) channels")
			XCTAssertEqual(key.tonic, .c, "\(channels) channels")
			XCTAssertEqual(key.mode, .major, "\(channels) channels")
			XCTAssertEqual(analysis.keyName, TrackAnalysis.KeyName(letter: "C", accidental: "", isMinor: false))
		}
	}

	func testAllAnalysesOfAMonoTrack() async throws {
		let beat = TestSignal.beat(seconds: 32, rate: 44100, bpm: 100)
		let chords = TestSignal.chords(seconds: 32, rate: 44100, channels: 1)
		let mono = chords.indices.map { beat[$0 * 2] + chords[$0] }
		let analysis = try await XCTUnwrapAsync(await analyze(mono, rate: 44100, channels: 1))
		XCTAssertNotNil(analysis.beatsPerMinute)
		XCTAssertFalse(analysis.keys.isEmpty)
		XCTAssertNotNil(analysis.integratedLoudness)
		XCTAssertFalse(analysis.shortTermLoudness.values.isEmpty)
		XCTAssertEqual(analysis.shortTermTimes.values.count, analysis.shortTermLoudness.values.count)
		XCTAssertFalse(analysis.pace.isEmpty)
		XCTAssertFalse(analysis.sections.isEmpty)
		XCTAssertEqual(analysis.activity(of: .drum).count, Int((analysis.duration * TrackAnalysis.activityRate).rounded(.up)))
		// Nobody sings over a synthesized beat.
		XCTAssertEqual(analysis.hasVocals, false)
	}

	/// What is kept on disk reads back the same.
	func testAnAnalysisSurvivesTheDisk() async throws {
		let samples = TestSignal.beat(seconds: 20, rate: 44100, bpm: 120)
		let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 44100, channels: 2))
		let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("analysis")
		defer { try? FileManager.default.removeItem(at: file) }
		// What shows the space analyses take hears of it.
		let told = expectation(forNotification: TrackAnalysisSettings.keptAnalysesDidChangeNotification, object: nil)
		TrackAnalysisCache.write(analysis, to: file)
		await fulfillment(of: [told], timeout: 5)
		let read = try XCTUnwrap(TrackAnalysisCache.read(file))
		XCTAssertEqual(read.beatsPerMinute, analysis.beatsPerMinute)
		XCTAssertEqual(read.beats, analysis.beats)
		XCTAssertEqual(read.keys, analysis.keys)
		XCTAssertEqual(read.sections, analysis.sections)
		XCTAssertEqual(read.activity(of: .bass), analysis.activity(of: .bass))
		XCTAssertEqual(read.duration, analysis.duration)
	}

	/// Kept small: the framework's own encoding ran to megabytes a track.
	func testAKeptAnalysisIsSmall() async throws {
		let samples = TestSignal.beat(seconds: 300, rate: 44100, bpm: 128)
		let analysis = try await XCTUnwrapAsync(await analyze(samples, rate: 44100, channels: 2))
		let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("analysis")
		defer { try? FileManager.default.removeItem(at: file) }
		TrackAnalysisCache.write(analysis, to: file)
		let size = try XCTUnwrap(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
		XCTAssertLessThan(size, 64 * 1024, "five minutes kept in \(size) bytes")
	}

	/// Looking away from a track mid-analysis does not lose the analysis:
	/// it runs to the end and is kept.
	func testAnAnalysisBegunIsKeptWhenItsCallerGoesAway() async throws {
		let defaults = UserDefaults.standard
		let before = defaults.object(forKey: TrackAnalysisSettings.enabledKey)
		defer { defaults.set(before, forKey: TrackAnalysisSettings.enabledKey) }
		defaults.set(true, forKey: TrackAnalysisSettings.enabledKey)

		let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
		try Data([0]).write(to: file)
		defer { try? FileManager.default.removeItem(at: file) }
		let samples = TestSignal.beat(seconds: 60, rate: 44100, bpm: 120)
		let opened = Counter()
		let analyzer = TrackAnalyzer(url: file, opener: { url in
			opened.increment()
			return TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: samples, rate: 44100, channels: 2, seekable: false))
		})

		let started = expectation(description: "progress")
		started.assertForOverFulfill = false
		let observer = NotificationCenter.default.addObserver(forName: TrackAnalysisSettings.progressNotification, object: nil, queue: .main) { note in
			if note.userInfo?[TrackAnalysisSettings.urlKey] as? URL == file { started.fulfill() }
		}
		defer { NotificationCenter.default.removeObserver(observer) }

		let caller = Task { await TrackAnalysisCache.shared.analysis(for: file, analyzer: analyzer) }
		await fulfillment(of: [started], timeout: 30)
		caller.cancel()
		_ = await caller.value

		// Kept: asked again, it is not read again.
		let again = await TrackAnalysisCache.shared.analysis(for: file, analyzer: analyzer)
		XCTAssertNotNil(again)
		XCTAssertEqual(opened.value, 1)
		let kept = try XCTUnwrap(WaveformCache.cacheFile(for: file, identity: WaveformCache.identity(file, file: file),
		                                                 folder: TrackAnalysisCacheFolder.name, pathExtension: TrackAnalysisCacheFolder.pathExtension))
		XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
		try? FileManager.default.removeItem(at: kept)
		TrackAnalysisCache.shared.clearMemory()
	}

	/// Off, which it is until the person turns it on, nothing is analyzed.
	func testNothingIsAnalyzedUnlessTurnedOn() async throws {
		let defaults = UserDefaults.standard
		let before = defaults.object(forKey: TrackAnalysisSettings.enabledKey)
		defer { defaults.set(before, forKey: TrackAnalysisSettings.enabledKey) }
		defaults.removeObject(forKey: TrackAnalysisSettings.enabledKey)
		XCTAssertFalse(TrackAnalysisSettings.isEnabled)

		let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
		try Data([0]).write(to: file)
		defer { try? FileManager.default.removeItem(at: file) }
		var opened = false
		let analyzer = TrackAnalyzer(url: file, opener: { url in
			opened = true
			return TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: [0, 0], rate: 44100, channels: 2, seekable: false))
		})
		let analysis = await TrackAnalysisCache.shared.analysis(for: file, analyzer: analyzer)
		XCTAssertNil(analysis)
		XCTAssertFalse(opened)
	}
}

private final class Counter: @unchecked Sendable {
	private let lock = NSLock()
	private var count = 0
	var value: Int {
		lock.lock()
		defer { lock.unlock() }
		return count
	}

	func increment() {
		lock.lock()
		count += 1
		lock.unlock()
	}
}

private func XCTUnwrapAsync<T>(_ value: @autoclosure () async throws -> T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
	let value = try await value()
	return try XCTUnwrap(value, file: file, line: line)
}
#endif
