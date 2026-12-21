//
//  NowPlayingView.swift
//  Cog (iOS)
//

import AVKit
import CogAudio
import CogPlaylist
import SwiftUI

extension Animation {
	/// How every control in Now Playing and the mini player changes, and how
	/// the cards come and go, so what moves together eases together.
	static let controls = Animation.spring(duration: 0.4)
}

/// The bar above the tab of whatever plays; tapped, it opens Now Playing.
struct MiniPlayerView: View {
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@Environment(\.colorScheme) private var colorScheme
	/// The playing album's colors, as Now Playing has them.
	@State private var palette: ArtworkPalette?
	@AppStorage("nowPlayingAlwaysDark") private var alwaysDark = false

	var body: some View {
		HStack(spacing: 12) {
			if let entry = model.currentEntry {
				ArtworkView(entry: entry, size: 40, cornerRadius: 4, crossfades: true)
			}
			// The next track's title and artist blur in over the last's.
			ZStack(alignment: .leading) {
				VStack(alignment: .leading, spacing: 2) {
					Text(model.currentEntry?.title ?? "")
						.font(.subheadline.weight(.semibold))
						.lineLimit(1)
					if let artist = model.currentEntry?.artist {
						Text(artist)
							.font(.caption)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
				}
				.id(model.currentEntry?.objectID)
				.transition(.blurReplace)
			}
			.animation(.easeInOut(duration: 0.35), value: model.currentEntry?.objectID)
			Spacer()
			Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
				player.togglePlayPause()
			}
			.contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer), options: .nonRepeating))
			.animation(.controls, value: player.isPlaying)
			Button("Next", systemImage: "forward.fill") { player.next() }
		}
		.labelStyle(.iconOnly)
		.font(.title3)
		.padding(.horizontal)
		.padding(.vertical, 10)
		.modifier(MiniPlayerBackground(palette: palette))
		.tint(palette?.accent)
		.environment(\.colorScheme, palette == nil && !alwaysDark ? colorScheme : .dark)
		.albumPalette($palette, of: model.currentEntry)
	}
}

/// The mini player's background. With Liquid Glass, a capsule of it that
/// floats over the playlist, in the album's colors; before it, a bar to the
/// screen's edges.
private struct MiniPlayerBackground: ViewModifier {
	let palette: ArtworkPalette?

	func body(content: Content) -> some View {
		if #available(iOS 26, *) {
			content
				// From one album's color to the next's, as AlbumGradient fades.
				.animation(.easeInOut(duration: 0.6)) {
					$0.glassEffect(.regular.tint(palette?.bottom.opacity(0.6)).interactive(), in: .capsule)
				}
				.contentShape(.capsule)
				.contentShape(.contextMenuPreview, .capsule)
				.padding(.horizontal, 16)
				.padding(.bottom, 8)
		} else {
			content
				.background {
					// To the screen's edges: under the home indicator, and
					// beside the Dynamic Island in landscape.
					ZStack {
						Rectangle().fill(.bar)
						AlbumGradient(palette: palette, startPoint: .leading, endPoint: .trailing)
					}
					.ignoresSafeArea(edges: [.horizontal, .bottom])
				}
				.contentShape(Rectangle())
		}
	}
}

