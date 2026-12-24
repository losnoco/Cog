//
//  LoudnessScanner.swift
//  CogAudio
//
//  EBU R128 / ITU-R BS.1770-4 loudness measurement over tracks decoded
//  through Cog's own plugins, for writing ReplayGain 2.0 tags (−18 LUFS
//  reference). The K-weighted block meter runs at 48 kHz, so anything at
//  another rate is resampled with soxr first; the true-peak meter 4×
//  oversamples the stream it is given. Album loudness is the gated
//  integration over the concatenation of the tracks' block loudnesses.
//

import Foundation

/// One track's measurement.
public struct TrackLoudness {
	/// Ungated 400 ms block loudnesses, in LUFS, 100 ms apart.
	public var blocks: [Float]
	/// True peak, linear; at least the sample peak.
	public var truePeak: Float
	/// BS.1770-4 gated loudness of the whole track, or nil if too short.
	public var integratedLoudness: Float? { Loudness.integratedLoudness(of: blocks) }
}

public enum Loudness {
	/// ReplayGain 2.0's reference level, in LUFS.
	public static let referenceLoudness: Float = -18

	/// Two-gate integrated loudness (BS.1770-4) over block loudnesses; nil
	/// if none survive the gates. Album loudness is this over the
	/// concatenation of every track's blocks.
	public static func integratedLoudness(of blocks: [Float]) -> Float? {
		/// Block loudness L is −0.691 + 10·log10 z, so z = 10^((L+0.691)/10).
		func power(_ loudness: Float) -> Double {
			pow(10, (Double(loudness) + 0.691) / 10)
		}
		// Absolute gate: −70 LUFS.
		var survivors = blocks.filter { $0.isFinite && $0 > -70 }
		guard !survivors.isEmpty else { return nil }
		// Relative gate: 10 dB below the absolutely-gated mean.
		let gated = survivors.reduce(0) { $0 + power($1) } / Double(survivors.count)
		let threshold = Float(-0.691 + 10 * log10(gated)) - 10
		survivors = survivors.filter { $0 > threshold }
		guard !survivors.isEmpty else { return nil }
		let mean = survivors.reduce(0) { $0 + power($1) } / Double(survivors.count)
		return Float(-0.691 + 10 * log10(mean))
	}

	/// The gain in dB that brings `integrated` to the ReplayGain reference.
	public static func replayGain(integrated: Float) -> Float { referenceLoudness - integrated }
}

/// Scans one track headlessly through the plugins, synchronously; callers
/// put it on a queue of their own.
public final class TrackLoudnessScan {
	public enum ScanError: Error {
		case cannotOpen
		/// Shorter than one 400 ms block.
		case tooShort
	}

	private let url: URL
	private let opener: TrackReader.Opener

	public convenience init(url: URL) {
		self.init(url: url, opener: TrackReader.open)
	}

	/// Reads the track through `opener` rather than the plugins.
	init(url: URL, opener: @escaping TrackReader.Opener) {
		self.url = url
		self.opener = opener
	}

	/// Measures the whole track, reporting how much of it has been read
	/// (0 to 1) as it goes, on the calling thread.
	public func scan(progress: @escaping @Sendable (Double) -> Void = { _ in }) throws -> TrackLoudness {
		guard let reader = opener(url) else { throw ScanError.cannotOpen }
		defer { reader.close() }
		var meter: LoudnessMeter?
		var peakMeter: TruePeakMeter?
		var resampler: SoxrResampler?
		var scratch: [Float] = []
		var inputRate = 0.0
		var channels = 0
		var step = TrackReader.Step.block
		while step == .block {
			step = reader.read { block in
				guard block.counted > 0 else { return }
				if block.totalFrames > 0 {
					progress(min(1, max(0, block.position / block.totalFrames)))
				}
				if meter == nil {
					inputRate = block.rate
					channels = block.channels
					meter = LoudnessMeter(channels: channels, weights: LoudnessMeter.weights(for: block.channelConfig, channels: channels))
					peakMeter = TruePeakMeter(rate: block.rate, channels: channels)
					resampler = SoxrResampler(inputRate: block.rate, outputRate: LoudnessMeter.rate, channels: channels)
				}
				// A stream whose format changes partway (a chained file) is
				// measured as far as it held; it could not be tagged anyway.
				guard block.rate == inputRate, block.channels == channels else { return }
				peakMeter?.feed(block.samples, frames: block.counted)
				if let resampler {
					let count = resampler.process(block.samples, frames: block.counted, into: &scratch)
					scratch.withUnsafeBufferPointer { meter?.feed($0, frames: count) }
				} else {
					meter?.feed(block.samples, frames: block.counted)
				}
			}
		}
		if let resampler {
			let count = resampler.flush(into: &scratch)
			scratch.withUnsafeBufferPointer { meter?.feed($0, frames: count) }
		}
		peakMeter?.flush()
		guard let meter, !meter.blocks.isEmpty else {
			throw meter == nil ? ScanError.cannotOpen : ScanError.tooShort
		}
		progress(1)
		return TrackLoudness(blocks: meter.blocks, truePeak: peakMeter?.peak ?? 0)
	}
}

