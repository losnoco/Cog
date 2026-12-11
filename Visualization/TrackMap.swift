//
//  TrackMap.swift
//  Cog
//
//  What the Track Map draws of a track's analysis: its sections, bars and
//  beats, key changes, where each instrument is heard and how loud it is,
//  as plain values in seconds. Made once per track, from an analysis that
//  only macOS 27 and iOS 27 have, so that the drawing needs no availability
//  checks. Shared with iOS.
//

import CogAudio
import Foundation

struct TrackMap {
	struct Lane {
		enum Kind: CaseIterable {
			case vocals, drums, bass, other
		}

		let kind: Kind
		/// How much the instrument is heard, 0 to 1, `rate` values a second.
		let activity: [Float]
		let rate: Double
	}

	struct KeyChange {
		let time: Double
		let name: String
	}

	let duration: Double
	/// Start and end of each section, in order.
	let sections: [(start: Double, end: Double)]
	/// Where each segment begins: finer divisions within the sections.
	let segmentStarts: [Double]
	let bars: [Double]
	let beats: [Double]
	let keyChanges: [KeyChange]
	private(set) var lanes: [Lane]
	private(set) var loudnessTimes: [Float]
	/// Short-term, in LUFS.
	private(set) var loudness: [Float]
	private(set) var integratedLoudness: Float?

	/// The colors sections take, in turn: the Track Map's blocks and the
	/// waveform seek bar's shading. iOS's seek bar has the same, in
	/// iOS/App/ScrubbingSlider.swift.
	static let sectionRGB: [(red: Double, green: Double, blue: Double)] = [
		(0.36, 0.55, 0.95), (0.93, 0.55, 0.27), (0.45, 0.78, 0.47),
		(0.80, 0.45, 0.85), (0.95, 0.78, 0.30), (0.35, 0.78, 0.82),
	]

	/// The map without the lanes of the kinds given.
	func hidingLanes(_ hidden: Set<Lane.Kind>) -> TrackMap {
		guard !hidden.isEmpty else { return self }
		var map = self
		map.lanes = lanes.filter { !hidden.contains($0.kind) }
		return map
	}

	/// The map without its loudness curve.
	func hidingLoudness() -> TrackMap {
		var map = self
		map.loudnessTimes = []
		map.loudness = []
		map.integratedLoudness = nil
		return map
	}

	/// The section the time falls in.
	func section(at time: Double) -> (start: Double, end: Double)? {
		sections.first { time >= $0.start && time < $0.end }
	}
}

/// What the Track Map shows of the instrument lanes and the loudness: all,
/// until some is turned off from its context menu or in settings. What is
/// turned off gives its room to the rest.
enum TrackMapSettings {
	/// The lane kinds turned off, by name, separated by commas.
	static let hiddenLanesKey = "trackMapHiddenLanes"
	static let showsLoudnessKey = "trackMapShowsLoudness"

	private static func name(_ kind: TrackMap.Lane.Kind) -> String {
		switch kind {
		case .vocals: return "vocals"
		case .drums: return "drums"
		case .bass: return "bass"
		case .other: return "other"
		}
	}

	static func hidden(in stored: String) -> Set<TrackMap.Lane.Kind> {
		let names = Set(stored.split(separator: ",").map(String.init))
		return Set(TrackMap.Lane.Kind.allCases.filter { names.contains(name($0)) })
	}

	/// `stored` with the kind shown or hidden.
	static func setting(_ kind: TrackMap.Lane.Kind, shown: Bool, in stored: String) -> String {
		var hidden = hidden(in: stored)
		if shown { hidden.remove(kind) } else { hidden.insert(kind) }
		return TrackMap.Lane.Kind.allCases.filter { hidden.contains($0) }.map(name).joined(separator: ",")
	}
}

#if canImport(MusicUnderstanding)
import MusicUnderstanding

@available(macOS 27, iOS 27, *)
extension TrackMap {
	init(_ analysis: TrackAnalysis) {
		duration = analysis.duration
		sections = analysis.sections.map { ($0.start, $0.end) }
		segmentStarts = analysis.segments.map(\.start)
		bars = analysis.bars.values.map(Double.init)
		beats = analysis.beats.values.map(Double.init)

		// Each span whose key differs from the one before.
		var changes: [KeyChange] = []
		var last: String?
		for span in analysis.keys.sorted(by: { $0.span.start < $1.span.start }) {
			guard let name = analysis.keyName(of: span) else { continue }
			let text = MusicalKeyText.string(name)
			if text != last {
				changes.append(KeyChange(time: span.span.start, name: text))
				last = text
			}
		}
		keyChanges = changes

		let instruments: [(Lane.Kind, InstrumentActivityResult.Instrument)] = [(.vocals, .vocal), (.drums, .drum), (.bass, .bass), (.other, .other)]
		lanes = instruments.compactMap { kind, instrument in
			let activity = analysis.activity(of: instrument)
			return activity.isEmpty ? nil : Lane(kind: kind, activity: activity, rate: TrackAnalysis.activityRate)
		}

		loudnessTimes = analysis.shortTermTimes.values
		loudness = analysis.shortTermLoudness.values
		integratedLoudness = analysis.integratedLoudness
	}
}
#endif

/// A key's name, as "C♯ minor", or "Do♯ menor" in Spanish.
enum MusicalKeyText {
	#if canImport(MusicUnderstanding)
	@available(macOS 27, iOS 27, *)
	static func string(_ name: TrackAnalysis.KeyName) -> String {
		let note = noteName(name.letter) + name.accidental
		let format = name.isMinor ? NSLocalizedString("%@ minor", comment: "A minor key, as C♯ minor") : NSLocalizedString("%@ major", comment: "A major key, as C major")
		return String(format: format, note)
	}
	#endif

	private static func noteName(_ letter: String) -> String {
		switch letter {
		case "A": return NSLocalizedString("NoteA", comment: "The note A")
		case "B": return NSLocalizedString("NoteB", comment: "The note B")
		case "C": return NSLocalizedString("NoteC", comment: "The note C")
		case "D": return NSLocalizedString("NoteD", comment: "The note D")
		case "E": return NSLocalizedString("NoteE", comment: "The note E")
		case "F": return NSLocalizedString("NoteF", comment: "The note F")
		case "G": return NSLocalizedString("NoteG", comment: "The note G")
		default: return letter
		}
	}
}