struct NowPlayingView: View {
	/// Beside the playlist on a large screen, rather than a sheet over it.
	var isEmbedded = false
	/// The controls under what plays; without them while a bar of the
	/// playlist's has them, as when the Duo stands like a laptop.
	var showsControls = true
	/// The seek bar under what plays; without it while the controls take
	/// the Duo's lower half, standing like a laptop, and have it there.
	var showsProgress = true
	/// The equalizer, speed, lyrics and Info open in the pane across an
	/// iPhone Duo's fold, rather than here as cards or sheets.
	var panelsElsewhere = false
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@Environment(\.dismiss) private var dismiss
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.verticalSizeClass) private var verticalSizeClass
	@EnvironmentObject private var ui: AppUI
	@AppStorage("showsVisualizer") private var showsVisualizer = false
	@AppStorage("visualizerStyle") private var visualizerStyle = VisualizerStyle.spectrum
	@AppStorage(VisualizerColor.spectrumBars.rawValue) private var spectrumBarColor: Data?
	@AppStorage(VisualizerColor.spectrumPeaks.rawValue) private var spectrumPeakColor: Data?
	@AppStorage(VisualizerColor.waveform.rawValue) private var waveformColor: Data?
	@AppStorage("waveformVisualizerMode") private var waveformMode = WaveformView.Mode.oscilloscope
	@AppStorage("nowPlayingAlwaysDark") private var alwaysDark = false
	/// The playing album's colors; nil without art, for the usual look.
	@State private var palette: ArtworkPalette?
	/// How tall Now Playing is, which says how much room the cards have.
	@State private var height: CGFloat = 0
	/// Whether the controls show, following `showsControls` in a
	/// transaction of its own: changed with the pane's size, in the same
	/// update, they would appear at once, unanimated. Nil until it changes.
	@State private var controlsShown: Bool?

	var body: some View {
		Group {
			// Embedded, it shows no bars, so it has no stack of its own: on an
			// iPhone Duo a stack would keep room for a vertical bar that is
			// never there, an empty strip beside the fold.
			if isEmbedded {
				content
			} else {
				NavigationStack {
					content
				}
			}
		}
		// Light on the album's dark colors, in its accent, and dark without
		// art if the setting says so.
		.tint(palette?.accent)
		.environment(\.colorScheme, palette == nil && !alwaysDark ? colorScheme : .dark)
		.albumPalette($palette, of: model.currentEntry)
		// The Mac (Designed for iPad) bridge reads the cover's preferences
		// before the environment reaches it; hand it the objects it needs.
		.fullScreenCover(isPresented: $ui.showsTerrain) {
			TerrainFullScreen()
				.environmentObject(player)
				.environmentObject(model)
		}
	}

	@ViewBuilder private var content: some View {
		if isEmbedded && model.currentEntry == nil {
			ContentUnavailableView("Not Playing", systemImage: "music.note",
			                       description: Text("Choose a track in the playlist."))
		} else {
			layout
		}
	}

	private var layout: some View {
		VStack(spacing: 0) {
			main
				// On a phone on its side the art and controls take the whole
				// height, centered in it: the Done button floats over the
				// corner above the controls rather than taking a bar's worth
				// of room, and the home indicator's strip is used too.
				.ignoresSafeArea(.container, edges: !isEmbedded && verticalSizeClass == .compact ? .vertical : [])
			// Beside the playlist, the equalizer, speed and lyrics open in the
			// room below, rather than in sheets over everything.
			if cardsFit && (ui.showsEqualizer || ui.showsSpeed || ui.showsLyrics || ui.showsTrackMap || ui.showsInfo) {
				panels
					.transition(.move(edge: .bottom).combined(with: .opacity))
			}
		}
		.animation(.controls, value: ui.showsEqualizer)
		.animation(.controls, value: ui.showsSpeed)
		.animation(.controls, value: ui.showsLyrics)
		.animation(.controls, value: ui.showsTrackMap)
		.animation(.controls, value: ui.showsInfo)
		.onChange(of: showsControls) { _, shows in
			withAnimation(.controls) { controlsShown = shows }
		}
		.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
		.background {
			// Dark without art too: over a light pane or sheet, the dark
			// background is drawn here.
			ZStack {
				if palette == nil && alwaysDark {
					Color(uiColor: .systemBackground)
				}
				AlbumGradient(palette: palette, startPoint: .top, endPoint: .bottom)
			}
			.ignoresSafeArea()
		}
		.toolbar {
			if !isEmbedded {
				ToolbarItem(placement: .topBarLeading) {
					Button("Info", systemImage: "info.circle") { ui.showsInfo = true }
						.disabled(model.currentEntry == nil)
				}
				ToolbarItem(placement: .topBarTrailing) {
					Button("Done") { dismiss() }
				}
			}
		}
		.toolbar(isEmbedded ? .hidden : .automatic, for: .navigationBar)
		.toolbarBackground(palette == nil ? .automatic : .hidden, for: .navigationBar)
		.sheet(isPresented: sheet($ui.showsEqualizer)) {
			EqualizerView()
				.albumSheet()
		}
		.sheet(isPresented: sheet($ui.showsSpeed)) {
			SpeedView()
				.albumSheet()
		}
		.sheet(isPresented: sheet($ui.showsLyrics)) {
			if let entry = model.currentEntry {
				LyricsView(entry: entry)
					.albumSheet()
			}
		}
		.sheet(isPresented: sheet($ui.showsTrackMap)) {
			if let entry = model.currentEntry {
				TrackMapSheet(entry: entry)
					.albumSheet()
			}
		}
		// Beside the playlist, a card, or a sheet where cards do not fit;
		// over it, pushed in Now Playing's own stack. (A zoom out of the art
		// hid the whole sheet while it ran.)
		.sheet(isPresented: Binding(get: { ui.showsInfo && isEmbedded && !cardsFit && !panelsElsewhere }, set: { ui.showsInfo = $0 })) {
			if let entry = model.currentEntry {
				InfoView(entry: entry)
					.albumSheet()
			}
		}
		.navigationDestination(isPresented: Binding(get: { ui.showsInfo && !isEmbedded }, set: { ui.showsInfo = $0 })) {
			if let entry = model.currentEntry {
				InfoView(entry: entry, presentation: .page, rowBackground: palette == nil ? nil : .white.opacity(0.1))
					// Opaque from the first frame, not faded in as AlbumGradient
					// is: the push slides in a whole page.
					.background {
						if let palette {
							LinearGradient(colors: [palette.top, palette.bottom], startPoint: .top, endPoint: .bottom)
								.background(.black)
								.ignoresSafeArea()
						}
					}
			}
		}
		.onChange(of: model.currentEntry == nil) { _, ended in
			if ended { ui.showsInfo = false }
		}
	}

	/// The art, what plays and the controls, in whatever room is left.
	private var main: some View {
		GeometryReader { geometry in
			// Side by side the art is as tall as there is room for; stacked,
			// it leaves room below for what plays and the controls.
			let besideSize = min(geometry.size.height - 32, geometry.size.width * 0.42)
			let stackedSize = min(geometry.size.width - 64, geometry.size.height * 0.45, isEmbedded ? 560 : 360)
			// Whichever shows the larger art: a phone on its side goes side by
			// side, but Now Playing beside the playlist only a little wider
			// than tall, as with More Space in landscape, stays stacked.
			let landscape = besideSize > stackedSize
			// One tree in either orientation, only its layout switching, so
			// the art, info and controls keep their identity and move
			// rather than being rebuilt.
			let layout = landscape ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 24))
			layout {
				artwork(size: landscape ? besideSize : stackedSize)
				VStack(spacing: landscape ? 16 : 24) {
					info
					// Smaller only on a phone on its side. Beside the playlist
					// they keep their size when a card turns the layout: a new
					// font would replace Play's and Repeat's glyphs on the
					// symbol effect's own clock, out of step with the move.
					if controlsShown ?? showsControls {
						NowPlayingControls(compact: landscape && !isEmbedded, isEmbedded: isEmbedded, palette: palette)
					}
				}
				// Stacked in a wide pane, the slider and the buttons kept to a
				// width they can be taken in at a glance.
				.frame(maxWidth: landscape ? .infinity : 720)
			}
			.padding(.horizontal, landscape ? 24 : 0)
			.frame(width: geometry.size.width, height: geometry.size.height)
			// Beside the playlist the pane changes width as an iPhone Duo's
			// hinge moves, in updates that come unanimated; the art, text and
			// controls follow it smoothly. Not in a sheet, whose size settles
			// as it opens.
			.animation(isEmbedded ? .controls : nil, value: geometry.size.width)
		}
	}

	/// A sheet's binding: shown only where the cards are not, here or
	/// across the fold.
	private func sheet(_ shows: Binding<Bool>) -> Binding<Bool> {
		Binding(get: { shows.wrappedValue && !cardsFit && !panelsElsewhere }, set: { shows.wrappedValue = $0 })
	}

	/// The cards' height: up to 440 points, leaving the art and controls
	/// the 300 they need side by side.
	private var cardHeight: CGFloat {
		min(440, height - 300)
	}

	/// Beside the playlist, in a window tall enough for cards worth having;
	/// otherwise the equalizer, speed and lyrics open in sheets.
	private var cardsFit: Bool {
		isEmbedded && !panelsElsewhere && cardHeight >= 220
	}

	/// The equalizer, speed and lyrics as cards, side by side, below.
	private var panels: some View {
		PlaybackPanels(palette: palette)
			.frame(height: max(cardHeight - 16, 0))
			.padding([.horizontal, .bottom], 16)
	}

	@ViewBuilder private func artwork(size: CGFloat) -> some View {
		if let entry = model.currentEntry {
			ArtworkView(entry: entry, size: max(size, 0), cornerRadius: 16)
				// The spectrum, the waveform or the VU meter rises over the
				// art's lower half, darkened to carry it.
				.overlay(alignment: .bottom) {
					if showsVisualizer {
						ZStack {
							switch visualizerStyle {
							case .spectrum:
								SpectrumView(isPlaying: player.isPlaying,
								             barColor: VisualizerColor.spectrumBars.resolved(spectrumBarColor, palette: palette),
								             peakColor: VisualizerColor.spectrumPeaks.resolved(spectrumPeakColor, palette: palette))
									.padding(.horizontal, 12)
							case .waveform:
								WaveformView(isPlaying: player.isPlaying,
								             lineColor: VisualizerColor.waveform.resolved(waveformColor, palette: palette),
								             mode: waveformMode)
									.padding(.horizontal, 12)
									.padding(.vertical, 8)
									// A tap switches between the trace and the envelope.
									.contentShape(Rectangle())
									.onTapGesture { waveformMode = waveformMode == .oscilloscope ? .envelope : .oscilloscope }
							case .vuMeter:
								NowPlayingVUMeter()
									.padding(.horizontal, 4)
							}
						}
						.frame(height: max(size, 0) * 0.45)
						.background(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom))
						.clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 16, bottomTrailingRadius: 16))
						.transition(.opacity)
					}
				}
				.animation(.controls, value: showsVisualizer)
				.animation(.controls, value: visualizerStyle)
				.shadow(radius: 12, y: 4)
				// Beside the playlist, held: what plays, found in it.
				.contextMenu {
					if isEmbedded {
						Button("Go to Current Track", systemImage: "scope") { ui.revealCurrent(of: model) }
					}
				}
		}
	}

	/// Title, artist and album, and the position.
	@ViewBuilder private var info: some View {
		if let entry = model.currentEntry {
			VStack(spacing: 4) {
				Text(entry.title)
					.font(.title2.bold())
					.lineLimit(2)
				Text([entry.artist, entry.album].compactMap { $0 }.joined(separator: " — "))
					.foregroundStyle(.secondary)
					.lineLimit(1)
			}
			// Rewrapped as the pane changes width, the words move to their
			// new lines rather than jumping there.
			.contentTransition(.interpolate)
			.multilineTextAlignment(.center)
			.padding(.horizontal)

			if showsProgress {
				ProgressBar(clock: player.clock, waveform: player.waveform, entry: entry, tint: palette?.accent)
					.transition(.opacity)
			}
		}
	}
}

