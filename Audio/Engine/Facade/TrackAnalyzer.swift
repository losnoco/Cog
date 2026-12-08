//
//  TrackAnalyzer.swift
//  CogAudio
//
//  Runs Music Understanding over a track decoded through Cog's own plugins,
//  so that everything Cog plays can be analyzed, not only what AVFoundation
//  opens. Blocks are decoded as the session asks for them, one at a time on
//  the analysis queue, so a whole track is never held in memory. Analyses
//  run one at a time, in this process, on this device.
//

import Foundation

#if canImport(MusicUnderstanding)
import AVFAudio
import MusicUnderstanding

@available(macOS 27, iOS 27, *)
public final class TrackAnalyzer: @unchecked Sendable {
	/// The analysis is done once the whole track has been decoded, so it is
	/// kept to tracks of a sensible length: a looping format with no length
	/// is analyzed for its first half hour.
	static let unknownLengthLimit: Double = 30 * 60

	public let url: URL
	private let opener: TrackReader.Opener

	public convenience init(url: URL) {
		self.init(url: url, opener: TrackReader.open)
	}

	/// Reads the track through `opener` rather than the plugins.
	init(url: URL, opener: @escaping TrackReader.Opener) {
		self.url = url
		self.opener = opener
	}

	/// Analyzes the whole track, reporting how much of it has gone to the
	/// models so far (0 to 1, a few times a second, on the analysis queue).
	/// Nil if it could not be read, or the task was cancelled. Runs at once:
	/// `TrackAnalysisCache` keeps analyses to one at a time.
	public func analyze(for types: Set<AnalysisType> = TrackAnalyzer.allTypes,
	                    progress: @escaping @Sendable (Double) -> Void = { _ in }) async -> TrackAnalysis? {
		await run(types, progress: progress)
	}

	public static let allTypes: Set<AnalysisType> = [.rhythm, .key, .loudness, .pace, .structure, .instrumentActivity]

	private func run(_ types: Set<AnalysisType>, progress: @escaping @Sendable (Double) -> Void) async -> TrackAnalysis? {
		guard !Task.isCancelled, let reader = await TrackAnalysisFeed.queue.run({ self.opener(self.url) }) else { return nil }
		reader.unknownLengthLimit = Self.unknownLengthLimit
		let feed = TrackAnalysisFeed(reader: reader, progress: progress)
		let session = MusicUnderstandingSession(audioProvider: TrackAnalysisFeed.Buffers(feed: feed))
		do {
			let result = try await withTaskCancellationHandler {
				try await session.analyze(for: types)
			} onCancel: {
				feed.cancel()
				Task { await session.cancel() }
			}
			guard let duration = await feed.finish() else { return nil }
			return TrackAnalysis(duration: duration, result: result)
		} catch {
			_ = await feed.finish()
			if !(error is CancellationError) {
				NSLog("Could not analyze %@: %@", url.absoluteString, String(describing: error))
			}
			return nil
		}
	}
}

/// Hands the session one buffer at a time, decoded when it asks for it.
@available(macOS 27, iOS 27, *)
final class TrackAnalysisFeed: @unchecked Sendable {
	/// Decoding is not real-time work: utility, so playback is never starved.
	static let queue = SerialQueue(label: "org.cogx.cog.analysis", qos: .utility)

	/// The rate the models take. The session resamples to it itself, but its
	/// converter can spin forever on the way — a GSF track at 32.768 kHz,
	/// read in the 1024-frame blocks its decoder hands over, never finishes
	/// — so the feed resamples here, with soxr, and the session is given
	/// audio at the rate it wants.
	static let modelRate: Double = 24000
	/// Every buffer but the last is this many frames: a run of tiny buffers
	/// spins the session's converter the same way.
	static let bufferFrames = 4096

	struct Buffers: AsyncSequence {
		typealias Element = AVReadOnlyAudioPCMBuffer
		typealias Failure = Never
		let feed: TrackAnalysisFeed

		func makeAsyncIterator() -> Iterator {
			Iterator(feed: feed)
		}

		struct Iterator: AsyncIteratorProtocol {
			typealias Element = AVReadOnlyAudioPCMBuffer
			typealias Failure = Never
			let feed: TrackAnalysisFeed

			mutating func next() async -> AVReadOnlyAudioPCMBuffer? {
				let feed = feed
				return await TrackAnalysisFeed.queue.run { feed.produce() }
			}
		}
	}

