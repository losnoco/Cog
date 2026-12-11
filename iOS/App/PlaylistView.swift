//
//  PlaylistView.swift
//  Cog (iOS)
//

import CogPlaylist
import SwiftUI
import UniformTypeIdentifiers

struct PlaylistView: View {
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@EnvironmentObject private var locations: MusicLocations
	@EnvironmentObject private var ui: AppUI
	@AppStorage("showsPlaylistArt") private var showsArt = true
	@AppStorage(TrackNumbering.key) private var numbering = TrackNumbering.off
	@State private var addingCount = 0
	@State private var confirmsClear = false
	@State private var query = ""
	/// An artist or album the search keeps to, from a row's menu.
	@State private var tokens: [SearchToken] = []
	@State private var urlText = ""
	/// The entry whose details are shown, as the macOS Info Inspector has
	/// them.
	@State private var infoEntry: PlaylistEntry?

	private var isSearching: Bool { !query.isEmpty || !tokens.isEmpty }

	/// The entries the search leaves, all of them when there is none.
	private var shown: [PlaylistEntry] {
		let terms = query.split(separator: " ").map(String.init)
		guard isSearching else { return model.entries }
		return model.entries.filter { entry in
			let text = [entry.title, entry.artist ?? "", entry.album ?? "", entry.albumartist ?? ""].joined(separator: " ")
			return terms.allSatisfy { text.localizedStandardContains($0) } && tokens.allSatisfy { $0.matches(entry) }
		}
	}

	/// Shows only what the artist or album of `entry` has, in the search.
	private func search(_ field: SearchToken.Field, of entry: PlaylistEntry) {
		guard let value = field == .artist ? entry.artist : entry.album, !value.isEmpty else { return }
		query = ""
		tokens = [SearchToken(field: field, value: value)]
		ui.searching = true
	}

