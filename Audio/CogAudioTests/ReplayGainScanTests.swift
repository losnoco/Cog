//
//  ReplayGainScanTests.swift
//  CogAudioTests
//
//  The ReplayGain scan's planning and its concurrent measurement: album
//  mode's whole-selection album, automatic mode's albums taken from the
//  files' own Album tags, groups kept in track order, and the tags written
//  for each mode. The album-tag regression: files with no Album tag must
//  still get album tags in album mode — grouping by playlist rows' stored
//  metadata, which may not have loaded, wrote none at all, silently.
//

@testable import CogAudio
import XCTest

final class ReplayGainScanTests: XCTestCase {
	private func loudness(_ blocks: [Float], peak: Float = 0.5) -> TrackLoudness {
		TrackLoudness(blocks: blocks, truePeak: peak)
	}

	private func file(_ name: String, album: String?, albumArtist: String? = nil, artist: String? = nil,
	                  disc: Int? = nil, blocks: [Float]?, peak: Float = 0.5, opusGain: Double? = nil) -> ReplayGainFile {
		var tags: [String: [String]] = [:]
		if let album { tags["album"] = [album] }
		if let albumArtist { tags["albumartist"] = [albumArtist] }
		if let artist { tags["artist"] = [artist] }
		if let disc { tags["disc"] = ["\(disc)"] }
		let measurement = ReplayGainMeasurement(loudness: blocks.map { loudness($0, peak: peak) }, opusHeaderGain: opusGain)
		return ReplayGainFile(url: URL(fileURLWithPath: "/tmp/rgscan/\(name).flac"), tags: tags, measurement: measurement)
	}

	/// Blocks of a steady loudness, ten a second.
	private func blocks(_ loudness: Float, seconds: Int) -> [Float] {
		[Float](repeating: loudness, count: seconds * 10)
	}

	// MARK: - Album groups

	/// The reported failure: a three-disc soundtrack with no Album tag
	/// scanned at once wrote only track tags. Album mode treats the whole
	/// selection as one album, rsgain-style: album gain and peak over every
	/// file in track order, whatever the tags say — here there are none.
	func testAlbumModeTreatsTheWholeSelectionAsOneAlbum() throws {
		var files: [ReplayGainFile] = []
		for disc in 1...3 {
			for track in 1...2 {
				files.append(file("d\(disc)t\(track)", album: nil, artist: "Aperture Science Psychoacoustics Laboratory",
				                  disc: disc, blocks: blocks(-20 + Float(disc), seconds: 2), peak: 0.1 * Float(disc)))
			}
		}
		XCTAssertEqual(ReplayGainScan.albumGroups(files, mode: .album), [[0, 1, 2, 3, 4, 5]])
		let plan = ReplayGainScan.tags(files, mode: .album)
		let integrated = try XCTUnwrap(Loudness.integratedLoudness(of: files.flatMap { $0.measurement.loudness?.blocks ?? [] }))
		let albumGain = String(format: "%.2f dB", Double(Loudness.replayGain(integrated: integrated)))
		for (index, tags) in plan.enumerated() {
			let tags = try XCTUnwrap(tags, "file \(index)")
			XCTAssertEqual(tags["replaygain_album_gain"], [albumGain], "file \(index)")
			XCTAssertEqual(tags["replaygain_album_peak"], ["0.300000"], "file \(index)")
			XCTAssertNotNil(tags["replaygain_track_gain"], "file \(index)")
			XCTAssertNotNil(tags["replaygain_track_peak"], "file \(index)")
		}
	}