private extension View {
	/// Drawn at its size and scaled by `scale`, taking only the scaled room:
	/// a scale grows and shrinks smoothly, where a font changed instead
	/// swaps the glyphs.
	func shrunk(_ scale: CGFloat) -> some View {
		modifier(Shrunk(scale: scale))
	}
}

private struct Shrunk: ViewModifier {
	let scale: CGFloat
	/// The unscaled size; zero until measured.
	@State private var size = CGSize.zero

	func body(content: Content) -> some View {
		content
			.fixedSize()
			.onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
			.scaleEffect(scale)
			.frame(width: size == .zero ? nil : size.width * scale,
			       height: size == .zero ? nil : size.height * scale)
	}
}

/// The controls while an iPhone Duo stands like a laptop, on the half that
/// lies flat: a glass bar at the playlist's foot, or, expanded, the same
/// bar grown over the whole half, at full size over the album's colors as
/// Now Playing above it.
struct StandingControls: View {
	let expanded: Bool
	/// The fold's height above the half, which the album's color fills too
	/// when expanded: one surface from the art down.
	let foldHeight: CGFloat
	/// Expands the bar over the playlist, or brings the playlist back.
	let toggle: () -> Void
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@Environment(\.colorScheme) private var colorScheme
	@AppStorage("nowPlayingAlwaysDark") private var alwaysDark = false
	@State private var palette: ArtworkPalette?

