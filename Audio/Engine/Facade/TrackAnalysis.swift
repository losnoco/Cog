//
//  TrackAnalysis.swift
//  CogAudio
//
//  What Music Understanding found in a track: tempo, key, loudness, pace,
//  structure and instrument activity. Analysis is opt-in (see
//  `TrackAnalysisSettings`) and runs entirely on this device, with the models
//  that ship inside macOS and iOS: neither the audio nor the results leave it.
//
//  Kept in a form of its own rather than as the framework's result, whose
//  encoding carries raw model output and a CMTime per value: megabytes a
//  track. Times are seconds, packed as 32-bit floats.
//

import Foundation

#if canImport(MusicUnderstanding)
import CoreMedia
import MusicUnderstanding

@available(macOS 27, iOS 27, *)
public struct TrackAnalysis: Codable, Sendable {
	/// Raised when what is kept, or how, changes, so that older results are
	/// analyzed again rather than read back.
	static let currentVersion = 2
	/// Instrument activity is kept at this many values a second, the most of
	/// each span: the framework's 20 adds nothing a display can show.
	public static let activityRate: Double = 4

	public struct Span: Codable, Equatable, Sendable {
		public let start: Double
		public let duration: Double
		public var end: Double { start + duration }
	}

	public struct KeySpan: Codable, Equatable, Sendable {
		public let span: Span
		/// `KeyResult.Tonic` and `KeyResult.Mode`, by raw value.
		let tonic: String
		let mode: String
	}

	public struct PaceSpan: Codable, Equatable, Sendable {
		public let span: Span
		/// Events per minute.
		public let value: Double
	}

	let version: Int
	/// How much of the track was analyzed, in seconds.
	public let duration: Double

	public let beatsPerMinute: Float?
	/// Each beat and each bar's first beat, in seconds.
	public let beats: PackedFloats
	public let bars: PackedFloats

	public let keys: [KeySpan]

	/// Integrated loudness over the whole track, in LUFS.
	public let integratedLoudness: Float?
	/// As the framework gives it, in dB.
	public let peakLoudness: Float?
	/// Short-term loudness (3 s windows), in LUFS, at the times given.
	public let shortTermTimes: PackedFloats
	public let shortTermLoudness: PackedFloats

	public let pace: [PaceSpan]

	public let sections: [Span]
	public let segments: [Span]
	public let phrases: [Span]

	/// Where each instrument is heard, by `Instrument.rawValue`.
	let instrumentRanges: [String: [Span]]
	/// How much each is heard, 0 to 1, at `activityRate` from the start.
	let instrumentActivity: [String: PackedFloats]
	/// Whether instrument activity was analyzed at all.
	let analyzedInstruments: Bool

	init(duration: Double, result: MusicUnderstandingSession.SessionResult) {
		version = Self.currentVersion
		self.duration = duration

		beatsPerMinute = result.rhythm?.beatsPerMinute
		beats = PackedFloats(result.rhythm?.beats.map(\.seconds) ?? [])
		bars = PackedFloats(result.rhythm?.bars.map(\.seconds) ?? [])

		keys = result.key?.ranges.map { KeySpan(span: Span($0.range), tonic: $0.value.tonic.rawValue, mode: $0.value.mode.rawValue) } ?? []

		integratedLoudness = result.loudness?.integrated.value
		peakLoudness = result.loudness?.peak.value
		shortTermTimes = PackedFloats(result.loudness?.shortTerm.map(\.time.seconds) ?? [])
		shortTermLoudness = PackedFloats(result.loudness?.shortTerm.map { Double($0.value) } ?? [])

		pace = result.pace?.ranges.map { PaceSpan(span: Span($0.range), value: $0.value) } ?? []

		sections = result.structure?.sections.map(Span.init) ?? []
		segments = result.structure?.segments.map(Span.init) ?? []
		phrases = result.structure?.phrases.map(Span.init) ?? []

		let instruments = result.instrumentActivity
		analyzedInstruments = instruments != nil
		var ranges: [String: [Span]] = [:]
		for (instrument, spans) in instruments?.ranges ?? [:] {
			ranges[instrument.rawValue] = spans.map(Span.init)
		}
		instrumentRanges = ranges
		var activity: [String: PackedFloats] = [:]
		let slots = Int((duration * Self.activityRate).rounded(.up))
		for (instrument, samples) in instruments?.activity ?? [:] where slots > 0 {
			var pooled = [Float](repeating: 0, count: slots)
			for sample in samples {
				let slot = min(slots - 1, max(0, Int(sample.time.seconds * Self.activityRate)))
				pooled[slot] = max(pooled[slot], sample.value)
			}
			activity[instrument.rawValue] = PackedFloats(pooled)
		}
		instrumentActivity = activity
	}

	// MARK: - For showing