	var body: some View {
		let positionDigits = max(2, String(model.entries.count).count)
		let multiDiscAlbums = numbering == .track ? TrackNumbering.multiDiscAlbums(in: model.entries) : []
		ScrollViewReader { proxy in
			List {
				ForEach(shown, id: \.objectID) { entry in
					Button {
						player.play(entry)
					} label: {
						EntryRow(entry: entry, numbering: numbering, positionDigits: positionDigits, multiDiscAlbums: multiDiscAlbums)
					}
					.listRowBackground(ui.added.contains(entry.objectID) ? Color.accentColor.opacity(0.2) : nil)
					.contextMenu {
						Button("Get Info", systemImage: "info.circle") { infoEntry = entry }
						Divider()
						Button("Search for Artist", systemImage: "music.mic") { search(.artist, of: entry) }
							.disabled(entry.artist?.isEmpty ?? true)
						Button("Search for Album", systemImage: "square.stack") { search(.album, of: entry) }
							.disabled(entry.album?.isEmpty ?? true)
						Divider()
						Menu("Add to Playlist", systemImage: "text.badge.plus") {
							ForEach(model.playlists.filter { $0 != model.shownPlaylist }, id: \.objectID) { playlist in
								Button(playlist.name ?? "") { model.copy([entry], to: playlist) }
							}
							Divider()
							Button("New Playlist…", systemImage: "plus") { ui.namingPlaylist = .new([entry]) }
						}
						Divider()
						Button("Remove", systemImage: "trash", role: .destructive) {
							model.remove(at: IndexSet(integer: Int(entry.index)))
						}
					}
					.swipeActions(edge: .leading) {
						Button(entry.queued ? "Unqueue" : "Queue", systemImage: entry.queued ? "text.badge.minus" : "text.badge.plus") {
							model.toggleQueued([entry])
						}
						.tint(.indigo)
					}
				}
				.onDelete { offsets in
					// Offsets into what is shown, which a search narrows.
					let entries = shown
					model.remove(at: IndexSet(offsets.map { Int(entries[$0].index) }))
				}
				.onMove(perform: !isSearching ? { model.move(fromOffsets: $0, toOffset: $1) } : nil)
				if !shown.isEmpty {
					Text(summary)
						.font(.footnote)
						.foregroundStyle(.secondary)
						.frame(maxWidth: .infinity)
						.listRowSeparator(.hidden)
				}
			}
			// What was just added, or what plays: shown (a search could hide it), scrolled
			// to, and highlighted for a moment. A new addition restarts it.
			.task(id: ui.revealsAdded) {
				guard ui.revealsAdded > 0 else { return }
				if isSearching {
					query = ""
					tokens = []
					ui.searching = false
				}
				// The rows appear in the next update.
				await Task.yield()
				if let first = model.entries.first(where: { ui.added.contains($0.objectID) }) {
					withAnimation { proxy.scrollTo(first.objectID, anchor: ui.added.count == 1 ? .center : .top) }
				}
				try? await Task.sleep(for: .seconds(2.5))
				guard !Task.isCancelled else { return }
				withAnimation(.easeOut(duration: 0.6)) { ui.clearAdded() }
			}
		}
		.searchable(text: $query, tokens: $tokens, isPresented: $ui.searching, prompt: "Title, Artist, Album") { token in
			Label(token.value, systemImage: token.field == .artist ? "music.mic" : "square.stack")
		}
		.listStyle(.plain)
		.navigationTitle(model.shownPlaylist?.name ?? Playlist.defaultName)
		.toolbarTitleMenu { PlaylistsMenu() }
		.toolbarTitleDisplayMode(.inline)
		.overlay {
			if model.entries.isEmpty && addingCount == 0 {
				ContentUnavailableView {
					Label("No Music", systemImage: "music.note.list")
				} description: {
					Text("Add files or folders from Files; they play where they are. Music copied into Cog's folder in the Files app or Finder can be added too.")
				} actions: {
					Button("Add Music") { ui.addsMusic = true }
						.buttonStyle(.borderedProminent)
				}
			}
		}
		.toolbar {
			ToolbarItem(placement: .topBarLeading) {
				EditButton()
			}
			ToolbarItemGroup(placement: .topBarTrailing) {
				if addingCount > 0 {
					ProgressView()
				}
				Button("Add Music", systemImage: "plus") { ui.addsMusic = true }
				Menu("More", systemImage: "ellipsis.circle") {
					Picker("Shuffle", systemImage: "shuffle", selection: Binding(get: { model.shuffleMode }, set: { model.shuffleMode = $0 })) {
						Text("Off").tag(PlaylistShuffleMode.off)
						Text("Albums").tag(PlaylistShuffleMode.albums)
						Text("All").tag(PlaylistShuffleMode.all)
					}
					.pickerStyle(.menu)
					Picker("Repeat", systemImage: "repeat", selection: Binding(get: { model.repeatMode }, set: { model.repeatMode = $0 })) {
						Text("Off").tag(PlaylistRepeatMode.none)
						Text("One").tag(PlaylistRepeatMode.one)
						Text("Album").tag(PlaylistRepeatMode.album)
						Text("All").tag(PlaylistRepeatMode.all)
					}
					.pickerStyle(.menu)
					Menu("Sort By", systemImage: "arrow.up.arrow.down") {
						Button("Title") { model.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending } }
						Button("Artist") { model.sort { Self.ordered(($0.artist ?? "", $0.album ?? "", $0.disc, $0.track), ($1.artist ?? "", $1.album ?? "", $1.disc, $1.track)) } }
						Button("Album") { model.sort { Self.ordered(($0.album ?? "", "", $0.disc, $0.track), ($1.album ?? "", "", $1.disc, $1.track)) } }
						Button("Length") { model.sort { $0.length.doubleValue < $1.length.doubleValue } }
						Button("File Name") { model.sort { $0.filename.localizedStandardCompare($1.filename) == .orderedAscending } }
					}
					Toggle("Album Art", systemImage: "photo", isOn: $showsArt)
					Picker("Numbers", systemImage: "number", selection: $numbering) {
						Text("Off").tag(TrackNumbering.off)
						Text("Position").tag(TrackNumbering.position)
						Text("Track").tag(TrackNumbering.track)
					}
					.pickerStyle(.menu)
					Button("Add from Cog's Folder", systemImage: "folder") { addMusicFolder() }
					Button("Add URL", systemImage: "link") { ui.addsURL = true }
					Button("Reload Tags", systemImage: "arrow.clockwise") {
						Task { await player.loader.loadInfo(for: model.entries) }
					}
					.disabled(model.entries.isEmpty)
					Divider()
					Button("Equalizer", systemImage: "slider.vertical.3") { ui.showsEqualizer = true }
					Button("Settings", systemImage: "gearshape") { ui.showsSettings = true }
					Button("Clear Playlist", systemImage: "trash", role: .destructive) { confirmsClear = true }
						.disabled(model.entries.isEmpty)
				}
			}
		}
		.fileImporter(isPresented: $ui.addsMusic, allowedContentTypes: [.item, .folder], allowsMultipleSelection: true) { result in
			guard case let .success(urls) = result else { return }
			Task { await add(locations.add(urls)) }
		}
		.confirmationDialog("Clear the playlist?", isPresented: $confirmsClear, titleVisibility: .visible) {
			Button("Clear Playlist", role: .destructive) {
				if model.playingPlaylist == model.shownPlaylist { player.stop() }
				model.removeAll()
			}
		}
		.sheet(isPresented: Binding(get: { infoEntry != nil }, set: { if !$0 { infoEntry = nil } })) {
			if let infoEntry {
				InfoView(entry: infoEntry)
			}
		}
		.sheet(isPresented: $ui.showsSettings) {
			SettingsView()
		}
		.sheet(isPresented: $ui.managesPlaylists) {
			PlaylistsView()
		}
		.playlistPrompts(isActive: !ui.managesPlaylists)
		.alert("Add URL", isPresented: $ui.addsURL) {
			TextField("https://", text: $urlText)
				.keyboardType(.URL)
				.textInputAutocapitalization(.never)
				.autocorrectionDisabled()
			Button("Add") {
				if let url = URL(string: urlText.trimmingCharacters(in: .whitespaces)), url.scheme != nil {
					Task { await add([url]) }
				}
				urlText = ""
			}
			Button("Cancel", role: .cancel) { urlText = "" }
		} message: {
			Text("A stream, a playlist or a file on the web.")
		}
	}

	/// "12 tracks, 48:03", for what is shown.
	private var summary: String {
		let entries = shown
		let total = entries.reduce(0) { $0 + $1.length.doubleValue }
		return String(localized: "\(entries.count) tracks, \(formatTime(total))", comment: "The playlist's footer: how many tracks, and their total length")
	}

	/// Tag order: text by Finder's rules, then disc and track as numbers.
	private static func ordered(_ a: (String, String, Int32, Int32), _ b: (String, String, Int32, Int32)) -> Bool {
		let first = a.0.localizedStandardCompare(b.0)
		if first != .orderedSame { return first == .orderedAscending }
		let second = a.1.localizedStandardCompare(b.1)
		if second != .orderedSame { return second == .orderedAscending }
		return (a.2, a.3) < (b.2, b.3)
	}

	private func add(_ urls: [URL]) async {
		addingCount += 1
		defer { addingCount -= 1 }
		ui.reveal(await player.loader.add(urls))
	}

	/// Every track in Cog's Music folder, its subfolders included, that the
	/// playlist does not have yet (files put there from Finder or the Files
	/// app).
	private func addMusicFolder() {
		Task {
			addingCount += 1
			defer { addingCount -= 1 }
			ui.reveal(await player.loader.add([MusicImporter.musicFolder], skippingExisting: true))
		}
	}
}

