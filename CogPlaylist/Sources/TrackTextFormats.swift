import Foundation

public enum TrackTextSlot: String, CaseIterable, Identifiable {
	case primary, secondary, trailing, windowTitle, windowSubtitle

	public var id: Self { self }

	public var defaultTemplate: String {
		switch self {
		case .primary, .windowTitle: return "{title}"
		case .secondary, .windowSubtitle: return "{join(\" – \", artist, album)}"
		case .trailing: return "{length}"
		}
	}
}

@objcMembers public final class PlaylistRowText: NSObject {
	public let primary: String?
	public let secondary: String?
	public let trailing: String?
	public let showsDefaultLength: Bool

	fileprivate init(primary: String?, secondary: String?, trailing: String?, showsDefaultLength: Bool) {
		self.primary = primary
		self.secondary = secondary
		self.trailing = trailing
		self.showsDefaultLength = showsDefaultLength
	}
}

/// Compiled formats are immutable and reusable across all rows.
public final class TrackTextFormats: NSObject {
	@objc public static let defaultsKey = "trackTextFormats"
	private static let cache: NSCache<NSData, TrackTextFormats> = {
		let cache = NSCache<NSData, TrackTextFormats>()
		cache.countLimit = 8
		return cache
	}()
	private let templates: [TrackTextSlot: TrackTextTemplate]

	private init(data: Data) {
		let sources = Self.sources(in: data)
		templates = Dictionary(uniqueKeysWithValues: TrackTextSlot.allCases.map { slot in
			let fallback = try! TrackTextTemplate(slot.defaultTemplate)
			let template = sources[slot.rawValue].flatMap { try? TrackTextTemplate($0) } ?? fallback
			return (slot, template)
		})
	}

	public static func compiled(_ data: Data) -> TrackTextFormats {
		let key = data as NSData
		if let result = cache.object(forKey: key) { return result }
		let result = TrackTextFormats(data: data)
		cache.setObject(result, forKey: key)
		return result
	}

	public static var saved: TrackTextFormats {
		compiled(UserDefaults.standard.data(forKey: defaultsKey) ?? Data())
	}

	public static func sources(in data: Data) -> [String: String] {
		(try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
	}

	public static func encode(_ sources: [String: String]) throws -> Data {
		let encoder = JSONEncoder()
		encoder.outputFormatting = .sortedKeys
		return try encoder.encode(sources)
	}

	@objc public static func savedPlaylistRow(for entry: PlaylistEntry) -> PlaylistRowText {
		saved.playlistRow(for: entry)
	}

	public func playlistRow(for entry: PlaylistEntry) -> PlaylistRowText {
		PlaylistRowText(primary: render(.primary, for: entry),
		                secondary: render(.secondary, for: entry),
		                trailing: render(.trailing, for: entry),
		                showsDefaultLength: templates[.trailing]?.source == TrackTextSlot.trailing.defaultTemplate)
	}

	public func windowText(for entry: PlaylistEntry?, appTitle: String, combined: Bool) -> (title: String, subtitle: String) {
		let title = entry.flatMap { render(.windowTitle, for: $0) }
		let subtitle = entry.flatMap { render(.windowSubtitle, for: $0) }
		switch (title, subtitle) {
		case let (title?, subtitle?) where combined:
			return ("\(title) — \(subtitle)", "")
		case let (title?, subtitle):
			return (title, subtitle ?? "")
		case let (nil, subtitle?):
			return combined ? (subtitle, "") : ("", subtitle)
		case (nil, nil):
			return (appTitle, "")
		}
	}

	private func render(_ slot: TrackTextSlot, for entry: PlaylistEntry) -> String? {
		templates[slot]?.render(for: entry)
	}

	static func formatLength(_ seconds: Double) -> String? {
		guard seconds.isFinite, seconds > 0, seconds < Double(Int64.max) else { return nil }
		let total = Int64(seconds)
		let days = total / 86_400
		let hours = total / 3_600 % 24
		let minutes = total / 60 % 60
		let seconds = total % 60
		if days > 0 { return String(format: "%lld:%02lld:%02lld:%02lld", days, hours, minutes, seconds) }
		if hours > 0 { return String(format: "%lld:%02lld:%02lld", hours, minutes, seconds) }
		return String(format: "%lld:%02lld", minutes, seconds)
	}
}

extension TrackTextTemplate {
	public func render(for entry: PlaylistEntry) -> String? {
		render { field in
			switch field.lowercased() {
			case "title":
				if let title = entry.rawTitle, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
					return title
				}
				return entry.filename
			case "rawtitle": return entry.rawTitle
			case "filename": return entry.filename
			case "length": return TrackTextFormats.formatLength(entry.length.doubleValue)
			case "albumartist": return entry.albumartist
			case "track": return entry.track > 0 ? String(entry.track) : nil
			case "disc": return entry.disc > 0 ? String(entry.disc) : nil
			case "date": return entry.date
			default:
				let tag = field.lowercased().hasPrefix("tag:") ? String(field.dropFirst(4)) : field
				return entry.readAllValuesAsString(tag) ?? entry.readAllValuesAsString(tag.lowercased())
			}
		}
	}
}