	var body: some View {
		// One view throughout, so its frame, corners and controls grow and
		// shrink in a single move rather than one view replacing another.
		let shape = RoundedRectangle(cornerRadius: expanded ? 0 : 28, style: .continuous)
		VStack(spacing: 24) {
			// Expanded, the seek bar comes down from Now Playing, as on its own
			// it has the controls under it.
			if expanded, let entry = model.currentEntry {
				ProgressBar(clock: player.clock, waveform: player.waveform, entry: entry, tint: palette?.accent)
					.transition(.opacity)
			}
			NowPlayingControls(compact: !expanded, isEmbedded: true, palette: expanded ? palette : nil)
		}
			.frame(maxWidth: expanded ? 720 : nil)
			.padding(.vertical, 12)
			.frame(maxWidth: .infinity, maxHeight: expanded ? .infinity : nil)
			.overlay(alignment: .topTrailing) {
				Button(expanded ? "Show Playlist" : "Hide Playlist",
				       systemImage: expanded ? "music.note.list" : "rectangle.expand.vertical",
				       action: toggle)
					.labelStyle(.iconOnly)
					.font(expanded ? .title2 : .body)
					.foregroundStyle(.secondary)
					.contentTransition(.symbolEffect(.replace))
					.padding(.top, expanded ? 16 : 10)
					.padding(.trailing, 16)
			}
			.background {
				ZStack {
					glass(in: shape)
					// The album's color fades in over the glass as it grows: the
					// one Now Playing's ends in at the fold, over the fold as
					// well, so the art's colors run on down. Opaque without art
					// too, the playlist being underneath.
					ZStack {
						Color(uiColor: .systemBackground)
						palette?.bottom
					}
					.animation(.easeInOut(duration: 0.6), value: palette)
					.clipShape(shape)
					.padding(.top, expanded ? -foldHeight : 0)
					.opacity(expanded ? 1 : 0)
				}
				.ignoresSafeArea(.container, edges: expanded ? .all : [])
			}
			.padding(.horizontal, expanded ? 0 : 16)
			.padding(.bottom, expanded ? 0 : 8)
			.tint(expanded ? palette?.accent : nil)
			.environment(\.colorScheme, expanded && (palette != nil || alwaysDark) ? .dark : colorScheme)
			// Here, whatever brings the change: one stored in the defaults
			// arrives outside the transaction that made it.
			.animation(.controls, value: expanded)
			.albumPalette($palette, of: model.currentEntry)
	}

	/// Liquid Glass, where the system has it; a material otherwise.
	@ViewBuilder private func glass(in shape: some Shape) -> some View {
		if #available(iOS 26.0, *) {
			Color.clear.glassEffect(.regular, in: shape)
		} else {
			shape.fill(.regularMaterial)
		}
	}
}

