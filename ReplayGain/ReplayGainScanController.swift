//
//  ReplayGainScanController.swift
//  Cog
//
//  Scans the playlist's selection and writes ReplayGain tags into the
//  files (issue #563), rsgain-style: BS.1770-4 loudness measured by
//  CogAudio's `TrackLoudnessScan`, tags saved and rows reloaded through
//  the tag editor's `TagSaver`. Album mode groups the selection by its
//  Album/Album Artist tags; a group of one file, or files with no album,
//  get track tags only. Opus takes the R128 integer tags its spec asks
//  for, with the header's output gain folded in, instead of the dB tags.
//

import Cocoa
import CogAudio
// Only these: CogPlaylist's own PlaylistLoader would hide the app's.
import class CogPlaylist.PlaylistEntry

@MainActor @objc final class ReplayGainScanController: NSObject {
	enum Mode {
		case track, album
	}

	/// What album a file belongs to, from its first entry's tags.
	private struct AlbumKey: Hashable {
		let artist: String
		let album: String
	}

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

	func scan(mode: Mode) {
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

		// One ask for the whole run: what to do with files that are tagged
		// already. Skipped files are still scanned and still count towards
		// their album's loudness; they are only left unwritten.
		var tagged = Set<URL>()
		for file in files {
			let tags = (plugins.writableTags(for: file) as? [String: Any]) ?? [:]
			if tags["replaygain_track_gain"] != nil || tags["r128_track_gain"] != nil {
				tagged.insert(file)
			}
		}
		guard !tagged.isEmpty else {
			startScan(files, skipping: [], mode: mode, entries: entries)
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
					self.startScan(files, skipping: [], mode: mode, entries: entries)
				case .alertSecondButtonReturn:
					self.startScan(files, skipping: tagged, mode: mode, entries: entries)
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

	/// Measures every file on a background queue, then writes the tags of
	/// the ones that are not skipped and brings their rows back in line.
	private func startScan(_ files: [URL], skipping skipped: Set<URL>, mode: Mode, entries: [PlaylistEntry]) {
		Self.scanning = true
		let playback = app?.playbackController
		let progress: Progress? = {
			guard let playback else { return nil }
			let progress = Progress(totalUnitCount: Int64(files.count * 1000))
			progress.localizedDescription = NSLocalizedString("Scanning ReplayGain", comment: "ReplayGain scan: status text")
			playback.progressOverall = progress
			return progress
		}()

		// The album each file belongs to, from the first entry showing it.
		var albumKeys: [URL: AlbumKey] = [:]
		if mode == .album {
			var seen = Set<URL>()
			for entry in entries {
				guard let file = TagSaver.tagFileURL(for: entry), seen.insert(file).inserted else { continue }
				albumKeys[file] = AlbumKey(artist: entry.albumartist ?? entry.artist ?? "", album: entry.album ?? "")
			}
		}

		let queue = DispatchQueue(label: "org.cogx.cog.replaygain-scan", qos: .userInitiated)
		queue.async { [tagSaver, weak self] in
			var loudnesses: [URL: TrackLoudness] = [:]
			/// Opus files, with their headers' output gain in dB.
			var opusGains: [URL: Double] = [:]
			var failures = 0
			for (index, file) in files.enumerated() {
				let base = Int64(index * 1000)
				do {
					loudnesses[file] = try TrackLoudnessScan(url: file).scan { fraction in
						// The playlist's KVO on the progress updates the
						// status text; PlaylistLoader mutates it on main too.
						DispatchQueue.main.async {
							progress?.completedUnitCount = base + Int64(fraction * 1000)
						}
					}
					let properties = AudioPropertiesReader.properties(for: file)
					if (properties?["codec"] as? String) == "Opus" {
						// The plugin surfaces output_gain/256 + 5.0 here.
						opusGains[file] = ((properties?["replaygain_album_gain"] as? NSNumber)?.doubleValue ?? 5.0) - 5.0
					}
				} catch {
					failures += 1
				}
				DispatchQueue.main.async {
					progress?.completedUnitCount = base + 1000
				}
			}

			// Album loudness: every file of a group of two or more that
			// shares an Album tag, whether skipped or not.
			var albumLoudness: [URL: (integrated: Float, peak: Float)] = [:]
			if mode == .album {
				var groups: [AlbumKey: [URL]] = [:]
				for file in files {
					guard let key = albumKeys[file], !key.album.isEmpty else { continue }
					groups[key, default: []].append(file)
				}
				for members in groups.values where members.count >= 2 {
					let blocks = members.flatMap { loudnesses[$0]?.blocks ?? [] }
					guard let integrated = Loudness.integratedLoudness(of: blocks) else { continue }
					let peak = members.compactMap { loudnesses[$0]?.truePeak }.max() ?? 0
					for file in members {
						albumLoudness[file] = (integrated, peak)
					}
				}
			}

			var fileTags: [TagSaver.FileTags] = []
			for file in files where !skipped.contains(file) {
				guard let loudness = loudnesses[file], let integrated = loudness.integratedLoudness else { continue }
				let trackGain = Loudness.replayGain(integrated: integrated)
				var tags: [String: Any]
				if let headerGain = opusGains[file] {
					// R128: Q7.8 integers to a −23 LUFS reference, no peak
					// tags, the header's output gain folded in so playback
					// lands on −18 − L exactly.
					let track = Int(((-23 - Double(integrated) - headerGain) * 256).rounded())
					tags = ["r128_track_gain": ["\(track)"]]
					if let album = albumLoudness[file] {
						let albumValue = Int(((-23 - Double(album.integrated) - headerGain) * 256).rounded())
						tags["r128_album_gain"] = ["\(albumValue)"]
					}
				} else {
					tags = ["replaygain_track_gain": [String(format: "%.2f dB", Double(trackGain))],
					        "replaygain_track_peak": [String(format: "%.6f", Double(loudness.truePeak))]]
					if let album = albumLoudness[file] {
						tags["replaygain_album_gain"] = [String(format: "%.2f dB", Double(Loudness.replayGain(integrated: album.integrated)))]
						tags["replaygain_album_peak"] = [String(format: "%.6f", Double(album.peak))]
					}
				}
				fileTags.append(TagSaver.FileTags(url: file, tags: tags, replace: false))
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
							self?.report(tagged: fileTags.count - writeFailures, skipped: failures + writeFailures)
						}
					}
					if fileTags.isEmpty {
						finish(0)
					} else {
						tagSaver.save(fileTags) { outcome in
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

	/// Scan ReplayGain ▸ Calculate Album Gain, in the same two menus.
	@objc @IBAction func scanReplayGainAlbum(_ sender: Any?) {
		replayGainScanner?.scan(mode: .album)
	}

	/// Whether the scan items apply to the selection.
	@objc var canScanReplayGainOfSelection: Bool {
		guard let scanner = replayGainScanner else { return false }
		return scanner.canScan(entries: selectedObjects as? [PlaylistEntry] ?? [])
	}
}
