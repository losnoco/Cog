import SwiftUI

/// A custom sort uses exactly the fields chosen, in priority order. Only
/// the Track shortcut expands to the traditional full album order.
final class PlaylistSort: NSObject {
	enum Field: String, CaseIterable {
		case artist, albumartist, album, disc, track, title, date, genre, composer, comment
		case length, rating, playcount, filename, path, codec, bitrate, samplerate, bitspersample

		var title: LocalizedStringKey {
			switch self {
			case .artist: "Artist"
			case .albumartist: "Album Artist"
			case .album: "Album"
			case .disc: "Disc"
			case .track: "Track number"
			case .title: "Title"
			case .date: "Date"
			case .genre: "Genre"
			case .composer: "Composer"
			case .comment: "Comment"
			case .length: "Length"
			case .rating: "Rating"
			case .playcount: "Play Count"
			case .filename: "File Name"
			case .path: "Path"
			case .codec: "Codec"
			case .bitrate: "Bitrate"
			case .samplerate: "Sample Rate"
			case .bitspersample: "Bits Per Sample"
			}
		}

		func descriptor(ascending: Bool) -> NSSortDescriptor {
			switch self {
			case .playcount:
				// The app exposes the count as text.
				NSSortDescriptor(key: "playCount", ascending: ascending, selector: #selector(NSString.compareTrackNumbers(_:)))
			case .samplerate:
				NSSortDescriptor(key: "sampleRate", ascending: ascending)
			case .bitspersample:
				NSSortDescriptor(key: "bitsPerSample", ascending: ascending)
			case .disc, .track, .length, .rating, .bitrate:
				NSSortDescriptor(key: rawValue, ascending: ascending)
			default:
				NSSortDescriptor(key: rawValue, ascending: ascending, selector: #selector(NSString.finderCompare(_:)))
			}
		}
	}

	@objc(descriptorsForColumn:ascending:)
	static func descriptors(forColumn key: String, ascending: Bool) -> [NSSortDescriptor] {
		if key == "status" { return [NSSortDescriptor(key: key, ascending: ascending)] }
		guard let field = Field(rawValue: key) else { return [] }
		let fields: [Field] = field == .track ? [.albumartist, .album, .disc, .track] : [field]
		return fields.map { $0.descriptor(ascending: ascending) }
	}

	struct Rule: Identifiable {
		let id = UUID()
		var field: Field
		var ascending = true
	}

	static func availableFields(in rules: [Rule], replacing current: Rule? = nil) -> [Field] {
		let used = Set(rules.filter { $0.id != current?.id }.map(\.field))
		return Field.allCases.filter { !used.contains($0) }
	}

	/// Keep each tab's last confirmed choices for the session. Editing a
	/// copy leaves the current order and the saved choices alone on Cancel.
	private var choices: [UUID: [Rule]] = [:]

	func rules(for playlist: UUID) -> [Rule] {
		choices[playlist] ?? [Field.artist, .album, .disc, .track].map { Rule(field: $0) }
	}

	func apply(_ rules: [Rule], to playlist: UUID) -> [NSSortDescriptor] {
		choices[playlist] = rules
		return rules.map { $0.field.descriptor(ascending: $0.ascending) }
	}

	@MainActor
	@objc(beginSheetForWindow:playlistID:completion:)
	func beginSheet(for window: NSWindow, playlistID: UUID, completion: @escaping ([NSSortDescriptor]) -> Void) {
		let sheet = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
		sheet.title = NSLocalizedString("Custom Sort", comment: "Playlist sort sheet")
		sheet.contentViewController = NSHostingController(rootView: PlaylistSortView(rules: rules(for: playlistID)) { [weak sheet] rules in
			guard let sheet else { return }
			window.endSheet(sheet)
			if let rules { completion(self.apply(rules, to: playlistID)) }
		})
		window.beginSheet(sheet)
	}
}

private struct PlaylistSortView: View {
	@State var rules: [PlaylistSort.Rule]
	let finish: ([PlaylistSort.Rule]?) -> Void

	private func row(_ binding: Binding<PlaylistSort.Rule>, at index: Int) -> some View {
		HStack {
			Text("\(index + 1)").monospacedDigit().frame(width: 22)
			Picker("Field", selection: binding.field) {
				ForEach(PlaylistSort.availableFields(in: rules, replacing: binding.wrappedValue), id: \.self) { field in
					Text(field.title).tag(field)
				}
			}
			Picker("Order", selection: binding.ascending) {
				Text("Ascending").tag(true)
				Text("Descending").tag(false)
			}
			.frame(width: 145)
			Button { rules.swapAt(index, index - 1) } label: {
				Label("Move up", systemImage: "chevron.up")
			}
			.disabled(index == 0)
			Button { rules.swapAt(index, index + 1) } label: {
				Label("Move down", systemImage: "chevron.down")
			}
			.disabled(index == rules.count - 1)
			Button { rules.remove(at: index) } label: {
				Label("Remove", systemImage: "minus.circle")
			}
			.disabled(rules.count == 1)
		}
		.labelsHidden()
		.labelStyle(.iconOnly)
	}

	var body: some View {
		let unused = PlaylistSort.availableFields(in: rules)
		VStack(alignment: .leading, spacing: 12) {
			Text("Custom Sort").font(.headline)
			Text("Sort by the first field, then use the next field to break ties.")
				.foregroundStyle(.secondary)
			ScrollViewReader { reader in
				ScrollView {
					VStack(spacing: 8) {
						ForEach($rules) { $rule in
							if let index = rules.firstIndex(where: { $0.id == rule.id }) {
								row($rule, at: index)
							}
						}
					}
					.padding(4)
				}
				.frame(height: 166)
				.onChange(of: rules.count) { [count = rules.count] newCount in
					if newCount > count, let last = rules.last { reader.scrollTo(last.id) }
				}
			}
			Divider()
			HStack {
				Menu {
					ForEach(unused, id: \.self) { field in
						Button(field.title) { rules.append(.init(field: field)) }
					}
				} label: {
					Label("Add Field", systemImage: "plus")
				}
				.fixedSize()
				.disabled(unused.isEmpty)
				Spacer()
				Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
				Button("Sort") { finish(rules) }.keyboardShortcut(.defaultAction)
			}
		}
		.padding(20)
		.frame(width: 550)
	}
}