/// The equalizer, speed, lyrics and Info, as cards in a row below Now
/// Playing.
struct PlaybackPanels: View {
	/// The playing album's colors, which Info's rows are drawn over.
	var palette: ArtworkPalette?
	@EnvironmentObject private var model: PlaylistModel
	@EnvironmentObject private var ui: AppUI
	@EnvironmentObject private var equalizer: Equalizer
	@EnvironmentObject private var player: Player
	@State private var trackMapFullScreen = false

	var body: some View {
		HStack(alignment: .top, spacing: 16) {
			if ui.showsEqualizer {
				panel("Equalizer", close: { ui.showsEqualizer = false }) {
					Toggle("Equalizer", isOn: $equalizer.isEnabled)
						.labelsHidden()
				} trailing: {
					Button("Flat") { equalizer.flatten() }
						.disabled(!equalizer.isEnabled)
				} content: {
					ScrollView {
						EqualizerControls()
							.padding([.horizontal, .bottom])
					}
				}
			}
			if ui.showsSpeed {
				panel("Speed", close: { ui.showsSpeed = false }) {
					EmptyView()
				} trailing: {
					EmptyView()
				} content: {
					SpeedControls()
						.scrollContentBackground(.hidden)
				}
			}
			if ui.showsLyrics, let entry = model.currentEntry {
				panel("Lyrics", close: { ui.showsLyrics = false }) {
					EmptyView()
				} trailing: {
					EmptyView()
				} content: {
					LyricsText(entry: entry, playback: player.lyricsPlayback)
				}
			}
			if ui.showsTrackMap, let entry = model.currentEntry {
				panel("Track Map", close: { ui.showsTrackMap = false }) {
					EmptyView()
				} trailing: {
					TrackMapShowButton()
						.labelStyle(.iconOnly)
					TrackMapFullScreenButton(isPresented: $trackMapFullScreen)
						.labelStyle(.iconOnly)
				} content: {
					TrackMapPanel(entry: entry)
						.padding([.horizontal, .bottom], 12)
				}
				.trackMapFullScreen(isPresented: $trackMapFullScreen, entry: entry)
			}
			if ui.showsInfo, let entry = model.currentEntry {
				panel("Info", close: { ui.showsInfo = false }) {
					EmptyView()
				} trailing: {
					EmptyView()
				} content: {
					InfoView(entry: entry, presentation: .card, rowBackground: palette == nil ? nil : .white.opacity(0.1))
				}
			}
		}
	}

	/// A card: its title centered, what it offers on either side of it, and
	/// a close button at the end.
	private func panel<Leading: View, Trailing: View, Content: View>(
		_ title: LocalizedStringKey, close: @escaping () -> Void, @ViewBuilder leading: () -> Leading,
		@ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content
	) -> some View {
		VStack(spacing: 0) {
			ZStack {
				Text(title)
					.font(.headline)
				HStack(spacing: 16) {
					leading()
					Spacer()
					trailing()
					Button("Close", systemImage: "xmark.circle.fill", action: close)
						.labelStyle(.iconOnly)
						.font(.title2)
						.foregroundStyle(.secondary)
				}
			}
			.padding(.horizontal)
			.padding(.vertical, 12)
			content()
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
		.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
	}
}

struct PlaybackButtons: View {
	@EnvironmentObject private var player: Player
	let compact: Bool

	var body: some View {
		HStack(spacing: compact ? 40 : 48) {
			HoldButton("Previous", systemImage: "backward.fill", action: { player.previous() }) { held in
				held ? player.beginRewind() : player.endRewind()
			}
			.accessibilityAction(named: "Seek Backward") { player.seek(by: -5) }
			.shrunk(compact ? 28.0 / 34 : 1)
			Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.circle.fill" : "play.circle.fill") {
				player.togglePlayPause()
			}
			.font(.system(size: 64))
			// The circle stays; only the glyph inside turns into the other.
			.contentTransition(.symbolEffect(.replace.magic(fallback: .downUp.byLayer), options: .nonRepeating))
			.animation(.controls, value: player.isPlaying)
			.shrunk(compact ? 0.75 : 1)
			HoldButton("Next", systemImage: "forward.fill", action: { player.next() }) { held in
				held ? player.beginFastForward() : player.endFastForward()
			}
			.accessibilityAction(named: "Seek Forward") { player.seek(by: 5) }
			.shrunk(compact ? 28.0 / 34 : 1)
		}
		// One size, scaled down when compact: a smaller font would fade
		// Play's and Repeat's glyphs out and in, on the symbol effect's
		// own clock, rather than letting them shrink and grow.
		.font(.largeTitle)
		.labelStyle(.iconOnly)
	}
}

