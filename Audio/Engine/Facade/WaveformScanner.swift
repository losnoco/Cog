//
//  WaveformScanner.swift
//  CogAudio
//
//  Decodes a whole track apart from playback, folds it to mono and measures
//  each of the `Waveform`'s buckets, in segments at once where the decoder
//  can seek. Scans run one at a time; a cancelled one stops at its next
//  block.
//

import Accelerate
import Foundation

public final class WaveformScanner {
	// The seek bar waits on it, so not at utility priority, which playback
	// would starve.
	private static let queue = DispatchQueue(label: "org.cogx.cog.waveform", qos: .userInitiated)
	/// At most this many segments are read at once.
	private static let maximumSegments = 8
	/// Shorter tracks are not worth splitting.
	private static let shortestSplitSeconds = 20.0
	/// How often a scan in progress reports what it has so far.
	private static let progressInterval: TimeInterval = 0.1
	/// A track whose length is unknown is measured in blocks this long, and
	/// shrunk to the waveform's buckets at the end.
	private static let unknownLengthBlock = 1024

	public let url: URL
	/// Where a complete scan is kept, and read back instead of scanning.
	private let cacheFile: URL?
	private let cancelled = CancellationFlag()
	private let opener: TrackReader.Opener

	public convenience init(url: URL, cacheFile: URL? = nil) {
		self.init(url: url, cacheFile: cacheFile, opener: TrackReader.open)
	}

	/// Reads the track through `opener` rather than the plugins.
	init(url: URL, cacheFile: URL? = nil, opener: @escaping TrackReader.Opener) {
		self.url = url
		self.cacheFile = cacheFile
		self.opener = opener
	}

	/// Scans on the waveform queue. `progress` and then `completion` are
	/// called on the main queue, unless the scan is cancelled; `completion`
	/// gets nil if the track could not be read.
	public func start(progress: @escaping (Waveform) -> Void, completion: @escaping (Waveform?) -> Void) {
		Self.queue.async { [self] in
			guard !cancelled.isSet else { return }
			var result = cacheFile.flatMap(WaveformCache.read)
			if result == nil {
				result = scan { partial in
					DispatchQueue.main.async { [self] in
						if !cancelled.isSet { progress(partial) }
					}
				}
				if let result, let cacheFile, !cancelled.isSet {
					WaveformCache.write(result, to: cacheFile)
				}
			}
			DispatchQueue.main.async { [self] in
				if !cancelled.isSet { completion(result) }
			}
		}
	}

	public func cancel() {
		cancelled.set()
	}

	// MARK: - Decoding

	/// The whole track, read in segments at once where the decoder can seek
	/// to them (each segment by a decoder of its own), else from start to
	/// end. A synthesized format renders what comes before wherever it seeks
	/// to, so it is read from start to end.
	private func scan(progress: @escaping (Waveform) -> Void) -> Waveform? {
		guard WaveformCache.localFile(url) != nil, let first = opener(url) else { return nil }

		let track = first.properties
		let longEnough = track.rate > 0 && Double(track.totalFrames) >= track.rate * Self.shortestSplitSeconds
		let segments = track.seekable && !track.synthesized && longEnough ? min(max(ProcessInfo.processInfo.activeProcessorCount, 1), Self.maximumSegments) : 1

		let accumulator = Accumulator(progressive: track.totalFrames >= Waveform.bucketCount)
		let reporter = ProgressReporter(accumulator: accumulator, interval: Self.progressInterval, report: progress)

		guard segments > 1 else {
			read(first, into: accumulator, reporter: reporter)
			first.close()
			return cancelled.isSet ? nil : accumulator.finalWaveform()
		}

		let failed = CancellationFlag()
		DispatchQueue.concurrentPerform(iterations: segments) { segment in
			let start = track.totalFrames * segment / segments
			let end = segment == segments - 1 ? nil : track.totalFrames * (segment + 1) / segments
			guard let reader = segment == 0 ? first : opener(url) else { return failed.set() }
			defer { reader.close() }
			if start > 0 {
				let reached = reader.seek(to: start)
				// Short of the start would only overlap the segment before;
				// past it, or failed, would leave a gap.
				guard reached >= 0, reached <= start + Int(track.rate) / 10 else { return failed.set() }
			}
			reader.limit(to: end)
			// A segment that runs out before the next one begins finds the
			// track shorter than the decoder said, as a file cut short of the
			// length in its header is: the segments after it seek into
			// nothing, so it is read from start to end instead.
			if !read(reader, into: accumulator, reporter: reporter), end != nil {
				failed.set()
			}
		}
		guard !cancelled.isSet else { return nil }
		if failed.isSet {
			// A segment could not be read: start to end instead.
			guard let reader = opener(url) else { return nil }
			accumulator.reset()
			read(reader, into: accumulator, reporter: reporter)
			reader.close()
			guard !cancelled.isSet else { return nil }
		}
		return accumulator.finalWaveform()
	}

