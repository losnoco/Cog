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
