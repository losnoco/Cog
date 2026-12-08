//
//  TrackMapWindowController.swift
//  Cog
//
//  The Track Map: the playing track laid out end to end from its Music
//  Analysis, with a playhead at what is heard. Sections across the top, the
//  key where it changes, a lane for each instrument showing where it is
//  heard, the loudness below, and bar lines through it all. A click seeks
//  there; a click on the sections seeks to the section's start.
//

import Cocoa
import CogAudio
import CogPlaylist
import SwiftUI

@MainActor
final class TrackMapModel: ObservableObject {
	enum Phase {
		/// Music Analysis is off.
		case off
		/// Nothing is playing.
		case idle
		/// `fraction` of the track has gone to the models.
		case analyzing(fraction: Double?)
		case found(TrackMap)
		/// The track could not be analyzed, as a stream cannot.
		case unavailable
	}

	@Published var status: CogStatus = .stopped
	@Published var isVisible = false
	@Published private(set) var phase = Phase.idle
	/// The track playing.
	@Published var url: URL? {
		didSet { if url != oldValue { reload() } }
	}

	/// What is heard of the track, in seconds.
	var position: () -> Double = { 0 }
	var seek: (Double) -> Void = { _ in }
	var canSeek: () -> Bool = { false }

	private var load: Task<Void, Never>?
	private var observers: [NSObjectProtocol] = []

	init() {
		let center = NotificationCenter.default
		observers.append(center.addObserver(forName: TrackAnalysisSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.reload() }
		})
		observers.append(center.addObserver(forName: TrackAnalysisSettings.progressNotification, object: nil, queue: .main) { [weak self] note in
			let url = note.userInfo?[TrackAnalysisSettings.urlKey] as? URL
			let fraction = note.userInfo?[TrackAnalysisSettings.fractionKey] as? Double
			MainActor.assumeIsolated {
				guard let self, case .analyzing = self.phase, url == self.url else { return }
				self.phase = .analyzing(fraction: fraction)
			}
		})
	}

	/// Shown again, the track it missed is loaded.
	func visibilityChanged() {
		if isVisible { reload() }
	}

	/// The track whose map is shown.
	private var shownURL: URL?

	/// Loads the playing track's analysis, while the map can be seen:
	/// hidden, it asks for none.
	func reload() {
		guard TrackAnalysisSettings.isEnabled else {
			cancelLoad()
			phase = .off
			return
		}
		guard let url else {
			cancelLoad()
			phase = .idle
			return
		}
		// Shown already, or on its way.
		if url == shownURL, case .found = phase { return }
		if url == shownURL, load != nil { return }
		cancelLoad()
		guard isVisible else { return }
		#if canImport(MusicUnderstanding)
		if #available(macOS 27, *) {
			shownURL = url
			phase = .analyzing(fraction: nil)
			load = Task { [weak self] in
				let analysis = await TrackAnalysisLoader.load(url)
				guard let self, !Task.isCancelled, self.url == url else { return }
				self.load = nil
				self.phase = analysis.map { .found(TrackMap($0)) } ?? .unavailable
			}
		}
		#endif
	}

	/// A wait for an analysis is given up; one under way goes on and is
	/// kept, for when the track is shown again.
	private func cancelLoad() {
		load?.cancel()
		load = nil
		shownURL = nil
	}
}

/// Owns the Track Map, in its window or docked. Instantiated by MainMenu.xib,
/// which connects `playbackController` and `currentEntryController` and
/// targets showWindow:.
@objc(TrackMapWindowController)
final class TrackMapWindowController: PaneWindowController {
	@IBOutlet var playbackController: PlaybackController?
	@IBOutlet var currentEntryController: NSObjectController?

	private let model = TrackMapModel()
	private var observations: [NSKeyValueObservation] = []

	override var paneIdentifier: String {
		"trackMap"
	}

	override var paneTitle: String {
		NSLocalizedString("Track Map", comment: "Track Map visualizer window title")
	}

	override var defaultPlacement: PanePlacement {
		PanePlacement(edge: .bottom, position: 3, size: 170)
	}

	override var paneAppearance: NSAppearance? {
		NSAppearance(named: .darkAqua)
	}