	/// Reads until the reader's end, or the end of the track, folding each
	/// block to mono into the accumulator. False if the decoder ran out
	/// first.
	@discardableResult
	private func read(_ reader: TrackReader, into accumulator: Accumulator, reporter: ProgressReporter) -> Bool {
		var downmix: DownmixProcessor?
		var downmixFormat: (rate: Double, channels: Int)?
		var mono: [Float] = []
		var framesPerBucket = 0.0

		while !cancelled.isSet {
			let step = reader.read { block in
				if framesPerBucket == 0 {
					framesPerBucket = accumulator.isProgressive ? block.totalFrames / Double(Waveform.bucketCount) : Double(Self.unknownLengthBlock)
				}
				let frames = block.frames
				if mono.count < frames {
					mono = [Float](repeating: 0, count: frames)
				}
				if block.channels > 1 {
					if downmix == nil || downmixFormat.map({ $0.rate != block.rate || $0.channels != block.channels }) ?? true {
						downmix = DownmixProcessor(inputFormat: TrackReader.floatFormat(rate: block.rate, channels: block.channels), inputConfig: block.channelConfig,
						                           andOutputFormat: TrackReader.floatFormat(rate: block.rate, channels: 1), outputConfig: UInt32(AudioChannelFrontCenter))
						downmixFormat = (block.rate, block.channels)
					}
					mono.withUnsafeMutableBufferPointer { output in
						downmix?.process(block.samples.baseAddress!, frameCount: frames, output: output.baseAddress!)
					}
				} else {
					mono.withUnsafeMutableBufferPointer { output in
						_ = output.initialize(from: block.samples)
					}
				}
				// Not past the segment's end, which the next segment reads.
				mono.withUnsafeBufferPointer { accumulator.add(UnsafeBufferPointer(rebasing: $0.prefix(block.counted)), at: Int(block.position), framesPerBucket: framesPerBucket) }
				reporter.tick()
			}
			switch step {
			case .block: continue
			case .reachedEnd: return true
			case .ended: return false
			}
		}
		return false
	}
}

// MARK: - Measuring

/// Gathers each bucket's extremes and power, from any thread. With the
/// length known, the buckets are the waveform's own; without it, short
/// blocks that are shrunk to fit at the end.
private final class Accumulator: @unchecked Sendable {
	let isProgressive: Bool
	private let lock = NSLock()
	private var minimum: [Float] = []
	private var maximum: [Float] = []
	private var power: [Double] = []
	private var counts: [Int] = []

	init(progressive: Bool) {
		isProgressive = progressive
		reset()
	}

	func reset() {
		lock.lock()
		defer { lock.unlock() }
		let count = isProgressive ? Waveform.bucketCount : 0
		minimum = [Float](repeating: 0, count: count)
		maximum = minimum
		power = [Double](repeating: 0, count: count)
		counts = [Int](repeating: 0, count: count)
	}

	/// Adds mono samples that begin `position` frames into the track.
	func add(_ samples: UnsafeBufferPointer<Float>, at position: Int, framesPerBucket: Double) {
		guard let base = samples.baseAddress, !samples.isEmpty else { return }
		lock.lock()
		defer { lock.unlock() }
		var offset = 0
		while offset < samples.count {
			let here = position + offset
			var bucket = Int(Double(here) / framesPerBucket)
			let bucketEnd: Int
			if isProgressive {
				bucket = min(bucket, Waveform.bucketCount - 1)
				bucketEnd = bucket == Waveform.bucketCount - 1 ? Int.max : Int((Double(bucket + 1) * framesPerBucket).rounded(.up))
			} else {
				while bucket >= minimum.count {
					minimum.append(0)
					maximum.append(0)
					power.append(0)
					counts.append(0)
				}
				bucketEnd = Int((Double(bucket + 1) * framesPerBucket).rounded(.up))
			}
			let length = max(1, min(samples.count - offset, bucketEnd - here))
			var low: Float = 0
			var high: Float = 0
			var squares: Float = 0
			vDSP_minv(base + offset, 1, &low, vDSP_Length(length))
			vDSP_maxv(base + offset, 1, &high, vDSP_Length(length))
			vDSP_svesq(base + offset, 1, &squares, vDSP_Length(length))
			minimum[bucket] = min(minimum[bucket], low)
			maximum[bucket] = max(maximum[bucket], high)
			power[bucket] += Double(squares)
			counts[bucket] += length
			offset += length
		}
	}