	/// Album mode ignores Album and Album Artist tags: differing ones still
	/// form one album over the whole selection.
	func testAlbumModeIgnoresAlbumAndArtistTags() throws {
		let files = [file("a1", album: "One", albumArtist: "A", blocks: blocks(-20, seconds: 2)),
		             file("a2", album: "Two", albumArtist: "B", blocks: blocks(-20, seconds: 2)),
		             file("b1", album: nil, blocks: blocks(-10, seconds: 2)),
		             file("b2", album: "Three", artist: "D", blocks: blocks(-10, seconds: 2))]
		XCTAssertEqual(ReplayGainScan.albumGroups(files, mode: .album), [[0, 1, 2, 3]])
		let plan = ReplayGainScan.tags(files, mode: .album)
		let integrated = try XCTUnwrap(Loudness.integratedLoudness(of: blocks(-20, seconds: 4) + blocks(-10, seconds: 4)))
		let albumGain = String(format: "%.2f dB", Double(Loudness.replayGain(integrated: integrated)))
		for tags in plan {
			XCTAssertEqual(try XCTUnwrap(tags)["replaygain_album_gain"], [albumGain])
		}
	}

	/// A selection of one file is still an album in album mode: its album
	/// gain and peak are its own.
	func testAlbumModeOfOneFileWritesItsOwnLoudnessAsTheAlbum() throws {
		let files = [file("solo", album: nil, blocks: blocks(-20, seconds: 2), peak: 0.25)]
		XCTAssertEqual(ReplayGainScan.albumGroups(files, mode: .album), [[0]])
		let tags = try XCTUnwrap(ReplayGainScan.tags(files, mode: .album)[0])
		XCTAssertEqual(tags["replaygain_album_gain"], ["2.00 dB"])
		XCTAssertEqual(tags["replaygain_album_peak"], ["0.250000"])
		XCTAssertEqual(tags["replaygain_track_gain"], ["2.00 dB"])
		XCTAssertEqual(tags["replaygain_track_peak"], ["0.250000"])
	}

	/// Automatic mode divides by the Album tag alone: one album across
	/// differing artists and discs, several albums in one pass, groups in
	/// the order their first file appears.
	func testAutomaticModeGroupsByAlbumTagAlone() throws {
		let files = [file("a1", album: "One", albumArtist: "A", disc: 1, blocks: blocks(-20, seconds: 2)),
		             file("b1", album: "Two", albumArtist: "B", blocks: blocks(-10, seconds: 2)),
		             file("a2", album: "One", albumArtist: "C", disc: 2, blocks: blocks(-20, seconds: 2)),
		             file("b2", album: "Two", artist: "D", blocks: blocks(-10, seconds: 2))]
		XCTAssertEqual(ReplayGainScan.albumGroups(files, mode: .automatic), [[0, 2], [1, 3]])
		let plan = ReplayGainScan.tags(files, mode: .automatic)
		let first = try XCTUnwrap(plan[0])
		let second = try XCTUnwrap(plan[1])
		XCTAssertEqual(first["replaygain_album_gain"], ["2.00 dB"])
		XCTAssertEqual(second["replaygain_album_gain"], ["-8.00 dB"])
		XCTAssertEqual(first["replaygain_album_gain"], try XCTUnwrap(plan[2])["replaygain_album_gain"])
	}

	/// Automatic mode's groups keep track order, and album loudness is the
	/// integration of the members' blocks concatenated in that order.
	func testGroupsKeepTrackOrder() throws {
		let files = [file("a1", album: "A", blocks: blocks(-20, seconds: 1), peak: 0.2),
		             file("b1", album: "B", blocks: blocks(-14, seconds: 1), peak: 0.3),
		             file("a2", album: "A", blocks: blocks(-10, seconds: 3), peak: 0.4),
		             file("b2", album: "B", blocks: blocks(-14, seconds: 1), peak: 0.1)]
		XCTAssertEqual(ReplayGainScan.albumGroups(files, mode: .automatic), [[0, 2], [1, 3]])
		let plan = ReplayGainScan.tags(files, mode: .automatic)
		let merged = try XCTUnwrap(Loudness.integratedLoudness(of: blocks(-20, seconds: 1) + blocks(-10, seconds: 3)))
		let tags = try XCTUnwrap(plan[0])
		XCTAssertEqual(tags["replaygain_album_gain"], [String(format: "%.2f dB", Double(Loudness.replayGain(integrated: merged)))])
		XCTAssertEqual(tags["replaygain_album_peak"], ["0.400000"])
	}