	/// The key that holds for most of the track.
	public var key: (tonic: KeyResult.Tonic, mode: KeyResult.Mode)? {
		var time: [String: (tonic: String, mode: String, seconds: Double)] = [:]
		for key in keys {
			time[key.tonic + " " + key.mode, default: (key.tonic, key.mode, 0)].seconds += key.span.duration
		}
		guard let most = time.values.max(by: { $0.seconds < $1.seconds }),
		      let tonic = KeyResult.Tonic(rawValue: most.tonic), let mode = KeyResult.Mode(rawValue: most.mode) else { return nil }
		return (tonic, mode)
	}

	/// A key spelled for showing: the letter (C to B), which each app names
	/// in its own language (Do to Si in Spanish), and its sharp or flat.
	public struct KeyName: Equatable, Sendable {
		public let letter: String
		/// "♯", "♭" or "".
		public let accidental: String
		public let isMinor: Bool
	}

	/// The key that holds for most of the track, spelled.
	public var keyName: KeyName? {
		key.map { Self.spell($0.tonic, $0.mode) }
	}

	/// One span's key, spelled.
	public func keyName(of span: KeySpan) -> KeyName? {
		guard let tonic = KeyResult.Tonic(rawValue: span.tonic), let mode = KeyResult.Mode(rawValue: span.mode) else { return nil }
		return Self.spell(tonic, mode)
	}

	private static func spell(_ tonic: KeyResult.Tonic, _ mode: KeyResult.Mode) -> KeyName {
		let spelling: (String, String)
		switch tonic {
		case .aFlat: spelling = ("A", "♭")
		case .a: spelling = ("A", "")
		case .aSharp: spelling = ("A", "♯")
		case .bFlat: spelling = ("B", "♭")
		case .b: spelling = ("B", "")
		case .c: spelling = ("C", "")
		case .cSharp: spelling = ("C", "♯")
		case .dFlat: spelling = ("D", "♭")
		case .d: spelling = ("D", "")
		case .dSharp: spelling = ("D", "♯")
		case .eFlat: spelling = ("E", "♭")
		case .e: spelling = ("E", "")
		case .f: spelling = ("F", "")
		case .fSharp: spelling = ("F", "♯")
		case .gFlat: spelling = ("G", "♭")
		case .g: spelling = ("G", "")
		case .gSharp: spelling = ("G", "♯")
		}
		return KeyName(letter: spelling.0, accidental: spelling.1, isMinor: mode == .minor)
	}

	/// Where the instrument is heard.
	public func ranges(of instrument: InstrumentActivityResult.Instrument) -> [Span] {
		instrumentRanges[instrument.rawValue] ?? []
	}

	/// How much the instrument is heard, 0 to 1, at `activityRate`.
	public func activity(of instrument: InstrumentActivityResult.Instrument) -> [Float] {
		instrumentActivity[instrument.rawValue]?.values ?? []
	}

	/// The instruments heard for a good part of the track (a tenth of it or
	/// more), vocals first: what tells an instrumental from a song. "Other"
	/// says nothing worth showing.
	public var prominentInstruments: [InstrumentActivityResult.Instrument] {
		guard duration > 0 else { return [] }
		return [.vocal, .drum, .bass].filter { instrument in
			ranges(of: instrument).reduce(0) { $0 + $1.duration } >= duration / 10
		}
	}

	/// Whether the track has vocals, if instrument activity was analyzed.
	public var hasVocals: Bool? {
		analyzedInstruments ? prominentInstruments.contains(.vocal) : nil
	}

	/// The gain that brings the track to the ReplayGain 2 reference of
	/// −18 LUFS, in dB.
	public var replayGain: Float? {
		integratedLoudness.flatMap { $0.isFinite ? -18 - $0 : nil }
	}
}

@available(macOS 27, iOS 27, *)
extension TrackAnalysis.Span {
	init(_ range: CMTimeRange) {
		start = range.start.seconds
		duration = range.duration.seconds
	}
}

#endif

/// 32-bit floats, encoded as one block of data rather than an array of
/// numbers: a fifth of the size in a property list.
public struct PackedFloats: Codable, Equatable, Sendable {
	public let values: [Float]

	public init(_ values: [Float]) {
		self.values = values
	}

	public init(_ values: [Double]) {
		self.values = values.map { Float($0) }
	}

	public init(from decoder: Decoder) throws {
		let data = try decoder.singleValueContainer().decode(Data.self)
		values = data.withUnsafeBytes { raw in
			raw.bindMemory(to: UInt32.self).map { Float(bitPattern: UInt32(littleEndian: $0)) }
		}
	}

	public func encode(to encoder: Encoder) throws {
		var data = Data(capacity: values.count * 4)
		for value in values {
			withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
		}
		var container = encoder.singleValueContainer()
		try container.encode(data)
	}
}