	override func awakeFromNib() {
		super.awakeFromNib()
		MainActor.assumeIsolated {
			model.position = { [weak self] in self?.playbackController?.audioPlayer.amountPlayed() ?? 0 }
			model.seek = { [weak self] time in self?.playbackController?.seek(self, toTime: time) }
			model.canSeek = { [weak self] in self?.playbackController?.seekable ?? false }
			if let currentEntryController {
				observations.append(currentEntryController.observe(\.content, options: [.initial]) { [weak self] controller, _ in
					let url = (controller.content as? PlaylistEntry)?.url
					MainActor.assumeIsolated { self?.model.url = url }
				})
			}
			let center = NotificationCenter.default
			for name in ["CogPlaybackDidBeginNotificiation", "CogPlaybackDidPauseNotificiation",
			             "CogPlaybackDidResumeNotificiation", "CogPlaybackDidStopNotificiation"] {
				center.addObserver(self, selector: #selector(playbackStatusDidChange(_:)), name: Notification.Name(name), object: nil)
			}
			// Music Understanding came with macOS 27: before it, there is no
			// map to show.
			if !TrackAnalysisSettings.isAvailable {
				Self.menuItems(targeting: self).forEach { $0.isHidden = true }
			}
		}
	}

	private static func menuItems(targeting target: AnyObject) -> [NSMenuItem] {
		func walk(_ menu: NSMenu?) -> [NSMenuItem] {
			(menu?.items ?? []).flatMap { item in (item.target === target ? [item] : []) + walk(item.submenu) }
		}
		return walk(NSApp.mainMenu)
	}

	override func makePaneView() -> NSView {
		hostingView(TrackMapView(model: model))
	}

	override func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: NSRect(x: 196, y: 240, width: 720, height: 170),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered,
			defer: true
		)
		window.title = paneTitle
		window.appearance = NSAppearance(named: .darkAqua)
		window.titlebarAppearsTransparent = true
		window.isReleasedWhenClosed = false
		window.contentMinSize = NSSize(width: 240, height: 110)
		// The green button takes it full screen, for a long track's detail.
		window.collectionBehavior.insert(.fullScreenPrimary)
		window.setFrameAutosaveName("TrackMap")
		return window
	}

	override func paneVisibilityDidChange() {
		if model.isVisible != isPaneVisible {
			model.isVisible = isPaneVisible
			model.visibilityChanged()
		}
		if isPaneVisible {
			model.status = playbackController?.playbackStatus ?? .stopped
		}
	}

	@objc private func playbackStatusDidChange(_ notification: Notification) {
		// The notifications come before PlaybackController's status changes,
		// so the status is the notification's.
		switch notification.name.rawValue {
		case "CogPlaybackDidBeginNotificiation", "CogPlaybackDidResumeNotificiation":
			model.status = .playing
		case "CogPlaybackDidPauseNotificiation":
			model.status = .paused
		default:
			model.status = .stopped
		}
	}
}

// MARK: - Views

private struct TrackMapView: View {
	@ObservedObject var model: TrackMapModel

	var body: some View {
		ZStack {
			Color.black
			switch model.phase {
			case .off:
				VStack(spacing: 6) {
					Button("Turn On Music Analysis…") {
						NSApp.sendAction(#selector(AppController.showMusicAnalysisSettings(_:)), to: nil, from: nil)
					}
					Text("The Track Map shows the playing track’s sections, instruments and loudness. Analysis runs on this Mac; nothing is sent anywhere.")
						.font(.caption)
						.foregroundColor(.secondary)
						.multilineTextAlignment(.center)
						.frame(maxWidth: 360)
				}
				.padding()
			case .idle:
				message(Text("Nothing is playing."))
			case let .analyzing(fraction):
				VStack(spacing: 6) {
					Text(fraction ?? 0 >= 1 ? "Finishing…" : "Analyzing…")
						.foregroundColor(.secondary)
					if let fraction, fraction < 1 {
						ProgressView(value: fraction).frame(maxWidth: 240)
					} else {
						ProgressView().progressViewStyle(.linear).frame(maxWidth: 240)
					}
				}
				.font(.caption)
			case let .found(map):
				if #available(macOS 15, *) {
					// A new track starts whole, not at the last one's zoom.
					TrackMapCanvas(map: map, playback: TrackMapPlayback(position: model.position, seek: model.seek, canSeek: model.canSeek),
					               isPlaying: model.status == .playing, isActive: model.isVisible)
						.id(model.url)
				}
			case .unavailable:
				message(Text("Not available for this track"))
			}
		}
	}

	private func message(_ text: Text) -> some View {
		text.font(.caption).foregroundColor(.secondary)
	}
}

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