	/// In automatic mode, a group of one file and files with no album tag
	/// get track tags only.
	func testAutomaticSingleFileAndNoAlbumGetTrackTagsOnly() throws {
		let files = [file("solo", album: "Only One", blocks: blocks(-20, seconds: 2)),
		             file("bare", album: nil, blocks: blocks(-20, seconds: 2)),
		             file("empty", album: "", blocks: blocks(-20, seconds: 2))]
		XCTAssertTrue(ReplayGainScan.albumGroups(files, mode: .automatic).isEmpty)
		for tags in ReplayGainScan.tags(files, mode: .automatic) {
			let tags = try XCTUnwrap(tags)
			XCTAssertNotNil(tags["replaygain_track_gain"])
			XCTAssertNil(tags["replaygain_album_gain"])
			XCTAssertNil(tags["replaygain_album_peak"])
		}
	}

	/// Track mode writes no album tags, whatever the albums in the selection.
	func testTrackModeWritesNoAlbumTags() throws {
		let files = [file("a1", album: "A", blocks: blocks(-20, seconds: 2)),
		             file("a2", album: "A", blocks: blocks(-20, seconds: 2))]
		XCTAssertTrue(ReplayGainScan.albumGroups(files, mode: .track).isEmpty)
		for tags in ReplayGainScan.tags(files, mode: .track) {
			let tags = try XCTUnwrap(tags)
			XCTAssertEqual(tags["replaygain_track_gain"], ["2.00 dB"])
			XCTAssertNil(tags["replaygain_album_gain"])
		}
	}

	/// A failed scan writes nothing for its file; the rest of its album
	/// still integrates the blocks that measured.
	func testFailedMeasurementsGetNoTags() throws {
		let files = [file("a1", album: "A", blocks: blocks(-20, seconds: 2)),
		             file("a2", album: "A", blocks: nil),
		             file("a3", album: "A", blocks: blocks(-20, seconds: 2))]
		let plan = ReplayGainScan.tags(files, mode: .album)
		XCTAssertNil(plan[1])
		XCTAssertEqual(try XCTUnwrap(plan[0])["replaygain_album_gain"], ["2.00 dB"])
		XCTAssertEqual(try XCTUnwrap(plan[2])["replaygain_album_gain"], ["2.00 dB"])
	}

	/// Opus takes R128 Q7.8 integers to −23 LUFS with the header's output
	/// gain folded in, and no peak or dB tags.
	func testOpusR128TagsFoldTheHeaderGain() throws {
		let files = [file("o1", album: "Opus", blocks: blocks(-20, seconds: 2), opusGain: 1.5),
		             file("o2", album: "Opus", blocks: blocks(-10, seconds: 2), opusGain: 1.5)]
		let plan = ReplayGainScan.tags(files, mode: .album)
		let albumLoudness = try XCTUnwrap(Loudness.integratedLoudness(of: blocks(-20, seconds: 2) + blocks(-10, seconds: 2)))
		let albumValue = Int(((-23 - Double(albumLoudness) - 1.5) * 256).rounded())
		let first = try XCTUnwrap(plan[0])
		let second = try XCTUnwrap(plan[1])
		XCTAssertEqual(first["r128_track_gain"], ["\(Int(((-23 - (-20) - 1.5) * 256).rounded()))"])
		XCTAssertEqual(second["r128_track_gain"], ["\(Int(((-23 - (-10) - 1.5) * 256).rounded()))"])
		XCTAssertEqual(first["r128_album_gain"], ["\(albumValue)"])
		XCTAssertEqual(second["r128_album_gain"], ["\(albumValue)"])
		XCTAssertNil(first["replaygain_track_gain"])
		XCTAssertNil(first["replaygain_track_peak"])
		XCTAssertNil(first["replaygain_album_peak"])
	}