	private enum State {
		case reading, finished, failed
	}

	// Touched only on the queue, but for `cancelled`.
	private let reader: TrackReader
	private var state = State.reading
	private var format: AVAudioFormat?
	private var inputRate = 0.0
	private var channels = 1
	private var downmix: DownmixProcessor?
	private var downmixInput: (rate: Double, channels: Int)?
	private var resampler: soxr_t?
	private var ratio = 1.0
	private var interleaved: [Float] = []
	/// Resampled audio, interleaved, waiting to fill a buffer.
	private var staging: [Float] = []
	private var frames = 0.0
	private let lock = NSLock()
	private var cancelled = false
	/// The track's length in the buffers' frames, once the first block is
	/// read; 0 if unknown, when the limit on reading stands in for it.
	private var expectedFrames = 0.0
	private let progress: @Sendable (Double) -> Void
	private var lastReport = Date.distantPast
	private static let reportInterval: TimeInterval = 0.25

	init(reader: TrackReader, progress: @escaping @Sendable (Double) -> Void) {
		self.reader = reader
		self.progress = progress
	}

	func cancel() {
		lock.lock()
		cancelled = true
		lock.unlock()
	}

	private var isCancelled: Bool {
		lock.lock()
		defer { lock.unlock() }
		return cancelled
	}

	/// Closes the track: how many seconds were analyzed, or nil if it was
	/// not read whole.
	func finish() async -> Double? {
		await Self.queue.run { [self] in
			reader.close()
			if let resampler {
				soxr_delete(resampler)
				self.resampler = nil
			}
			guard state == .finished, !isCancelled, frames > 0 else { return nil }
			return frames / Self.modelRate
		}
	}

	/// The next buffer, or nil at the end of the track, on a failure or once
	/// cancelled.
	func produce() -> AVReadOnlyAudioPCMBuffer? {
		guard state == .reading else { return nil }
		while staging.count < Self.bufferFrames * channels, state == .reading {
			if isCancelled {
				state = .failed
				break
			}
			let step = reader.read { block in
				if expectedFrames == 0 {
					let total = block.totalFrames > 0 ? block.totalFrames : reader.unknownLengthLimit * block.rate
					expectedFrames = total * Self.modelRate / block.rate
				}
				convert(block)
			}
			switch step {
			case .block: break
			case .reachedEnd, .ended:
				flush()
				state = state == .failed ? .failed : .finished
			}
		}
		let count = min(Self.bufferFrames, staging.count / channels)
		guard count > 0, let format,
		      let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
		      let output = buffer.floatChannelData else {
			progress(1)
			return nil
		}
		buffer.frameLength = AVAudioFrameCount(count)
		staging.withUnsafeBufferPointer { source in
			for channel in 0..<channels {
				let destination = output[channel]
				for frame in 0..<count {
					destination[frame] = source[frame * channels + channel]
				}
			}
		}
		staging.removeFirst(count * channels)
		frames += Double(count)
		let now = Date()
		if now.timeIntervalSince(lastReport) >= Self.reportInterval, expectedFrames > 0 {
			lastReport = now
			progress(min(1, frames / expectedFrames))
		}
		if staging.isEmpty, state != .reading { progress(1) }
		return AVReadOnlyAudioPCMBuffer(unsafeRetaining: buffer)
	}

	/// The block as non-interleaved float at the models' rate, in mono or
	/// stereo: whatever the track holds beyond its front pair adds nothing
	/// to tempo, key or structure. The session's format is fixed by the
	/// first block; a track whose rate changes partway (a chained stream)
	/// is not analyzed.
	private func convert(_ block: TrackReader.Block) {
		guard block.counted > 0 else { return }
		if format == nil {
			inputRate = block.rate
			channels = block.channels == 1 ? 1 : 2
			format = AVAudioFormat(standardFormatWithSampleRate: Self.modelRate, channels: AVAudioChannelCount(channels))
			configureResampler(for: block.rate)
		}
		guard block.rate == inputRate else {
			NSLog("Not analyzing %@: its sample rate changes", reader.url.absoluteString)
			state = .failed
			return
		}
		let frames = block.counted
		guard block.channels != channels else {
			resample(block.samples, count: frames)
			return
		}
		if downmix == nil || downmixInput.map({ $0.rate != block.rate || $0.channels != block.channels }) ?? true {
			downmix = DownmixProcessor(inputFormat: TrackReader.floatFormat(rate: block.rate, channels: block.channels), inputConfig: block.channelConfig,
			                           andOutputFormat: TrackReader.floatFormat(rate: block.rate, channels: channels),
			                           outputConfig: UInt32(channels == 1 ? AudioConfigMono : AudioConfigStereo))
			downmixInput = (block.rate, block.channels)
		}
		if interleaved.count < frames * channels {
			interleaved = [Float](repeating: 0, count: frames * channels)
		}
		interleaved.withUnsafeMutableBufferPointer { mixed in
			downmix?.process(block.samples.baseAddress!, frameCount: frames, output: mixed.baseAddress!)
			resample(UnsafeBufferPointer(mixed), count: frames)
		}
	}