/// A one-way soxr conversion between two rates, interleaved float. Nil if
/// the rates match (nothing to do) or soxr refused.
final class SoxrResampler {
	let channels: Int
	private let ratio: Double
	private var resampler: soxr_t

	init?(inputRate: Double, outputRate: Double, channels: Int) {
		guard inputRate != outputRate else { return nil }
		var error: soxr_error_t?
		var ioSpec = soxr_io_spec(SOXR_FLOAT32_I, SOXR_FLOAT32_I)
		var qualitySpec = soxr_quality_spec(UInt(SOXR_VHQ), 0)
		var runtimeSpec = soxr_runtime_spec(0)
		guard let created = soxr_create(inputRate, outputRate, UInt32(channels), &error, &ioSpec, &qualitySpec, &runtimeSpec), error == nil else {
			return nil
		}
		resampler = created
		ratio = outputRate / inputRate
		self.channels = channels
	}

	deinit {
		soxr_delete(resampler)
	}

	/// Resamples `frames` interleaved frames into `output` (replacing what
	/// it held); how many frames came out.
	func process(_ input: UnsafeBufferPointer<Float>, frames: Int, into output: inout [Float]) -> Int {
		var offset = 0
		output.removeAll(keepingCapacity: true)
		while offset < frames {
			let remaining = frames - offset
			let capacity = Int((Double(remaining) * ratio).rounded(.up)) + Int(soxr_delay(resampler).rounded(.up)) + 64
			let start = output.count
			output.append(contentsOf: repeatElement(0, count: capacity * channels))
			var inputDone = 0
			var outputDone = 0
			output.withUnsafeMutableBufferPointer { buffer in
				_ = soxr_process(resampler, input.baseAddress! + offset * channels, remaining, &inputDone, buffer.baseAddress! + start, capacity, &outputDone)
			}
			output.removeLast((capacity - outputDone) * channels)
			offset += inputDone
			if inputDone == 0 && outputDone == 0 { break }
		}
		return output.count / channels
	}

	/// What the resampler still holds once the stream has ended.
	func flush(into output: inout [Float]) -> Int {
		output.removeAll(keepingCapacity: true)
		while true {
			let capacity = max(1024, Int(soxr_delay(resampler).rounded(.up)) + 64)
			let start = output.count
			output.append(contentsOf: repeatElement(0, count: capacity * channels))
			var inputDone = 0
			var outputDone = 0
			output.withUnsafeMutableBufferPointer { buffer in
				_ = soxr_process(resampler, nil, 0, &inputDone, buffer.baseAddress! + start, capacity, &outputDone)
			}
			output.removeLast((capacity - outputDone) * channels)
			if outputDone == 0 { break }
		}
		return output.count / channels
	}
}

/// K-weighted block loudness at 48 kHz (BS.1770-4), interleaved float in.
/// Blocks are 400 ms, emitted every 100 ms once the first is full.
final class LoudnessMeter {
	static let rate: Double = 48000
	static let blockFrames = 19_200
	static let stepFrames = 4_800

	/// The BS.1770-4 coefficients for 48 kHz, normalized to a0 = 1.
	private static let shelfB: (Float, Float, Float) = (1.53512485958697, -2.69169618940638, 1.19839281085285)
	private static let shelfA: (Float, Float) = (-1.69065929318241, 0.73248077421585)
	private static let highPassB: (Float, Float, Float) = (1, -2, 1)
	private static let highPassA: (Float, Float) = (-1.99004745483398, 0.99007225036621)

	/// One channel's weighting G in the block sum, from the Cog channel
	/// bitmask (`AudioChunk.h`); an empty or unrecognizable mask falls back
	/// to the channel count.
	static func weights(for config: UInt32, channels: Int) -> [Float] {
		var weights: [Float] = []
		var bits = config
		while bits != 0 && weights.count < channels {
			let bit = bits & (~bits + 1)
			weights.append(weight(forBit: bit))
			bits &= ~bit
		}
		if weights.count == channels, channels > 0 { return weights }
		switch channels {
		case 1:
			return [1]
		case 2:
			return [1, 1]
		case 6:
			// L R C LFE Ls Rs
			return [1, 1, 1, 0, 1.41, 1.41]
		default:
			return [Float](repeating: 1, count: max(channels, 1))
		}
	}

