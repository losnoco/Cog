//
//  CogApp.swift
//  Cog (iOS)
//

import CogAudio
import CogPlaylist
import SwiftUI

@main
struct CogApp: App {
	@StateObject private var player: Player
	@StateObject private var locations: MusicLocations
	@StateObject private var ui: AppUI

	init() {
		// Before the engine and the plugins read them.
		Self.registerDefaults()
		Speed.registerDefaults()
		// The plugins register now rather than on the first play.
		_ = PluginController.shared()
		let store: PlaylistStore
		do {
			store = try PlaylistStore()
		} catch {
			// A store that will not open is unusable; start one in memory so
			// the app still plays, and say why in the log.
			NSLog("Could not open the playlist store: \(error)")
			store = try! PlaylistStore(inMemory: true)
		}
		PlaylistController.container = store.container
		let model = PlaylistModel(store: store)
		MusicImporter.relocateMovedContainer(in: model)
		MusicImporter.removeAppleDoubleFiles(in: model)
		let locations = MusicLocations()
		locations.restore(in: model)
		SoundFontAccess.restore()
		let ui = AppUI()
		locations.folderPicker = { folder, completion in
			Task { @MainActor in ui.requestFolder(folder, completion: completion) }
		}
		let player = Player(model: model)
		player.loader.sandbox = locations
		_locations = StateObject(wrappedValue: locations)
		_ui = StateObject(wrappedValue: ui)
		_player = StateObject(wrappedValue: player)
	}

	/// The macOS app's defaults (AppController's initDefaults) that the
	/// engine and the plugins read. Without them the synth formats get a
	/// length, fade and sample rate of zero, and end as soon as they start.
	private static func registerDefaults() {
		UserDefaults.standard.register(defaults: [
			"volumeScaling": "albumGainWithPeak",
			"resampling": "cubic",
			"midiPlugin": "Spessa",
			"midi.flavor": "default",
			"httpStreamingBufferSize": 0x40000,
			"enableLrclib": false,
			"lrclibUrl": "https://lrclib.net",
			"synthDefaultSeconds": 150.0,
			"synthDefaultFadeSeconds": 8.0,
			"synthDefaultLoopCount": 2,
			"synthSampleRate": 44100,
			// The Mac halves this to spare the CPU and has a setting for it.
			"visualizerFrameRate": 60,
			"alwaysStopAfterCurrent": false,
			"stopWhenQueueEmpties": false,
			"suspendOutputOnPause": true,
			"enableFading": true,
			"waveformSeekBar": true,
			"waveformLogScale": false,
			"waveformRectified": true,
		])
	}

	/// A file opened in Cog from Files or another app: added to the playlist
	/// and played, as the macOS app does by default (enqueueAndPlay). One
	/// the playlist has already plays from where it is.
	@MainActor
	private func open(_ url: URL) async {
		let url = MusicImporter.keepInbox(url)
		let model = player.model
		var entries = await player.loader.add(locations.add([url]), skippingExisting: true)
		if entries.isEmpty {
			let identity = PlaylistLoader.identity(url)
			entries = model.entries.filter { $0.url.map(PlaylistLoader.identity) == identity }
		}
		guard let first = entries.first else { return }
		player.play(first)
		ui.reveal(entries)
	}

	var body: some Scene {
		WindowGroup {
			ContentView()
				.environmentObject(player)
				.environmentObject(player.model)
				.environmentObject(player.equalizer)
				.environmentObject(locations)
				.environmentObject(ui)
				.onOpenURL { url in
					Task { await open(url) }
				}
		}
		.commands {
			CogCommands(player: player, model: player.model, ui: ui)
		}
	}
}