	// MARK: - Concurrent measurement

	/// What the fake jobs report, under a lock: reference state, so the
	/// escaping closures capture one value rather than mutating vars.
	private final class ScanState: @unchecked Sendable {
		let lock = NSLock()
		var inFlight = 0
		var maxInFlight = 0
		var progress: [(Int, Double)] = []
	}

	/// One job per track on several threads: every file measured, results
	/// and progress in the input's order whatever order the jobs finish,
	/// and an Opus header's gain read for the file that is Opus.
	func testConcurrentMeasurementKeepsTrackOrder() throws {
		let urls = (0..<16).map { URL(fileURLWithPath: "/tmp/rgscan/\($0).flac") }
		let state = ScanState()
		let measurements = ReplayGainScan.measure(urls, progress: { index, fraction in
			state.lock.lock()
			state.progress.append((index, fraction))
			state.lock.unlock()
		}, scan: { url, report in
			state.lock.lock()
			state.inFlight += 1
			state.maxInFlight = max(state.maxInFlight, state.inFlight)
			state.lock.unlock()
			Thread.sleep(forTimeInterval: 0.005)
			report(0.5)
			state.lock.lock()
			state.inFlight -= 1
			state.lock.unlock()
			let index = Int(url.deletingPathExtension().lastPathComponent)!
			return TrackLoudness(blocks: [Float(index)], truePeak: Float(index) / 100)
		}, properties: { url in
			url.lastPathComponent == "3.flac" ? ["codec": "Opus", "replaygain_album_gain": 6.5] : nil
		})
		XCTAssertEqual(measurements.count, urls.count)
		for (index, measurement) in measurements.enumerated() {
			XCTAssertEqual(measurement.loudness?.blocks, [Float(index)], "file \(index)")
			XCTAssertEqual(measurement.loudness?.truePeak, Float(index) / 100, "file \(index)")
			XCTAssertEqual(measurement.opusHeaderGain, index == 3 ? 1.5 : nil, "file \(index)")
		}
		if ProcessInfo.processInfo.activeProcessorCount > 1 {
			XCTAssertGreaterThan(state.maxInFlight, 1, "the jobs ran one at a time")
		}
		state.lock.lock()
		let reported = state.progress
		state.lock.unlock()
		for index in 0..<urls.count {
			let fractions = reported.filter { $0.0 == index }.map(\.1)
			XCTAssertEqual(fractions.last, 1, "file \(index)")
			XCTAssertTrue(fractions.contains(0.5), "file \(index)")
		}
	}

	/// The concurrent runner over real scans of in-memory tracks: known
	/// loudnesses, kept in track order.
	func testConcurrentMeasurementOfRealTracks() throws {
		let amplitudes: [Float] = [0.1, 0.2, 0.1, 0.2]
		let urls = amplitudes.indices.map { URL(fileURLWithPath: "/tmp/rgscan/real\($0).wav") }
		let measurements = ReplayGainScan.measure(urls, progress: { _, _ in }, scan: { url, report in
			let index = Int(url.deletingPathExtension().lastPathComponent.dropFirst(4))!
			let samples = TestSignal.sine(seconds: 2, rate: 48000, channels: 2, frequency: 1000, amplitude: amplitudes[index])
			return try TrackLoudnessScan(url: url, opener: { url in
				TrackReader(url: url, source: nil, decoder: MemoryTrackDecoder(samples: samples, rate: 48000, channels: 2, seekable: false))
			}).scan(progress: report)
		}, properties: { _ in nil })
		XCTAssertEqual(measurements.count, amplitudes.count)
		for (index, measurement) in measurements.enumerated() {
			let integrated = try XCTUnwrap(measurement.loudness?.integratedLoudness, "file \(index)")
			let expected = 20 * log10(amplitudes[index])
			XCTAssertEqual(integrated, expected, accuracy: 0.5, "file \(index)")
		}
	}
}