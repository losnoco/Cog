//
//  ReplayGainScan.swift
//  CogAudio
//
//  The ReplayGain tag scan's measurement and planning, apart from the UI:
//  tracks measured concurrently one job per file, results kept in track
//  order, and the tags to write computed once every job has finished.
//  Album loudness is the gated integration over the concatenation of a
//  group's block loudnesses, in track order.
//
//  Album mode treats the whole selection as one album, rsgain-style,
//  whatever its tags say. Automatic mode divides the selection into albums
//  by the files' own Album tags — read at scan time, not from playlist
//  rows, whose stored metadata may not have loaded yet, or may lag the
//  file.
//

import Foundation

/// What a scan writes: track tags alone, or album tags too.
public enum ReplayGainMode {
	/// Track gain and peak only.
	case track
	/// The whole selection as one album, rsgain-style: album gain and peak
	/// over every selected file in track order, whatever the files' Album
	/// or Album Artist tags say, or whether they have any.
	case album
	/// Several whole albums in one pass: files sharing an Album tag,
	/// whatever their artist or disc tags, form one album. A group of one
	/// file, or files with no album, get track tags only.
	case automatic
}

/// One file's measurement: its loudness, or nil if the scan failed, and an
/// Opus header's output gain in dB where the file is Opus.
public struct ReplayGainMeasurement {
	public let loudness: TrackLoudness?
	public let opusHeaderGain: Double?

	public init(loudness: TrackLoudness?, opusHeaderGain: Double? = nil) {
		self.loudness = loudness
		self.opusHeaderGain = opusHeaderGain
	}
}

/// One file of a scan: its URL, the tags read off it (lowercased names,
/// every value), and its measurement.
public struct ReplayGainFile {
	public let url: URL
	public let tags: [String: [String]]
	public let measurement: ReplayGainMeasurement

	public init(url: URL, tags: [String: [String]], measurement: ReplayGainMeasurement) {
		self.url = url
		self.tags = tags
		self.measurement = measurement
	}
}

public enum ReplayGainScan {
	/// Measures every file, one job per track on as many threads as there
	/// are processors, and returns the measurements in the input's order.
	/// `progress` reports a file's index and how much of it has been read
	/// (0 to 1), from the job's thread; a failed file reports 1 and measures
	/// nil.
	public static func measure(_ urls: [URL], progress: @escaping @Sendable (Int, Double) -> Void = { _, _ in }) -> [ReplayGainMeasurement] {
		measure(urls, progress: progress, scan: { url, report in
			try TrackLoudnessScan(url: url).scan(progress: report)
		}, properties: { AudioPropertiesReader.properties(for: $0) })
	}

	/// The same, reading through `scan` and `properties` rather than the
	/// plugins, for tests.
	static func measure(_ urls: [URL], progress: @escaping @Sendable (Int, Double) -> Void,
	                    scan: @escaping (URL, @escaping @Sendable (Double) -> Void) throws -> TrackLoudness,
	                    properties: @escaping (URL) -> [AnyHashable: Any]?) -> [ReplayGainMeasurement] {
		let queue = OperationQueue()
		queue.name = "org.cogx.cog.replaygain-scan"
		queue.qualityOfService = .userInitiated
		queue.maxConcurrentOperationCount = ProcessInfo.processInfo.activeProcessorCount
		let jobs = urls.enumerated().map { index, url in
			Job(index: index, url: url, progress: progress, scan: scan, properties: properties)
		}
		queue.addOperations(jobs, waitUntilFinished: true)
		return jobs.map(\.measurement)
	}

	/// One track's job: it owns its result, so nothing is shared while the
	/// queue runs, and the results are gathered in track order after.
	private final class Job: Operation, @unchecked Sendable {
		let index: Int
		let url: URL
		let progress: @Sendable (Int, Double) -> Void
		let scan: (URL, @escaping @Sendable (Double) -> Void) throws -> TrackLoudness
		let properties: (URL) -> [AnyHashable: Any]?
		var measurement = ReplayGainMeasurement(loudness: nil)

