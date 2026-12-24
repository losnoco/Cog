import CogPlaylist
import SwiftUI

struct TrackTextSettingsView: View {
	let includesWindow: Bool
	let currentEntry: () -> PlaylistEntry?
	@AppStorage(TrackTextFormats.defaultsKey) private var savedData = Data()
	@State private var draft: [String: String] = [:]
	@State private var saveFailed = false

	private var saved: [String: String] { TrackTextFormats.sources(in: savedData) }
	private var sources: [String: String] { saved.merging(draft) { _, edited in edited } }
	private let playlistSlots: [TrackTextSlot] = [.primary, .secondary, .trailing]
	private let windowSlots: [TrackTextSlot] = [.windowTitle, .windowSubtitle]

	var body: some View {
		let entry = currentEntry()
		let activeSlots = includesWindow ? playlistSlots + windowSlots : playlistSlots
		let hasErrors = activeSlots.contains { (try? TrackTextTemplate(source(for: $0))) == nil }
		let hasChanges = activeSlots.contains { source(for: $0) != (saved[$0.rawValue] ?? $0.defaultTemplate) }
		let content = Form {
			Section("Playlist Text") {
#if os(macOS)
				Text("Playlist templates apply only when “Use the simple playlist layout” is enabled in Playlist settings.")
					.foregroundStyle(.secondary)
					.fixedSize(horizontal: false, vertical: true)
#endif
				ForEach(playlistSlots) { field($0, previewing: entry) }
			}
			if includesWindow {
				Section("Window Text") {
					ForEach(windowSlots) { field($0, previewing: entry) }
				}
			}
			Section {
				DisclosureGroup("Template Reference") {
					templateReference
				}
			}
			Section {
				Button("Save Templates") { save(sources) }
					.disabled(!hasChanges || hasErrors)
				Button("Reset to Defaults") {
					var reset = saved
					for slot in activeSlots { reset.removeValue(forKey: slot.rawValue) }
					save(reset)
				}
				.disabled(activeSlots.allSatisfy { source(for: $0) == $0.defaultTemplate && saved[$0.rawValue] == nil })
				if saveFailed {
					Text("Couldn’t save the templates.")
						.foregroundStyle(.red)
				}
			}
		}
#if os(macOS)
		if #available(macOS 13.0, *) {
			content.formStyle(.grouped)
		} else {
			ScrollView { content.padding() }
		}
#else
		content.navigationTitle("Text Formatting")
#endif
	}

	private func source(for slot: TrackTextSlot) -> String {
		sources[slot.rawValue] ?? slot.defaultTemplate
	}

	private func save(_ sources: [String: String]) {
		do {
			savedData = try TrackTextFormats.encode(sources)
			draft.removeAll()
			saveFailed = false
		} catch {
			saveFailed = true
		}
	}

	private func field(_ slot: TrackTextSlot, previewing entry: PlaylistEntry?) -> some View {
		let value = Binding(
			get: { source(for: slot) },
			set: { draft[slot.rawValue] = $0 }
		)
		let template = try? TrackTextTemplate(source(for: slot))
		let preview = template.flatMap { template in
			if let entry { return template.render(for: entry) }
			return template.render { field in
				let key = field.lowercased()
				return Self.sample[key.hasPrefix("tag:") ? String(key.dropFirst(4)) : key]
			}
		}
		return VStack(alignment: .leading, spacing: 4) {
			Text(label(for: slot))
			TextField(label(for: slot), text: value)
				.labelsHidden()
				.font(.system(.body, design: .monospaced))
				.disableAutocorrection(true)
#if os(iOS)
				.textInputAutocapitalization(.never)
				.keyboardType(.asciiCapable)
#endif
			if template == nil {
				Text("Check the template syntax.")
					.foregroundStyle(.red)
			} else {
				HStack(alignment: .firstTextBaseline) {
					Text("Preview")
					if let preview {
						Text(preview).lineLimit(1)
					} else {
						Text("Hidden")
					}
				}
				.foregroundStyle(.secondary)
			}
		}
	}

	private func label(for slot: TrackTextSlot) -> LocalizedStringKey {
		switch slot {
		case .primary: return "Primary Line (A)"
		case .secondary: return "Secondary Line (B)"
		case .trailing: return "Trailing Text (C)"
		case .windowTitle: return "Window Title"
		case .windowSubtitle: return "Window Subtitle"
		}
	}

	private var templateReference: some View {
		VStack(alignment: .leading, spacing: 14) {
			VStack(alignment: .leading, spacing: 6) {
				Text("Format fields with braces. Put a label and its field in brackets to hide them together when the field is missing.")
				example("[Track {track}] {title}")
			}
			VStack(alignment: .leading, spacing: 6) {
				Text("Join available fields with a separator.")
				example("{join(\" – \", artist, album)}")
			}
			VStack(alignment: .leading, spacing: 6) {
				Text("Use raw with a quoted tag name. In Info, turn on Show raw tags and choose Copy as Template to copy the whole expression. Use rawTitle for the title tag alone.")
				example(#"{raw("MUSICBRAINZ_TRACKID")}"#)
			}
			VStack(alignment: .leading, spacing: 6) {
				Text("Common fields")
					.font(.headline)
				example("title, rawTitle, artist, album, albumArtist, composer, genre, date, track, disc, filename, length")
			}
			VStack(alignment: .leading, spacing: 6) {
				Text("A backslash makes the following character literal. Leave a template empty to hide its slot.")
				example("\\[{title}\\]")
			}
		}
		.multilineTextAlignment(.leading)
		.fixedSize(horizontal: false, vertical: true)
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(.vertical, 6)
	}

	private func example(_ text: String) -> some View {
		Text(verbatim: text)
			.font(.system(.body, design: .monospaced))
			.textSelection(.enabled)
			.padding(.horizontal, 8)
			.padding(.vertical, 6)
			.frame(maxWidth: .infinity, alignment: .leading)
			.background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
	}

	private static let sample = [
		"title": "Jóga", "rawtitle": "Jóga", "artist": "Björk", "album": "Homogenic",
		"albumartist": "Björk", "track": "2", "disc": "1", "date": "1997",
		"length": "5:05", "filename": "02 Jóga.flac",
		"musicbrainz_trackid": "00000000-0000-0000-0000-000000000000"
	]
}