/// What number the playlist's rows show before the title.
enum TrackNumbering: String {
	static let key = "playlistNumbering"

	/// None.
	case off
	/// The row's place in the playlist: "01.", "02.", and so on.
	case position
	/// The track tag, after the disc tag on an album with more than one
	/// disc: "01", or "1.01" then "2.01".
	case track

	/// An album as the track numbering groups them: album artist (or
	/// artist) and album.
	static func albumKey(of entry: PlaylistEntry) -> String {
		(entry.albumartist ?? entry.artist ?? "") + "\u{1F}" + (entry.album ?? "")
	}

	/// The albums of `entries` that have a track on a disc after the first.
	static func multiDiscAlbums(in entries: [PlaylistEntry]) -> Set<String> {
		Set(entries.filter { $0.disc > 1 }.map(albumKey))
	}
}

private struct EntryRow: View {
	@ObservedObject var entry: PlaylistEntry
	let numbering: TrackNumbering
	/// How many digits a position has, so every row's lines up.
	let positionDigits: Int
	let multiDiscAlbums: Set<String>
	@EnvironmentObject private var player: Player
	@AppStorage("showsPlaylistArt") private var showsArt = true

	var body: some View {
		HStack(spacing: 12) {
			status
				.frame(width: 18)
			if showsArt {
				ArtworkView(entry: entry, size: 40, cornerRadius: 4)
			}
			if let number {
				Text(number)
					.monospacedDigit()
					.foregroundStyle(.secondary)
			}
			VStack(alignment: .leading, spacing: 2) {
				Text(entry.title)
					.lineLimit(1)
					.foregroundStyle(entry.error ? .secondary : .primary)
				if let subtitle {
					Text(subtitle)
						.font(.subheadline)
						.foregroundStyle(.secondary)
						.lineLimit(1)
				}
			}
			Spacer()
			if entry.length.doubleValue > 0 {
				Text(formatTime(entry.length.doubleValue))
					.font(.subheadline.monospacedDigit())
					.foregroundStyle(.secondary)
			}
		}
		.contentShape(Rectangle())
	}

