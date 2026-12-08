//
//  TrackAnalysis.swift
//  CogAudio
//
//  What Music Understanding found in a track: tempo, key, loudness, pace,
//  structure and instrument activity. Analysis is opt-in (see
//  `TrackAnalysisSettings`) and runs entirely on this device, with the models
//  that ship inside macOS and iOS: neither the audio nor the results leave it.
//

import Foundation

#if canImport(MusicUnderstanding)
import CoreMedia
import MusicUnderstanding

@available(macOS 27, iOS 27, *)
public struct TrackAnalysis: Codable, Sendable {
	/// Raised when what is analyzed, or how, changes, so that older results
	/// are analyzed again rather than read back.
	static let currentVersion = 1

	let version: Int
	/// How much of the track was analyzed, in seconds.
	public let duration: Double
	public let result: MusicUnderstandingSession.SessionResult

	init(duration: Double, result: MusicUnderstandingSession.SessionResult) {
		version = Self.currentVersion
		self.duration = duration
		self.result = result
	}

	public var beatsPerMinute: Float? {
		result.rhythm?.beatsPerMinute
	}

	/// The key that holds for most of the track.
	public var key: KeyResult.KeySignature? {
		guard let ranges = result.key?.ranges, !ranges.isEmpty else { return nil }
		var time: [KeyResult.KeySignature: Double] = [:]
		for range in ranges {
			time[range.value, default: 0] += range.range.duration.seconds
		}
		return time.max { $0.value < $1.value }?.key
	}

	/// Integrated loudness over the whole track, in LUFS.
	public var integratedLoudness: Float? {
		result.loudness.map { $0.integrated.value }
	}

	/// The gain that brings the track to the ReplayGain 2 reference of
	/// −18 LUFS, in dB.
	public var replayGain: Float? {
		integratedLoudness.flatMap { $0.isFinite ? -18 - $0 : nil }
	}
}
#endif