	/// The complete waveform, or nil if nothing was read: a decoder that
	/// failed at once has nothing to show, and should not be cached as a
	/// flat line.
	func finalWaveform() -> Waveform? {
		lock.lock()
		let read = counts.contains { $0 > 0 }
		lock.unlock()
		return read ? waveform(final: true) : nil
	}

	/// Past the last bucket read, at most this share of the waveform is
	/// filled in, for a track a little shorter than its stated length; a
	/// longer stretch, where a file was cut short of its header's length,
	/// has no sound to show.
	private static let fillableTail = Waveform.bucketCount / 100

	/// What has been gathered. Final, buckets nothing reached (where a
	/// segment fell a little short, or the track did) take their
	/// neighbour's values, so the waveform is whole; a long silent tail is
	/// left as silence.
	func waveform(final: Bool) -> Waveform {
		lock.lock()
		defer { lock.unlock() }
		var waveform = Waveform()
		let n = minimum.count
		guard n > 0 else { return waveform }
		if isProgressive {
			for i in 0..<n where counts[i] > 0 {
				waveform.minimum[i] = minimum[i]
				waveform.maximum[i] = maximum[i]
				waveform.rms[i] = Float((power[i] / Double(counts[i])).squareRoot())
				waveform.scanned[i] = true
			}
			if final, let firstScanned = waveform.scanned.firstIndex(of: true), let lastScanned = waveform.scanned.lastIndex(of: true) {
				let filled = n - 1 - lastScanned <= Self.fillableTail ? n : lastScanned + 1
				var source = firstScanned
				for i in filled..<n {
					waveform.scanned[i] = true
				}
				for i in 0..<filled {
					if waveform.scanned[i] {
						source = i
					} else {
						waveform.minimum[i] = waveform.minimum[source]
						waveform.maximum[i] = waveform.maximum[source]
						waveform.rms[i] = waveform.rms[source]
						waveform.scanned[i] = true
					}
				}
			}
			return waveform
		}
		guard final else { return waveform }
		// Shrink the blocks to the buckets, or stretch them if there are
		// fewer than buckets.
		for i in 0..<Waveform.bucketCount {
			let first = i * n / Waveform.bucketCount
			let last = max(first + 1, (i + 1) * n / Waveform.bucketCount)
			var low: Float = 0
			var high: Float = 0
			var sum: Double = 0
			var frames = 0
			for block in first..<min(last, n) {
				low = min(low, minimum[block])
				high = max(high, maximum[block])
				sum += power[block]
				frames += counts[block]
			}
			waveform.minimum[i] = low
			waveform.maximum[i] = high
			waveform.rms[i] = frames > 0 ? Float((sum / Double(frames)).squareRoot()) : 0
			waveform.scanned[i] = true
		}
		return waveform
	}
}

/// Reports what the accumulator has every so often, from whichever segment
/// gets there first.
private final class ProgressReporter: @unchecked Sendable {
	private let accumulator: Accumulator
	private let interval: TimeInterval
	private let report: (Waveform) -> Void
	private let lock = NSLock()
	private var last = Date()

	init(accumulator: Accumulator, interval: TimeInterval, report: @escaping (Waveform) -> Void) {
		self.accumulator = accumulator
		self.interval = interval
		self.report = report
	}

	func tick() {
		guard accumulator.isProgressive, lock.try() else { return }
		let now = Date()
		let due = now.timeIntervalSince(last) >= interval
		if due { last = now }
		lock.unlock()
		if due { report(accumulator.waveform(final: false)) }
	}
}

/// A flag set from one thread and read on another.
private final class CancellationFlag: @unchecked Sendable {
	private let lock = NSLock()
	private var value = false

	var isSet: Bool {
		lock.lock()
		defer { lock.unlock() }
		return value
	}

	func set() {
		lock.lock()
		value = true
		lock.unlock()
	}
}