/// Transport, then the modes and the rest; smaller where room is short.
/// Under what plays in Now Playing, or in a bar along the playlist's foot
/// while the Duo stands like a laptop.
struct NowPlayingControls: View {
	let compact: Bool
	/// Beside the playlist, where Info opens from the menu rather than from
	/// a toolbar.
	let isEmbedded: Bool
	/// The playing album's colors, which the transport's shadow allows for.
	let palette: ArtworkPalette?
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@EnvironmentObject private var ui: AppUI
	@EnvironmentObject private var equalizer: Equalizer
	@AppStorage("rubberbandEngine") private var speedEngine = "varispeed"
	@AppStorage("tempo") private var tempo = 1.0
	@AppStorage("pitch") private var pitch = 1.0
	@AppStorage("showsVisualizer") private var showsVisualizer = false
	@AppStorage("visualizerStyle") private var visualizerStyle = VisualizerStyle.spectrum

	var body: some View {
		VStack(spacing: compact ? 12 : 24) {
			PlaybackButtons(compact: compact)
			// Lifted off the art's colors, or the plain background.
			.shadow(color: .black.opacity(palette == nil ? 0.18 : 0.35), radius: compact ? 4 : 6, y: compact ? 2 : 3)

			// Each button an equal share of the width. What is used less sits
			// in the menu, where it is named rather than only drawn.
			HStack(spacing: 0) {
				Button { model.toggleShuffle() } label: {
					Label("Shuffle", systemImage: "shuffle")
						.overlay(alignment: .topTrailing) {
							if model.shuffleMode == .albums { ModeBadge(text: "A") }
						}
				}
				.foregroundStyle(state(model.shuffleMode != .off))
				.accessibilityValue(shuffleName(model.shuffleMode))
				// Each change shown: the color, and the badge growing in or out.
				.animation(.controls, value: model.shuffleMode)
				// Held, any mode at once, rather than tapping round to it.
				.contextMenu {
					Picker("Shuffle", selection: Binding(get: { model.shuffleMode }, set: { model.shuffleMode = $0 })) {
						ForEach([PlaylistShuffleMode.off, .albums, .all], id: \.self) { Text(shuffleName($0)).tag($0) }
					}
				}
				.shrunk(compact ? 20.0 / 22 : 1)
				.frame(maxWidth: .infinity)
				Button { model.toggleRepeat() } label: {
					Label("Repeat", systemImage: model.repeatMode == .one ? "repeat.1" : "repeat")
						.overlay(alignment: .topTrailing) {
							if model.repeatMode == .album { ModeBadge(text: "A") }
						}
				}
				.foregroundStyle(state(model.repeatMode != .none))
				.accessibilityValue(repeatName(model.repeatMode))
				// The 1 drawn in or out of the arrows as well.
				.contentTransition(.symbolEffect(.replace))
				.animation(.controls, value: model.repeatMode)
				.contextMenu {
					Picker("Repeat", selection: Binding(get: { model.repeatMode }, set: { model.repeatMode = $0 })) {
						ForEach([PlaylistRepeatMode.none, .one, .album, .all], id: \.self) { Text(repeatName($0)).tag($0) }
					}
				}
				.shrunk(compact ? 20.0 / 22 : 1)
				.frame(maxWidth: .infinity)
				Button("Lyrics", systemImage: "quote.bubble") { ui.showsLyrics.toggle() }
					.foregroundStyle(Color.secondary)
					.disabled(model.currentEntry == nil)
					.shrunk(compact ? 20.0 / 22 : 1)
				.frame(maxWidth: .infinity)
				// Over the playlist, Info is in the toolbar.
				if isEmbedded {
					Button("Info", systemImage: "info.circle") { ui.showsInfo.toggle() }
						.foregroundStyle(Color.secondary)
						.disabled(model.currentEntry == nil)
						.shrunk(compact ? 20.0 / 22 : 1)
				.frame(maxWidth: .infinity)
				}
				moreMenu
					.shrunk(compact ? 20.0 / 22 : 1)
				.frame(maxWidth: .infinity)
				RoutePicker()
					.frame(width: 32, height: 32)
					.frame(maxWidth: .infinity)
			}
			.padding(.horizontal, 12)
			.font(.title2)
		}
		.labelStyle(.iconOnly)
	}