	private func configureResampler(for rate: Double) {
		guard rate != Self.modelRate else { return }
		ratio = Self.modelRate / rate
		var error: soxr_error_t?
		var ioSpec = soxr_io_spec(SOXR_FLOAT32_I, SOXR_FLOAT32_I)
		var qualitySpec = soxr_quality_spec(UInt(SOXR_HQ), 0)
		var runtimeSpec = soxr_runtime_spec(0)
		resampler = soxr_create(rate, Self.modelRate, UInt32(channels), &error, &ioSpec, &qualitySpec, &runtimeSpec)
		if error != nil {
			resampler = nil
			state = .failed
		}
	}

	private func resample(_ input: UnsafeBufferPointer<Float>, count: Int) {
		let channels = channels
		guard let resampler else {
			staging.append(contentsOf: input.prefix(count * channels))
			return
		}
		var offset = 0
		while offset < count {
			let remaining = count - offset
			let capacity = Int((Double(remaining) * ratio).rounded(.up)) + Int(soxr_delay(resampler).rounded(.up)) + 64
			let start = staging.count
			staging.append(contentsOf: repeatElement(0, count: capacity * channels))
			var inputDone = 0
			var outputDone = 0
			staging.withUnsafeMutableBufferPointer { output in
				_ = soxr_process(resampler, input.baseAddress! + offset * channels, remaining, &inputDone, output.baseAddress! + start, capacity, &outputDone)
			}
			staging.removeLast((capacity - outputDone) * channels)
			offset += inputDone
			if inputDone == 0 && outputDone == 0 { break }
		}
	}

	/// What the resampler still holds once the track has been read whole.
	private func flush() {
		guard let resampler else { return }
		let channels = channels
		while true {
			let capacity = max(1024, Int(soxr_delay(resampler).rounded(.up)) + 64)
			let start = staging.count
			staging.append(contentsOf: repeatElement(0, count: capacity * channels))
			var inputDone = 0
			var outputDone = 0
			staging.withUnsafeMutableBufferPointer { output in
				_ = soxr_process(resampler, nil, 0, &inputDone, output.baseAddress! + start, capacity, &outputDone)
			}
			staging.removeLast((capacity - outputDone) * channels)
			if outputDone == 0 { break }
		}
	}
}

/// Lets one analysis run at a time: each is a whole track of decoding and
/// inference, and the next waits rather than competing with the first. A
/// wait is given up when its task is cancelled.
@available(macOS 27, iOS 27, *)
actor TrackAnalysisGate {
	static let shared = TrackAnalysisGate()

	private var busy = false
	private var waiting: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []

	/// True once it is this caller's turn, which ends with `leave()`; false
	/// if the task was cancelled first.
	func enter() async -> Bool {
		guard !Task.isCancelled else { return false }
		guard busy else {
			busy = true
			return true
		}
		let id = UUID()
		return await withTaskCancellationHandler {
			await withCheckedContinuation { continuation in
				waiting.append((id, continuation))
			}
		} onCancel: {
			Task { await self.giveUp(id) }
		}
	}

	func leave() {
		if waiting.isEmpty {
			busy = false
		} else {
			waiting.removeFirst().continuation.resume(returning: true)
		}
	}

	private func giveUp(_ id: UUID) {
		guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
		waiting.remove(at: index).continuation.resume(returning: false)
	}
}
#endif

/// A dispatch queue that async code can wait on.
final class SerialQueue: @unchecked Sendable {
	private let queue: DispatchQueue

	init(label: String, qos: DispatchQoS) {
		queue = DispatchQueue(label: label, qos: qos)
	}

	func run<T>(_ body: @escaping () -> T) async -> T {
		await withCheckedContinuation { continuation in
			queue.async { continuation.resume(returning: body()) }
		}
	}
}