	private static func weight(forBit bit: UInt32) -> Float {
		switch bit {
		case UInt32(AudioChannelLFE):
			return 0
		case UInt32(AudioChannelBackLeft), UInt32(AudioChannelBackRight),
		     UInt32(AudioChannelSideLeft), UInt32(AudioChannelSideRight):
			return 1.41
		default:
			return 1
		}
	}

	private struct Biquad {
		let b0: Float, b1: Float, b2: Float, a1: Float, a2: Float
		var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0

		init(b: (Float, Float, Float), a: (Float, Float)) {
			(b0, b1, b2) = b
			(a1, a2) = a
		}

		mutating func process(_ x: Float) -> Float {
			let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
			x2 = x1
			x1 = x
			y2 = y1
			y1 = y
			return y
		}
	}

	let channels: Int
	private let weights: [Float]
	/// Per channel, the shelf then the high pass.
	private var filters: [(Biquad, Biquad)]
	/// The last full block's filtered samples, interleaved, wrapping.
	private var ring: [Float]
	private var write = 0
	private var totalFrames = 0
	private var framesSinceBlock = 0
	/// Block loudnesses so far, LUFS.
	private(set) var blocks: [Float] = []

	init(channels: Int, weights: [Float]) {
		self.channels = channels
		self.weights = weights
		filters = (0..<channels).map { _ in
			(Biquad(b: Self.shelfB, a: Self.shelfA), Biquad(b: Self.highPassB, a: Self.highPassA))
		}
		ring = [Float](repeating: 0, count: Self.blockFrames * channels)
		// The first block is emitted the moment it is full.
		framesSinceBlock = Self.stepFrames
	}

	/// Feeds `frames` interleaved frames at 48 kHz. Blocks are measured as
	/// their step boundary is written past, so a call may span any number
	/// of them.
	func feed(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
		var offset = 0
		while offset < frames || framesSinceBlock >= Self.stepFrames {
			if framesSinceBlock >= Self.stepFrames {
				if totalFrames >= Self.blockFrames {
					blocks.append(measureBlock())
				}
				framesSinceBlock -= Self.stepFrames
				continue
			}
			let count = min(frames - offset, Self.stepFrames - framesSinceBlock)
			for frame in offset..<(offset + count) {
				for channel in 0..<channels {
					let sample = samples[frame * channels + channel]
					let shelved = filters[channel].0.process(sample)
					ring[write * channels + channel] = filters[channel].1.process(shelved)
				}
				write += 1
				if write == Self.blockFrames { write = 0 }
			}
			offset += count
			totalFrames += count
			framesSinceBlock += count
		}
	}

	/// The loudness of the block ending at the write position.
	private func measureBlock() -> Float {
		var sum = 0.0
		for channel in 0..<channels {
			guard weights[channel] != 0 else { continue }
			var square = 0.0
			var index = write
			for _ in 0..<Self.blockFrames {
				let sample = Double(ring[index * channels + channel])
				square += sample * sample
				index += 1
				if index == Self.blockFrames { index = 0 }
			}
			sum += Double(weights[channel]) * square / Double(Self.blockFrames)
		}
		guard sum > 0 else { return -.infinity }
		return Float(-0.691 + 10 * log10(sum))
	}
}

/// The true peak (BS.1770-4 annex 2, approximated by 4× soxr
/// oversampling): the largest |sample| of the oversampled stream.
final class TruePeakMeter {
	let channels: Int
	private let resampler: SoxrResampler?
	private var scratch: [Float] = []
	private(set) var peak: Float = 0

	init(rate: Double, channels: Int) {
		self.channels = channels
		resampler = SoxrResampler(inputRate: rate, outputRate: rate * 4, channels: channels)
	}

	/// Feeds `frames` interleaved frames at the meter's input rate.
	func feed(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
		if let resampler {
			let count = resampler.process(samples, frames: frames, into: &scratch)
			scratch.withUnsafeBufferPointer { update($0, frames: count) }
		} else {
			update(samples, frames: frames)
		}
	}

	/// What the oversampler still holds once the stream has ended.
	func flush() {
		guard let resampler else { return }
		let count = resampler.flush(into: &scratch)
		scratch.withUnsafeBufferPointer { update($0, frames: count) }
	}

	private func update(_ samples: UnsafeBufferPointer<Float>, frames: Int) {
		for index in 0..<frames * channels {
			peak = max(peak, abs(samples[index]))
		}
	}
}