		init(index: Int, url: URL, progress: @escaping @Sendable (Int, Double) -> Void,
		     scan: @escaping (URL, @escaping @Sendable (Double) -> Void) throws -> TrackLoudness,
		     properties: @escaping (URL) -> [AnyHashable: Any]?) {
			self.index = index
			self.url = url
			self.progress = progress
			self.scan = scan
			self.properties = properties
		}

		override func main() {
			do {
				let loudness = try scan(url) { fraction in
					self.progress(self.index, fraction)
				}
				var headerGain: Double?
				if let values = properties(url), (values["codec"] as? String) == "Opus" {
					// The plugin surfaces output_gain/256 + 5.0 here.
					headerGain = ((values["replaygain_album_gain"] as? NSNumber)?.doubleValue ?? 5.0) - 5.0
				}
				measurement = ReplayGainMeasurement(loudness: loudness, opusHeaderGain: headerGain)
			} catch {
				measurement = ReplayGainMeasurement(loudness: nil)
			}
			progress(index, 1)
		}
	}

	/// The albums of a scan, as groups of file indices in track order.
	/// Album mode: the whole selection, one group. Automatic mode: one
	/// group per Album tag, in the order its first file appears, of two or
	/// more files; files with no album tag join none. Track mode finds none.
	public static func albumGroups(_ files: [ReplayGainFile], mode: ReplayGainMode) -> [[Int]] {
		switch mode {
		case .track:
			return []
		case .album:
			return files.isEmpty ? [] : [Array(files.indices)]
		case .automatic:
			var groups: [String: [Int]] = [:]
			var order: [String] = []
			for (index, file) in files.enumerated() {
				guard let album = file.tags["album"]?.first, !album.isEmpty else { continue }
				if groups[album] == nil { order.append(album) }
				groups[album, default: []].append(index)
			}
			return order.compactMap { album in
				let members = groups[album] ?? []
				return members.count >= 2 ? members : nil
			}
		}
	}

	/// The tags to write for each file, in the input's order; nil where the
	/// file's scan failed. Album tags join the track tags wherever the file
	/// belongs to a group. Opus takes the R128 integer tags its spec asks
	/// for, with the header's output gain folded in, instead of the dB tags.
	public static func tags(_ files: [ReplayGainFile], mode: ReplayGainMode) -> [[String: [String]]?] {
		var albumLoudness: [Int: (integrated: Float, peak: Float)] = [:]
		for members in albumGroups(files, mode: mode) {
			let blocks = members.flatMap { files[$0].measurement.loudness?.blocks ?? [] }
			guard let integrated = Loudness.integratedLoudness(of: blocks) else { continue }
			let peak = members.compactMap { files[$0].measurement.loudness?.truePeak }.max() ?? 0
			for index in members {
				albumLoudness[index] = (integrated, peak)
			}
		}
		return files.enumerated().map { index, file in
			guard let loudness = file.measurement.loudness, let integrated = loudness.integratedLoudness else { return nil }
			var tags: [String: [String]]
			if let headerGain = file.measurement.opusHeaderGain {
				// R128: Q7.8 integers to a −23 LUFS reference, no peak
				// tags, the header's output gain folded in so playback
				// lands on −18 − L exactly.
				let track = Int(((-23 - Double(integrated) - headerGain) * 256).rounded())
				tags = ["r128_track_gain": ["\(track)"]]
				if let album = albumLoudness[index] {
					let albumValue = Int(((-23 - Double(album.integrated) - headerGain) * 256).rounded())
					tags["r128_album_gain"] = ["\(albumValue)"]
				}
			} else {
				tags = ["replaygain_track_gain": [String(format: "%.2f dB", Double(Loudness.replayGain(integrated: integrated)))],
				        "replaygain_track_peak": [String(format: "%.6f", Double(loudness.truePeak))]]
				if let album = albumLoudness[index] {
					tags["replaygain_album_gain"] = [String(format: "%.2f dB", Double(Loudness.replayGain(integrated: album.integrated)))]
					tags["replaygain_album_peak"] = [String(format: "%.6f", Double(album.peak))]
				}
			}
			return tags
		}
	}

}