	private var number: String? {
		switch numbering {
		case .off:
			return nil
		case .position:
			let position = String(entry.index + 1)
			return String(repeating: "0", count: max(0, positionDigits - position.count)) + position + "."
		case .track:
			guard entry.track > 0 else { return nil }
			if entry.disc > 0, multiDiscAlbums.contains(TrackNumbering.albumKey(of: entry)) {
				return String(format: "%d.%02d", entry.disc, entry.track)
			}
			return String(format: "%02d", entry.track)
		}
	}

	private var subtitle: String? {
		let parts = [entry.artist, entry.album].compactMap { $0 }.filter { !$0.isEmpty }
		return parts.isEmpty ? nil : parts.joined(separator: " — ")
	}

	@ViewBuilder private var status: some View {
		if entry.current {
			Image(systemName: player.isPlaying ? "speaker.wave.2.fill" : "speaker.fill")
				.foregroundStyle(.tint)
		} else if entry.error {
			Image(systemName: "exclamationmark.triangle")
				.foregroundStyle(.secondary)
		} else if entry.queued {
			Text(entry.queuePosition + 1, format: .number)
				.font(.caption.monospacedDigit().bold())
				.foregroundStyle(.indigo)
		} else if entry.stopAfter {
			Image(systemName: "stop.circle")
				.foregroundStyle(.secondary)
		}
	}
}

/// An artist or album the playlist's search keeps to: the entries whose
/// artist (or album artist), or album, is just that.
struct SearchToken: Identifiable, Hashable {
	enum Field: Hashable {
		case artist, album
	}

	let field: Field
	let value: String

	var id: Self { self }

	func matches(_ entry: PlaylistEntry) -> Bool {
		switch field {
		case .artist:
			entry.artist?.localizedCaseInsensitiveCompare(value) == .orderedSame
				|| entry.albumartist?.localizedCaseInsensitiveCompare(value) == .orderedSame
		case .album:
			entry.album?.localizedCaseInsensitiveCompare(value) == .orderedSame
		}
	}
}