	/// What an on-or-off button shows: the tint when on.
	private func state(_ on: Bool) -> AnyShapeStyle {
		on ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary)
	}

	/// Stop after this, the equalizer, speed and the visualizer. Lit while
	/// any of the first three changes what plays, as their buttons were.
	private var moreMenu: some View {
		let speedChanged = Speed.isChanged(engine: speedEngine, tempo: tempo, pitch: pitch)
		let stopsAfter = model.currentEntry?.stopAfter == true
		return Menu {
			Toggle("Stop After This", systemImage: "stop.circle",
			       isOn: Binding(get: { stopsAfter }, set: { _ in model.toggleStopAfterCurrent() }))
				.disabled(model.currentEntry == nil)
			Divider()
			Button { ui.showsEqualizer.toggle() } label: {
				Label("Equalizer", systemImage: "slider.vertical.3")
				Text(equalizer.isEnabled ? "On" : "Off")
			}
			Button { ui.showsSpeed.toggle() } label: {
				Label("Speed", systemImage: "gauge.with.needle")
				Text(speedChanged ? "On" : "Off")
			}
			if TrackAnalysisSettings.isAvailable {
				Button("Track Map", systemImage: "rectangle.split.3x1") { ui.showsTrackMap.toggle() }
					.disabled(model.currentEntry == nil)
			}
			Button("3D Visualizer", systemImage: "cube") { ui.showsTerrain = true }
			Picker(selection: visualizer) {
				Text("Off").tag(VisualizerStyle?.none)
				Text("Spectrum").tag(VisualizerStyle?.some(.spectrum))
				Text("Waveform").tag(VisualizerStyle?.some(.waveform))
				Text("VU Meter").tag(VisualizerStyle?.some(.vuMeter))
			} label: {
				Label("Visualizer", systemImage: "waveform")
			}
			.pickerStyle(.menu)
		} label: {
			Label("More", systemImage: "ellipsis.circle")
				.labelStyle(.iconOnly)
		}
		// The items named, though the row around shows only icons.
		.labelStyle(.titleAndIcon)
		.foregroundStyle(state(equalizer.isEnabled || speedChanged || stopsAfter))
	}

	/// The visualizer's style, or nil while it is off.
	private var visualizer: Binding<VisualizerStyle?> {
		Binding(get: { showsVisualizer ? visualizerStyle : nil }, set: { style in
			if let style {
				visualizerStyle = style
			}
			showsVisualizer = style != nil
		})
	}

	private func shuffleName(_ mode: PlaylistShuffleMode) -> LocalizedStringKey {
		switch mode {
		case .off: "Off"
		case .albums: "Albums"
		case .all: "All"
		}
	}

	private func repeatName(_ mode: PlaylistRepeatMode) -> LocalizedStringKey {
		switch mode {
		case .none: "Off"
		case .one: "One"
		case .album: "Album"
		case .all: "All"
		}
	}
}

/// A mode's letter in a filled circle on the corner of its button's icon,
/// inside the button so it is drawn, pressed and dimmed with it.
private struct ModeBadge: View {
	let text: String

	var body: some View {
		Text(text)
			.font(.system(size: 9, weight: .heavy))
			.foregroundStyle(.background)
			.frame(minWidth: 14, minHeight: 14)
			.background(.tint, in: .circle)
			.offset(x: 8, y: -6)
			.transition(.scale.combined(with: .opacity))
			// The button's value names the mode.
			.accessibilityHidden(true)
	}
}

/// A button that acts when tapped, and does something else for as long as
/// it is held instead: Next fast-forwards, Previous rewinds.
private struct HoldButton: View {
	let title: LocalizedStringKey
	let systemImage: String
	let action: () -> Void
	let hold: (Bool) -> Void
	/// Held long enough, and not yet let go.
	@State private var holding = false
	/// The tap that ends a hold, which must not act as well.
	@State private var swallowsTap = false
	@State private var waiting: Task<Void, Never>?

	init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void, hold: @escaping (Bool) -> Void) {
		self.title = title
		self.systemImage = systemImage
		self.action = action
		self.hold = hold
	}

	var body: some View {
		Button(title, systemImage: systemImage) {
			if swallowsTap {
				swallowsTap = false
			} else {
				action()
			}
		}
		// Whether the release or the tap arrives first, each flag says what
		// is left to do.
		.buttonStyle(PressReporting { pressed in
			if pressed {
				swallowsTap = false
				waiting = Task {
					try? await Task.sleep(for: .seconds(0.4))
					guard !Task.isCancelled else { return }
					holding = true
					swallowsTap = true
					hold(true)
				}
			} else {
				waiting?.cancel()
				if holding {
					holding = false
					hold(false)
				}
			}
		})
		.sensoryFeedback(.impact, trigger: holding) { _, now in now }
	}
}

/// The plain look of a tinted button, telling when it is pressed and let go.
private struct PressReporting: ButtonStyle {
	let report: (Bool) -> Void

	func makeBody(configuration: Configuration) -> some View {
		configuration.label
			.foregroundStyle(.tint)
			.opacity(configuration.isPressed ? 0.4 : 1)
			.onChange(of: configuration.isPressed) { _, pressed in report(pressed) }
	}
}

/// The position slider: the one part of Now Playing that follows the clock.
struct ProgressBar: View {
	@ObservedObject var clock: PlaybackClock
	@ObservedObject var waveform: WaveformModel
	let entry: PlaylistEntry
	/// The album's accent, which a UIKit slider cannot take from the
	/// environment's tint.
	let tint: Color?
	@EnvironmentObject private var player: Player
	/// The slider's value while dragged; nil follows playback.
	@State private var scrubbing: Double?
	@AppStorage(WaveformModel.enabledKey) private var showWaveform = true
	@AppStorage(WaveformModel.logScaleKey) private var logScale = false
	@AppStorage(WaveformModel.rectifiedKey) private var rectified = true
	/// What the times take at either end of their row.
	@ScaledMetric(relativeTo: .caption) private var timeWidth = 60.0

	private var length: Double { entry.length.doubleValue }

