//
//  LoudnessScannerTests.swift
//  CogAudioTests
//
//  The BS.1770-4 block meter, its gates, the true-peak meter and the
//  headless scan that feeds them, measured on signals of known loudness.
//

@testable import CogAudio
import XCTest

final class LoudnessScannerTests: XCTestCase {
	/// Feeds interleaved float at 48 kHz through a meter, stereo.
	private func measure(_ samples: [Float], channels: Int = 2) -> [Float] {
		let meter = LoudnessMeter(channels: channels, weights: LoudnessMeter.weights(for: 0, channels: channels))
		samples.withUnsafeBufferPointer { meter.feed($0, frames: samples.count / channels) }
		return meter.blocks
	}

	/// A 1 kHz sine at −20 dBFS on both channels: K-weighting is flat at
	/// 1 kHz, so every 400 ms block reads −20 LUFS (−23 a channel, +3 for
	/// two).
	func testBlockLoudnessOfAKnownSine() {
		let amplitude = Float(pow(10, -20.0 / 20))
		let samples = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		let blocks = measure(samples)
		XCTAssertGreaterThanOrEqual(blocks.count, 16)
		for (index, block) in blocks.enumerated() {
			XCTAssertEqual(block, -20, accuracy: 0.5, "block \(index)")
		}
		let integrated = try? XCTUnwrap(Loudness.integratedLoudness(of: blocks))
		XCTAssertEqual(integrated ?? .nan, -20, accuracy: 0.5)
	}

	/// The absolute and relative gates drop trailing silence: two seconds
	/// of −20 LUFS followed by two of nothing still integrate to −20.
	func testGatingDropsSilence() {
		let amplitude = Float(pow(10, -20.0 / 20))
		var samples = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		samples.append(contentsOf: repeatElement(0, count: 2 * 48000 * 2))
		let blocks = measure(samples)
		// The loud half passes the absolute gate, plus the filter's ringing
		// tail just after it; deep silence does not.
		XCTAssertEqual(blocks.filter { $0.isFinite && $0 > -70 }.count, 21)
		XCTAssertFalse(blocks.last!.isFinite && blocks.last! > -70)
		let integrated = try? XCTUnwrap(Loudness.integratedLoudness(of: blocks))
		XCTAssertEqual(integrated ?? .nan, -20, accuracy: 0.5)
		XCTAssertNil(Loudness.integratedLoudness(of: []))
		XCTAssertNil(Loudness.integratedLoudness(of: [-100, -.infinity]))
	}

	/// Album loudness: gating the concatenation of two tracks' blocks is
	/// the same as metering the two signals run together.
	func testAlbumLoudnessMergesBlocks() {
		let amplitude = Float(pow(10, -20.0 / 20))
		let first = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		let second = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		let merged = Loudness.integratedLoudness(of: measure(first) + measure(second))
		let together = Loudness.integratedLoudness(of: measure(first + second))
		XCTAssertEqual(try XCTUnwrap(merged), try XCTUnwrap(together), accuracy: 0.01)
	}

	/// The true-peak meter reads a smooth signal at its amplitude, and an
	/// Fs/2 square within the range its oversampling can produce. (A DC
	/// step overshoots: the oversampler rings at the stream's start.)
	func testTruePeak() {
		let smooth = TruePeakMeter(rate: 48000, channels: 2)
		var samples = TestSignal.sine(seconds: 1, rate: 48000, channels: 2, frequency: 100, amplitude: 0.5)
		samples.withUnsafeBufferPointer { smooth.feed($0, frames: 48000) }
		smooth.flush()
		XCTAssertEqual(smooth.peak, 0.5, accuracy: 0.01)

		let alternating = TruePeakMeter(rate: 48000, channels: 2)
		samples = (0..<(48000 * 2)).map { Float($0 % 2 == 0 ? 0.7 : -0.7) }
		samples.withUnsafeBufferPointer { alternating.feed($0, frames: 48000) }
		alternating.flush()
		XCTAssertGreaterThanOrEqual(alternating.peak, 0.7)
		XCTAssertLessThanOrEqual(alternating.peak, 1.0)
	}

	/// A whole scan of an in-memory track: the −20 LUFS sine wants +2 dB
	/// to reach the ReplayGain 2.0 reference.
	func testAScanOfAKnownTrack() throws {
		let amplitude = Float(pow(10, -20.0 / 20))
		let samples = TestSignal.sine(seconds: 4, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitude)
		let scan = TrackLoudnessScan(url: URL(fileURLWithPath: "/tmp/memory.wav"), opener: { url in
			TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: samples, rate: 48000, channels: 2, seekable: false))
		})
		let loudness = try scan.scan()
		let integrated = try XCTUnwrap(loudness.integratedLoudness)
		XCTAssertEqual(integrated, -20, accuracy: 0.5)
		XCTAssertEqual(Loudness.replayGain(integrated: integrated), 2, accuracy: 0.5)
		XCTAssertEqual(loudness.truePeak, amplitude, accuracy: 0.01)
	}

	/// A track nothing can open, and one too short for a single block.
	func testScanFailures() {
		let unopenable = TrackLoudnessScan(url: URL(fileURLWithPath: "/tmp/memory.wav"), opener: { _ in nil })
		XCTAssertThrowsError(try unopenable.scan()) { error in
			XCTAssertEqual(error as? TrackLoudnessScan.ScanError, .cannotOpen)
		}
		let short = TestSignal.sine(seconds: 0.2, rate: 48000, channels: 2, frequency: 1000, amplitude: 0.1)
		let tooShort = TrackLoudnessScan(url: URL(fileURLWithPath: "/tmp/memory.wav"), opener: { url in
			TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: short, rate: 48000, channels: 2, seekable: false))
		})
		XCTAssertThrowsError(try tooShort.scan()) { error in
			XCTAssertEqual(error as? TrackLoudnessScan.ScanError, .tooShort)
		}
	}
}
