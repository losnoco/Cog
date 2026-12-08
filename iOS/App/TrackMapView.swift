//
//  TrackMapView.swift
//  Cog (iOS)
//
//  The Track Map of what plays, as the macOS pane has it, in a card beside
//  Now Playing or a sheet: the drawing is the Mac's (TrackMapCanvas), and
//  this holds what comes before it: Music Analysis off, the track being
//  analyzed, or nothing to show. Either can open it full screen.
//

import CogAudio
import CogPlaylist
import SwiftUI

/// The map in a sheet, where there is no room for a card.
struct TrackMapSheet: View {
	@ObservedObject var entry: PlaylistEntry
	@Environment(\.dismiss) private var dismiss
	@State private var fullScreen = false

	var body: some View {
		NavigationStack {
			TrackMapPanel(entry: entry)
				.padding()
				.navigationTitle("Track Map")
				.navigationBarTitleDisplayMode(.inline)
				.toolbar {
					ToolbarItem(placement: .topBarLeading) {
						TrackMapFullScreenButton(isPresented: $fullScreen)
					}
					ToolbarItem(placement: .confirmationAction) {
						Button("Done") { dismiss() }
					}
				}
		}
		.presentationDetents([.medium, .large])
		.trackMapFullScreen(isPresented: $fullScreen, entry: entry)
	}
}

/// Opens the map full screen.
struct TrackMapFullScreenButton: View {
	@Binding var isPresented: Bool

	var body: some View {
		Button("Full Screen", systemImage: "arrow.up.left.and.arrow.down.right") { isPresented = true }
			.disabled(!TrackAnalysisSettings.isEnabled)
	}
}

extension View {
	/// The map of `entry`, full screen, while `isPresented`.
	func trackMapFullScreen(isPresented: Binding<Bool>, entry: PlaylistEntry) -> some View {
		fullScreenCover(isPresented: isPresented) {
			TrackMapFullScreen(entry: entry)
		}
	}
}

/// The map over the whole screen, a bar with the track's title and a close
/// button above it.
private struct TrackMapFullScreen: View {
	@ObservedObject var entry: PlaylistEntry
	@Environment(\.dismiss) private var dismiss

	var body: some View {
		VStack(spacing: 8) {
			HStack {
				Text(entry.title ?? "")
					.font(.headline)
					.lineLimit(1)
				Spacer()
				Button("Close", systemImage: "xmark") { dismiss() }
					.labelStyle(.iconOnly)
					.buttonStyle(.bordered)
					.buttonBorderShape(.circle)
			}
			.padding(.horizontal)
			TrackMapPanel(entry: entry)
				.padding([.horizontal, .bottom], 8)
		}
		.padding(.top, 8)
		.background(Color.black.ignoresSafeArea())
		.environment(\.colorScheme, .dark)
	}
}

/// The map of the entry playing, or what stands in for it.
struct TrackMapPanel: View {
	@ObservedObject var entry: PlaylistEntry
	@EnvironmentObject private var player: Player
	@Environment(\.scenePhase) private var scenePhase

	@State private var enabled = TrackAnalysisSettings.isEnabled
	@State private var phase = Phase.loading
	@State private var fraction: Double?
	@State private var confirming = false
	@State private var isShown = false

	private enum Phase {
		case loading
		case found(TrackMap)
		/// Nothing found: a stream, or a file that would not decode.
		case unavailable
	}

	private struct Load: Equatable {
		let url: URL?
		let enabled: Bool
	}

	var body: some View {
		ZStack {
			RoundedRectangle(cornerRadius: 12)
				.fill(.black.opacity(0.35))
			content
				.clipShape(RoundedRectangle(cornerRadius: 12))
		}
		.onAppear { isShown = true }
		.onDisappear { isShown = false }
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.didChangeNotification)) { _ in
			enabled = TrackAnalysisSettings.isEnabled
		}
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.progressNotification)) { note in
			guard note.userInfo?[TrackAnalysisSettings.urlKey] as? URL == entry.url else { return }
			fraction = note.userInfo?[TrackAnalysisSettings.fractionKey] as? Double
		}
		.task(id: Load(url: entry.url, enabled: enabled)) {
			fraction = nil
			guard enabled, let url = entry.url else {
				phase = .unavailable
				return
			}
			phase = .loading
			guard #available(iOS 27, *) else { return }
			let analysis = await TrackAnalysisCache.shared.analysis(for: url)
			// Moved on to another track meanwhile: that one's task shows it.
			guard !Task.isCancelled else { return }
			phase = analysis.map { .found(TrackMap($0)) } ?? .unavailable
		}
		.alert("Turn On Music Analysis?", isPresented: $confirming) {
			Button("Turn On") { TrackAnalysisSettings.setEnabled(true) }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("Cog will find each track’s tempo, key, loudness and vocals. Everything stays on this device: nothing is sent to Apple, to Cog’s developers, or to anyone. You can turn it off in Settings, which deletes the results.")
		}
	}

	@ViewBuilder private var content: some View {
		if !enabled {
			VStack(spacing: 8) {
				Button("Turn On Music Analysis…") { confirming = true }
				Text("The Track Map shows the playing track’s sections, instruments and loudness. Analysis runs on this device; nothing is sent anywhere.")
					.font(.caption)
					.foregroundStyle(.secondary)
					.multilineTextAlignment(.center)
			}
			.padding()
		} else {
			switch phase {
			case .loading:
				VStack(spacing: 8) {
					Text(fraction ?? 0 >= 1 ? "Finishing…" : "Analyzing…")
						.font(.caption)
						.foregroundStyle(.secondary)
					if let fraction, fraction < 1 {
						ProgressView(value: fraction)
					} else {
						ProgressView()
					}
				}
				.padding()
				.frame(maxWidth: 280)
			case let .found(map):
				// A new track starts whole, not at the last one's zoom.
				TrackMapCanvas(map: map, playback: playback, isPlaying: player.isPlaying,
				               isActive: isShown && scenePhase == .active)
					.id(entry.url)
			case .unavailable:
				Text("This track can’t be analyzed.")
					.font(.caption)
					.foregroundStyle(.secondary)
			}
		}
	}

	private var playback: TrackMapPlayback {
		let player = player
		let entry = entry
		return TrackMapPlayback(position: { player.audioPlayer.amountPlayed() },
		                        seek: { player.seek(to: $0) },
		                        canSeek: { entry.seekable })
	}
}
