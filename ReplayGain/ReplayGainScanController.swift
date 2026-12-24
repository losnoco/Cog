//
//  ReplayGainScanController.swift
//  Cog
//
//  Scans the playlist's selection and writes ReplayGain tags into the
//  files (issue #563), rsgain-style: BS.1770-4 loudness measured by
//  CogAudio's `ReplayGainScan`, one job per track on as many threads as
//  there are processors, tags saved and rows reloaded through the tag
//  editor's `TagSaver`. Album mode treats the whole selection as one
//  album, rsgain-style, whatever its tags say; automatic mode divides it
//  into albums by the Album tags read off the files at scan time — a
//  row's stored metadata may not have loaded yet — where a group of one
//  file, or files with no album, get track tags only. Album loudness is
//  integrated in track order once every job finishes. Opus takes the R128
//  integer tags its spec asks for, with the header's output gain folded
//  in, instead of the dB tags.
//

import Cocoa
import CogAudio
// Only these: CogPlaylist's own PlaylistLoader would hide the app's.
import class CogPlaylist.PlaylistEntry

@MainActor @objc final class ReplayGainScanController: NSObject {
	/// Read by menu validation: the scan actions are disabled while a scan
	/// runs. Main actor only.
	private(set) static var scanning = false

	private let playlistController: PlaylistController
	private let tagSaver: TagSaver
	private var plugins: CogPluginController { PluginController.shared() }
	private var app: AppController? { NSApp.delegate as? AppController }

	@objc init(playlistController: PlaylistController, playlistLoader: PlaylistLoader) {
		self.playlistController = playlistController
		tagSaver = TagSaver(playlistController: playlistController, playlistLoader: playlistLoader)
		super.init()
	}

	/// Whether a scan applies to `entries`: something is selected, its files
	/// probe writable and no scan is running.
	func canScan(entries: [PlaylistEntry]) -> Bool {
		guard !Self.scanning else { return false }
		return tagSaver.canEditTags(of: entries)
	}

	func scan(mode: ReplayGainMode) {
		guard !Self.scanning else { return }
		let entries = playlistController.selectedObjects as? [PlaylistEntry] ?? []
		let files = tagSaver.files(of: entries).filter {
			(plugins.tagWritingCapabilities(for: $0)?[CogTagWriterWritable] as? Bool) ?? false
		}
		guard !files.isEmpty else {
			let alert = NSAlert()
			alert.messageText = NSLocalizedString("No writable audio files in the selection.", comment: "ReplayGain scan: nothing to write")
			if let window = app?.mainWindow {
				alert.beginSheetModal(for: window)
			} else {
				alert.runModal()
			}
			return
		}

		// The files' own tags, read once: they decide what is tagged already
		// and, in automatic mode, what album each file belongs to. A row's
		// stored metadata may not have loaded yet, or may lag the file;
		// grouping by it would silently write no album tags.
		var fileTags: [URL: [String: [String]]] = [:]
		var tagged = Set<URL>()
		for file in files {
			let tags = (plugins.writableTags(for: file) as? [String: Any]) ?? [:]
			fileTags[file] = tags.compactMapValues { $0 as? [String] }
			if tags["replaygain_track_gain"] != nil || tags["r128_track_gain"] != nil {
				tagged.insert(file)
			}
		}
		// One ask for the whole run: what to do with files that are tagged
		// already. Skipped files are still scanned and still count towards
		// their album's loudness; they are only left unwritten.
		guard !tagged.isEmpty else {
			startScan(files, tags: fileTags, skipping: [], mode: mode)
			return
		}
		let alert = NSAlert()
		alert.messageText = NSLocalizedString("Some files already have ReplayGain tags.", comment: "ReplayGain scan: overwrite question")
		alert.informativeText = String(format: NSLocalizedString("%lld of the %lld selected files already have ReplayGain tags.", comment: "ReplayGain scan: overwrite question detail"), tagged.count, files.count)
		alert.addButton(withTitle: NSLocalizedString("Overwrite", comment: "ReplayGain scan: rewrite tagged files"))
		alert.addButton(withTitle: NSLocalizedString("Skip Tagged Files", comment: "ReplayGain scan: leave tagged files unwritten"))
		alert.addButton(withTitle: NSLocalizedString("Cancel", comment: "ReplayGain scan: do nothing"))
		let respond: (NSApplication.ModalResponse) -> Void = { [weak self] response in
			MainActor.assumeIsolated {
				guard let self else { return }
				switch response {
				case .alertFirstButtonReturn:
					self.startScan(files, tags: fileTags, skipping: [], mode: mode)
				case .alertSecondButtonReturn:
					self.startScan(files, tags: fileTags, skipping: tagged, mode: mode)
				default:
					break
				}
			}
		}
		if let window = app?.mainWindow {
			alert.beginSheetModal(for: window, completionHandler: respond)
		} else {
			respond(alert.runModal())
		}
	}

	// MARK: - The scan

