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
	private var downmix: DownmixProcessor?
	private var downmixInput: (rate: Double, channels: Int)?
	private var interleaved: [Float] = []
	private var frames = 0.0
	private let lock = NSLock()
	private var cancelled = false
	/// The track's length at the blocks' rate, once the first is read; 0 if
	/// unknown, when the limit on reading stands in for it.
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
			guard state == .finished, !isCancelled, let format, frames > 0 else { return nil }
			return frames / format.sampleRate
		}
	}

	/// The next buffer, or nil at the end of the track, on a failure or once
	/// cancelled.
	func produce() -> AVReadOnlyAudioPCMBuffer? {
		guard state == .reading else { return nil }
		var buffer: AVAudioPCMBuffer?
		while buffer == nil, state == .reading {
			if isCancelled {
				state = .failed
				break
			}
			let step = reader.read { block in
				if expectedFrames == 0 {
					expectedFrames = block.totalFrames > 0 ? block.totalFrames : reader.unknownLengthLimit * block.rate
				}
				buffer = convert(block)
			}
			switch step {
			case .block: break
			case .reachedEnd, .ended: state = state == .failed ? .failed : .finished
			}
		}
		guard let buffer else {
			progress(1)
			return nil
		}
		frames += Double(buffer.frameLength)
		let now = Date()
		if now.timeIntervalSince(lastReport) >= Self.reportInterval, expectedFrames > 0 {
			lastReport = now
			progress(min(1, frames / expectedFrames))
		}
		return AVReadOnlyAudioPCMBuffer(unsafeRetaining: buffer)
	}

	/// The block as non-interleaved float, in mono or stereo: whatever the
	/// track holds beyond its front pair adds nothing to tempo, key or
	/// structure. The session's format is fixed by the first block; a track
	/// whose rate changes partway (a chained stream) is not analyzed.
	private func convert(_ block: TrackReader.Block) -> AVAudioPCMBuffer? {
		guard block.counted > 0 else { return nil }
		if format == nil {
			format = AVAudioFormat(standardFormatWithSampleRate: block.rate, channels: block.channels == 1 ? 1 : 2)
		}
		guard let format, format.sampleRate == block.rate else {
			NSLog("Not analyzing %@: its sample rate changes", reader.url.absoluteString)
			state = .failed
			return nil
		}
		let channels = Int(format.channelCount)
		let frames = block.counted
		guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
		      let output = buffer.floatChannelData else { return nil }
		buffer.frameLength = AVAudioFrameCount(frames)

		func deinterleave(_ source: UnsafeBufferPointer<Float>) {
			for channel in 0..<channels {
				let destination = output[channel]
				for frame in 0..<frames {
					destination[frame] = source[frame * channels + channel]
				}
			}
		}
		guard block.channels != channels else {
			deinterleave(block.samples)
			return buffer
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
			deinterleave(UnsafeBufferPointer(mixed))
		}
		return buffer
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
