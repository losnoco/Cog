//
//  TrackReader.swift
//  CogAudio
//
//  Decodes a track apart from playback, through the plugins, into blocks of
//  interleaved 32-bit float. The waveform scanner and the track analyzer
//  read through it: it opens the track, converts what the decoder hands
//  over, counts frames at the rate the blocks come out at (DSD comes out
//  decimated) and stops at a segment's end or, for a track of unknown
//  length, after a limit.
//

import Foundation

final class TrackReader {
	/// What the decoder says of the track.
	struct Properties {
		/// The decoder's rate: DSD's is the 1-bit rate, not the blocks'.
		let rate: Double
		/// In the decoder's frames; 0 if unknown.
		let totalFrames: Int
		let lossless: Bool
		let seekable: Bool
		/// Rendered rather than decoded, as chiptunes are: seeking renders
		/// everything before the target.
		let synthesized: Bool
	}

	/// A converted block, valid only within the call that hands it over.
	struct Block {
		/// Interleaved, `frames` × `channels`.
		let samples: UnsafeBufferPointer<Float>
		let frames: Int
		/// How many of `frames` lie before the end the reader was given:
		/// the rest belong to the next segment.
		let counted: Int
		let channels: Int
		let channelConfig: UInt32
		let rate: Double
		/// Where the block begins, in frames at `rate`.
		let position: Double
		/// The track's length in frames at `rate`; 0 if unknown.
		let totalFrames: Double
	}

	enum Step {
		/// A block was handed over.
		case block
		/// The decoder ran out.
		case ended
		/// The end the reader was given has been reached.
		case reachedEnd
	}

	/// Opens a reader on a track; the default goes through the plugins.
	typealias Opener = (URL) -> TrackReader?

	/// Blocks are at most this many frames.
	static let blockFrames = 4096
	/// A track whose length is unknown is read for no longer than this, as
	/// a looping format can play forever.
	static let defaultUnknownLengthLimit: Double = 4 * 60 * 60

	let url: URL
	let properties: Properties
	var unknownLengthLimit = TrackReader.defaultUnknownLengthLimit

	private let source: CogSource?
	private let decoder: CogDecoder
	private let converter = ChunkList()
	private var start = 0
	private var end: Int?
	private var position = 0.0
	private var stop = Double.infinity
	private var started = false
	private var closed = false

	/// Opens the track through the plugins: nil if no plugin can.
	static func open(_ url: URL) -> TrackReader? {
		var opened: TrackReader?
		_ = call(url) {
			guard let source = AudioSource.audioSource(for: url), source.open(url) else { return }
			if let decoder = AudioDecoder.audioDecoder(for: source), decoder.open(source) {
				opened = TrackReader(url: url, source: source, decoder: decoder)
			}
		}
		return opened
	}

	/// Reads from a decoder that is already open, which the reader closes.
	init(url: URL, source: CogSource?, decoder: CogDecoder) {
		self.url = url
		self.source = source
		self.decoder = decoder
		var values: [AnyHashable: Any] = [:]
		_ = Self.call(url) { values = decoder.properties() ?? [:] }
		let encoding = values["encoding"] as? String
		properties = Properties(rate: (values["sampleRate"] as? NSNumber)?.doubleValue ?? 0,
		                        totalFrames: (values["totalFrames"] as? NSNumber)?.intValue ?? 0,
		                        lossless: encoding == "lossless",
		                        seekable: (values["seekable"] as? NSNumber)?.boolValue ?? false,
		                        synthesized: encoding == "synthesized")
	}

	deinit {
		close()
	}

	func close() {
		guard !closed else { return }
		closed = true
		_ = Self.call(url) { decoder.close() }
		withExtendedLifetime(source) {}
	}

	/// Seeks before the first block: the frame the decoder reached, as it
	/// counts them, or a negative number if it failed.
	func seek(to frame: Int) -> Int {
		var reached = -1
		_ = Self.call(url) { reached = decoder.seek(frame) }
		if reached >= 0 { start = reached }
		return reached
	}

	/// Stops at the decoder's frame `frame` rather than at the track's end.
	func limit(to frame: Int?) {
		end = frame
	}

	/// Decodes until one block can be handed to `body`, or there is none.
	func read(_ body: (Block) -> Void) -> Step {
		while true {
			if !converter.isEmpty() {
				let handed = autoreleasepool { () -> Bool in
					// The block's temporaries (the float chunk, its data) go per block: drained only per readAudio, a
					// decoder that hands over small chunks piled up the whole track here (hundreds of MB)
					let floats = converter.removeSamples(asFloat32: Self.blockFrames)
					let frames = floats.frameCount()
					guard frames > 0 else { return false }
					let format = floats.format
					let rate = format.mSampleRate
					let channels = Int(format.mChannelsPerFrame)
					let total = properties.totalFrames > 0 ? Double(properties.totalFrames) * scale(rate) : 0
					if !started {
						started = true
						position = Double(start) * scale(rate)
						if total > 0 {
							stop = end.map { Double($0) * scale(rate) } ?? total * 1.01 + rate
						} else {
							stop = unknownLengthLimit * rate
						}
					}
					let config = floats.channelConfig != 0 ? floats.channelConfig : AudioChunk.guessChannelConfig(UInt32(channels))
					let data = floats.removeSamples(frames)
					let counted = min(frames, max(0, Int((stop - position).rounded(.up))))
					data.withUnsafeBytes { raw in
						let samples = raw.bindMemory(to: Float.self)
						body(Block(samples: UnsafeBufferPointer(rebasing: samples.prefix(frames * channels)), frames: frames, counted: counted,
						           channels: channels, channelConfig: config, rate: rate, position: position, totalFrames: total))
					}
					position += Double(frames)
					return true
				}
				if handed { return position >= stop ? .reachedEnd : .block }
			}
			var chunk: AudioChunk?
			guard Self.call(url, { chunk = autoreleasepool { decoder.readAudio() } }), let chunk, chunk.frameCount() > 0 else {
				return .ended
			}
			chunk.lossless = properties.lossless
			converter.add(chunk)
		}
	}

	/// From the decoder's frames to the blocks'.
	private func scale(_ rate: Double) -> Double {
		properties.rate > 0 ? rate / properties.rate : 1
	}

	/// Runs a call into the plugins, which may raise an Objective-C
	/// exception; false if one did.
	static func call(_ url: URL, _ body: () -> Void) -> Bool {
		if let exception = CogCatchException(body) {
			NSLog("A plugin raised %@ reading %@: %@", exception.name.rawValue, url.absoluteString, exception.reason ?? "")
			return false
		}
		return true
	}

	static func floatFormat(rate: Double, channels: Int) -> AudioStreamBasicDescription {
		let bytesPerFrame = UInt32(MemoryLayout<Float>.size * channels)
		return AudioStreamBasicDescription(mSampleRate: rate, mFormatID: kAudioFormatLinearPCM,
		                                   mFormatFlags: kAudioFormatFlagsNativeFloatPacked,
		                                   mBytesPerPacket: bytesPerFrame, mFramesPerPacket: 1,
		                                   mBytesPerFrame: bytesPerFrame, mChannelsPerFrame: UInt32(channels),
		                                   mBitsPerChannel: 32, mReserved: 0)
	}
}