	/// Measures every file on background threads, one job per track, then
	/// writes the tags of the ones that are not skipped and brings their
	/// rows back in line.
	private func startScan(_ files: [URL], tags: [URL: [String: [String]]], skipping skipped: Set<URL>, mode: ReplayGainMode) {
		Self.scanning = true
		let playback = app?.playbackController
		let progress: Progress? = {
			guard let playback else { return nil }
			let progress = Progress(totalUnitCount: Int64(files.count * 1000))
			progress.localizedDescription = NSLocalizedString("Scanning ReplayGain", comment: "ReplayGain scan: status text")
			playback.progressOverall = progress
			return progress
		}()

		// Each file's share of the progress, summed on main: the jobs run
		// at once, so their fractions arrive interleaved.
		let fractions = ScanFractions(count: files.count)

		let queue = DispatchQueue(label: "org.cogx.cog.replaygain-scan", qos: .userInitiated)
		queue.async { [tagSaver, weak self] in
			let measurements = ReplayGainScan.measure(files) { index, fraction in
				// The playlist's KVO on the progress updates the status
				// text; PlaylistLoader mutates it on main too.
				DispatchQueue.main.async {
					MainActor.assumeIsolated {
						fractions.values[index] = fraction
						progress?.completedUnitCount = Int64(fractions.values.reduce(0, +) * 1000)
					}
				}
			}
			let failures = measurements.count { $0.loudness == nil }

			// Album loudness is integrated in track order once every job
			// has finished; skipped files still count towards their album.
			let planned = ReplayGainScan.tags(files.enumerated().map { index, file in
				ReplayGainFile(url: file, tags: tags[file] ?? [:], measurement: measurements[index])
			}, mode: mode)
			var saves: [FileTags] = []
			for (file, plan) in zip(files, planned) where !skipped.contains(file) {
				guard let plan else { continue }
				saves.append(FileTags(url: file, tags: plan, replace: false))
			}

			DispatchQueue.main.async {
				MainActor.assumeIsolated {
					guard let self else {
						progress?.completedUnitCount = progress?.totalUnitCount ?? 0
						playback?.progressOverall = nil
						return
					}
					let finish = { [weak self] (writeFailures: Int) in
						MainActor.assumeIsolated {
							progress?.completedUnitCount = progress?.totalUnitCount ?? 0
							playback?.progressOverall = nil
							Self.scanning = false
							self?.report(tagged: saves.count - writeFailures, skipped: failures + writeFailures)
						}
					}
					if saves.isEmpty {
						finish(0)
					} else {
						tagSaver.save(saves) { outcome in
							finish(outcome.failures.count)
						}
					}
				}
			}
		}
	}

	/// The closing word: silent unless something went past a file.
	private func report(tagged: Int, skipped: Int) {
		guard skipped > 0 else { return }
		let alert = NSAlert()
		alert.messageText = String(format: NSLocalizedString("ReplayGain scan finished: %lld files tagged, %lld skipped.", comment: "ReplayGain scan: summary"), tagged, skipped)
		if let window = app?.mainWindow {
			alert.beginSheetModal(for: window)
		} else {
			alert.runModal()
		}
	}
}

/// One scan's per-file progress shares. Only the main queue reads or
/// writes them; the scan's jobs hand their fractions over to it.
private final class ScanFractions: @unchecked Sendable {
	var values: [Double]

	init(count: Int) {
		values = [Double](repeating: 0, count: count)
	}
}

// MARK: - The actions

@MainActor extension PlaylistController {
	private static var replayGainScanner: ReplayGainScanController?

	private var replayGainScanner: ReplayGainScanController? {
		if let scanner = Self.replayGainScanner { return scanner }
		guard let app = NSApp.delegate as? AppController else { return nil }
		let scanner = ReplayGainScanController(playlistController: self, playlistLoader: app.playlistLoader)
		Self.replayGainScanner = scanner
		return scanner
	}

	/// Scan ReplayGain ▸ Calculate Track Gain, in the Playlist menu and the
	/// playlist's contextual menu.
	@objc @IBAction func scanReplayGainTrack(_ sender: Any?) {
		replayGainScanner?.scan(mode: .track)
	}

	/// Scan ReplayGain ▸ Calculate Album Gain: the whole selection as one
	/// album, in the same two menus.
	@objc @IBAction func scanReplayGainAlbum(_ sender: Any?) {
		replayGainScanner?.scan(mode: .album)
	}

	/// Scan ReplayGain ▸ Calculate Album Gain (Automatic): several whole
	/// albums in one pass, divided by their Album tag alone.
	@objc @IBAction func scanReplayGainAutomatic(_ sender: Any?) {
		replayGainScanner?.scan(mode: .automatic)
	}

	/// Whether the scan items apply to the selection.
	@objc var canScanReplayGainOfSelection: Bool {
		guard let scanner = replayGainScanner else { return false }
		return scanner.canScan(entries: selectedObjects as? [PlaylistEntry] ?? [])
	}
}