	var body: some View {
		VStack(spacing: 4) {
			ScrubbingSlider(value: Binding(get: { scrubbing ?? clock.position }, set: { scrubbing = $0 }),
			                range: 0...max(length, 1), tint: tint, waveform: showWaveform ? waveform.waveform : nil,
			                sections: waveform.sections, logScale: logScale, rectified: rectified) { editing in
				if !editing, let target = scrubbing {
					player.seek(to: target)
					scrubbing = nil
				}
			}
			.disabled(length <= 0)
			ZStack {
				HStack {
					Text(formatTime(scrubbing ?? clock.position))
					Spacer()
					Text("-" + formatTime(max(0, length - (scrubbing ?? clock.position))))
				}
				// Centered on the row, however wide the times are.
				AudioFormatLabel(entry: entry)
					.padding(.horizontal, timeWidth)
			}
			.font(.caption.monospacedDigit())
			.foregroundStyle(.secondary)
			// The waveform settings, on the times rather than the slider,
			// where holding the thumb before a drag would open them.
			.contentShape(Rectangle())
			.contextMenu {
				Toggle("Show Waveform", isOn: $showWaveform)
				Toggle("Logarithmic Scale", isOn: $logScale)
					.disabled(!showWaveform)
				Toggle("Rectified", isOn: $rectified)
					.disabled(!showWaveform)
			}
		}
		.padding(.horizontal, 24)
	}
}

/// The entry's format, as "ALAC · 24-bit/96 kHz · 2116 kbps", without the
/// bitrate where that will not fit. A view of its own so that the clock's
/// ticks do not format it again.
private struct AudioFormatLabel: View {
	@ObservedObject var entry: PlaylistEntry

	var body: some View {
		ViewThatFits(in: .horizontal) {
			Text(verbatim: summary(withBitrate: true))
			Text(verbatim: summary(withBitrate: false))
		}
		.lineLimit(1)
	}

	/// What the entry reports, leaving out what it does not.
	private func summary(withBitrate: Bool) -> String {
		// Lossy and synthesized audio have no depth of their own: what is
		// reported is the decoder's output.
		let hasDepth = entry.bitsPerSample > 0 && entry.encoding != "lossy" && entry.encoding != "synthesized"
		let depth = hasDepth ? String(localized: "\(Int(entry.bitsPerSample))-bit") : nil
		let rate = entry.sampleRate > 0 ? "\((entry.sampleRate / 1000).formatted(.number.precision(.fractionLength(0...3)))) kHz" : nil
		let quality = [depth, rate].compactMap { $0 }.joined(separator: "/")
		let bitrate = withBitrate && entry.bitrate > 0 ? "\(entry.bitrate) kbps" : nil
		return [entry.codec, quality, bitrate].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
	}
}

/// AirPlay and Bluetooth output, as the system offers them.
private struct RoutePicker: UIViewRepresentable {
	func makeUIView(context: Context) -> AVRoutePickerView {
		AVRoutePickerView()
	}

	func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

/// An album's colors as a gradient. Changing from one album's to the next's
/// fades; appearing, or a track without art, does not. Only the colors
/// animate, never the frame: an implicit animation would also move it, as
/// the layout settles while the sheet opens.
struct AlbumGradient: View {
	let palette: ArtworkPalette?
	let startPoint: UnitPoint
	let endPoint: UnitPoint
	@State private var shown: ArtworkPalette?

	var body: some View {
		LinearGradient(colors: [shown?.top ?? .clear, shown?.bottom ?? .clear], startPoint: startPoint, endPoint: endPoint)
			.opacity(shown == nil ? 0 : 1)
			.onAppear { shown = palette }
			.onChange(of: palette) { old, new in
				if old != nil, new != nil {
					withAnimation(.easeInOut(duration: 0.6)) { shown = new }
				} else {
					shown = new
				}
			}
	}
}

extension EnvironmentValues {
	/// What rows of a list or form take over the album's colors in a sheet;
	/// nil for the usual look.
	@Entry var albumRowBackground: Color?
}

extension View {
	/// A sheet in the colors of the album playing, as Now Playing is; the
	/// usual look without art.
	func albumSheet() -> some View {
		modifier(AlbumSheet())
	}
}

private struct AlbumSheet: ViewModifier {
	@EnvironmentObject private var model: PlaylistModel
	@Environment(\.colorScheme) private var colorScheme
	@State private var palette: ArtworkPalette?

	func body(content: Content) -> some View {
		content
			.scrollContentBackground(palette == nil ? .automatic : .hidden)
			.environment(\.albumRowBackground, palette == nil ? nil : .white.opacity(0.1))
			.tint(palette?.accent)
			.environment(\.colorScheme, palette == nil ? colorScheme : .dark)
			.presentationBackground {
				ZStack {
					Color(uiColor: .systemBackground)
					AlbumGradient(palette: palette, startPoint: .top, endPoint: .bottom)
				}
			}
			.albumPalette($palette, of: model.currentEntry)
	}
}
