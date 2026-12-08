//
//  TrackMap.swift
//  Cog
//
//  What the Track Map draws of a track's analysis: its sections, bars and
//  beats, key changes, where each instrument is heard and how loud it is,
//  as plain values in seconds. Made once per track, from an analysis that
//  only macOS 27 has, so that the drawing needs no availability checks.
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
	let lanes: [Lane]
	let loudnessTimes: [Float]
	/// Short-term, in LUFS.
	let loudness: [Float]
	let integratedLoudness: Float?

	/// The colors sections take, in turn: the Track Map's blocks and the
	/// waveform seek bar's shading. iOS's seek bar has the same, in
	/// iOS/App/ScrubbingSlider.swift.
	static let sectionRGB: [(red: Double, green: Double, blue: Double)] = [
		(0.36, 0.55, 0.95), (0.93, 0.55, 0.27), (0.45, 0.78, 0.47),
		(0.80, 0.45, 0.85), (0.95, 0.78, 0.30), (0.35, 0.78, 0.82),
	]

	/// The section the time falls in.
	func section(at time: Double) -> (start: Double, end: Double)? {
		sections.first { time >= $0.start && time < $0.end }
	}
}

#if canImport(MusicUnderstanding)
import MusicUnderstanding

@available(macOS 27, *)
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

/// Loads a track's analysis for what shows it, with the sandbox access a
/// track that is not playing needs.
enum TrackAnalysisLoader {
	#if canImport(MusicUnderstanding)
	@available(macOS 27, *)
	@MainActor static func load(_ url: URL) async -> TrackAnalysis? {
		// A track picked in the playlist may not be the one playing, whose
		// folder is open already.
		let access = url.isFileURL ? SandboxBroker.shared().beginFolderAccess(url) : nil
		defer { if let access { SandboxBroker.shared().endFolderAccess(access) } }
		return await TrackAnalysisCache.shared.analysis(for: url)
	}
	#endif
}
