//
//  InfoInspectorView.swift
//  Cog
//
//  Created by Kevin López Brante on 2026-10-02.
//

import CogAudio
import CogPlaylist
import SwiftUI

@MainActor
final class InfoInspectorModel: ObservableObject {
	@Published var entry: PlaylistEntry?
}

struct InfoInspectorView: View {
	@ObservedObject var model: InfoInspectorModel

	var body: some View {
		Group {
			if let entry = model.entry {
				EntryDetails(entry: entry)
			} else {
				EntryDetailsContent(entry: nil)
			}
		}
		.frame(minWidth: 240, maxWidth: .infinity, minHeight: 594, maxHeight: .infinity, alignment: .top)
	}
}

/// Observes the entry itself, so late-loading metadata, ReplayGain and album
/// art refresh the inspector the way the old Cocoa bindings did.
private struct EntryDetails: View {
	@ObservedObject var entry: PlaylistEntry

	var body: some View {
		EntryDetailsContent(entry: entry)
	}
}

private struct EntryDetailsContent: View {
	let entry: PlaylistEntry?

	@State private var labelWidth: CGFloat = 0
	@AppStorage("infoInspectorShowsRawTags") private var showsRawTags = false

	var body: some View {
		VStack(alignment: .leading, spacing: 4) {
			Toggle("Show raw tags", isOn: $showsRawTags)
				.toggleStyle(.checkbox)
				.controlSize(.small)
				.help("Show every tag under the name it was read by, in place of the named fields.")
				.padding(.bottom, 2)

			// PlaylistEntry's Objective-C category header can't be imported
			// into Swift, so its derived properties are read through KVC.
			if showsRawTags {
				rawTagRows
				Divider()
					.padding(.vertical, 2)
				row("Length:", "lengthText", help: "lengthInfo")
				fileRows
			} else {
				row("Album Artist:", "albumartist")
				row("Artist:", "artist")
				row("Composer:", "composer")
				row("Album:", "album")
				row("Title:", "title")
				row("Track:", "trackText")
				row("Length:", "lengthText", help: "lengthInfo")
				row("Date:", "date")
				row("Genre:", "genre")
				fileRows
				row("Comment:", "comment")
			}

			AlbumArtView(image: entry?.value(forKey: "albumArt") as? NSImage)
				.padding(.top, 4)
		}
		.font(.system(size: NSFont.smallSystemFontSize))
		.padding(.horizontal, 8)
		.padding(.vertical, 6)
		.onPreferenceChange(LabelWidthKey.self) { labelWidth = $0 }
	}

	/// What the file is, as opposed to what its tags say.
	@ViewBuilder private var fileRows: some View {
		row("Filename:", "filename")
		InfoRow(label: Text("Sample Rate:"), value: sampleRate, labelWidth: labelWidth)
		row("Channels:", "channels")
		row("Bitrate:", "bitrate")
		row("Bits Per Sample:", "bitsPerSample")
		row("Codec:", "codec")
		row("Encoding:", "encoding")
		row("Cuesheet:", "cuesheetPresent")
		row("ReplayGain:", "gainCorrection", help: "gainInfo")
		row("Play Count:", "playCount", help: "playCountInfo")
		if TrackAnalysisSettings.isAvailable {
			AnalysisRows(url: entry?.url, labelWidth: labelWidth)
		}
	}

	/// One row per tag the entry holds, under the name its reader gave it,
	/// which the named fields above fold together or leave out.
	@ViewBuilder private var rawTagRows: some View {
		let tags = rawTags
		if tags.isEmpty {
			Text("No tags")
				.foregroundColor(.secondary)
		} else {
			ForEach(tags, id: \.name) { tag in
				InfoRow(label: Text(verbatim: tag.name), value: tag.value, labelWidth: labelWidth, truncatesLabel: true)
			}
		}
	}

	private var rawTags: [(name: String, value: String)] {
		guard let blob = entry?.value(forKey: "metadataBlob") as? [String: Any] else { return [] }
		return blob.map { key, value in
			let values = (value as? [Any])?.map { "\($0)" } ?? ["\(value)"]
			return (name: PlaylistEntry.metaTag(forKey: key), value: values.joined(separator: ", "))
		}
		.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
	}

	private func row(_ label: LocalizedStringKey, _ key: String, help helpKey: String? = nil) -> some View {
		InfoRow(label: Text(label), value: string(for: key), help: helpKey.map(string(for:)), labelWidth: labelWidth)
	}

	private func string(for key: String) -> String {
		guard let value = entry?.value(forKey: key) else { return "" }
		return (value as? String) ?? String(describing: value)
	}

	private var sampleRate: String {
		guard let value = entry?.value(forKey: "sampleRate") else { return "" }
		return NumberHertzToStringTransformer().transformedValue(value) as? String ?? ""
	}
}

/// What Music Analysis found: tempo, key, loudness and vocals. While
/// analysis is off, which it is until turned on, a single row offers it.
/// Something always shows, whatever the state, so the rows never vanish.
private struct AnalysisRows: View {
	let url: URL?
	let labelWidth: CGFloat

	@State private var enabled = TrackAnalysisSettings.isEnabled
	@State private var phase = Phase.loading
	/// How much of the track has gone to the models; nil before the first
	/// report, 1 while they finish.
	@State private var fraction: Double?

	private enum Phase {
		case loading
		case found(AnalysisSummary)
		/// Nothing to analyze (no track) or nothing found (a stream, or a
		/// file that would not decode).
		case none
	}

	private struct Load: Equatable {
		let url: URL?
		let enabled: Bool
	}

	var body: some View {
		Group {
			if !enabled {
				offerRow
			} else {
				switch phase {
				case .loading:
					progressRow
				case let .found(summary):
					InfoRow(label: Text("Tempo:"), value: summary.tempo ?? "", help: summary.help, labelWidth: labelWidth)
					InfoRow(label: Text("Key:"), value: summary.key ?? "", help: summary.help, labelWidth: labelWidth)
					InfoRow(label: Text("Loudness:"), value: summary.loudness ?? "", help: summary.help, labelWidth: labelWidth)
					InfoRow(label: Text("Vocals:"), value: summary.vocals ?? "", help: summary.help, labelWidth: labelWidth)
				case .none:
					InfoRow(label: Text("Tempo & Key:"),
					        value: url == nil ? "" : NSLocalizedString("Not available for this track", comment: "Info Inspector, Music Analysis found nothing, as for a stream"),
					        labelWidth: labelWidth)
				}
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.didChangeNotification)) { _ in
			enabled = TrackAnalysisSettings.isEnabled
		}
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.progressNotification)) { note in
			guard note.userInfo?[TrackAnalysisSettings.urlKey] as? URL == url else { return }
			fraction = note.userInfo?[TrackAnalysisSettings.fractionKey] as? Double
		}
		.task(id: Load(url: url, enabled: enabled)) {
			fraction = nil
			guard enabled, let url else {
				phase = .none
				return
			}
			phase = .loading
			let found = await AnalysisSummary.load(url)
			// Moved on to another track meanwhile: that one's task shows it.
			guard !Task.isCancelled else { return }
			phase = found.map(Phase.found) ?? .none
		}
	}

	private var offerRow: some View {
		HStack(alignment: .firstTextBaseline, spacing: 8) {
			label
			Button("Turn On Music Analysis…") {
				NSApp.sendAction(#selector(AppController.showMusicAnalysisSettings(_:)), to: nil, from: nil)
			}
			.buttonStyle(.link)
			.frame(maxWidth: .infinity, alignment: .leading)
		}
		.help(Text("Find each track’s tempo, key and loudness. Analysis runs on this Mac; nothing is sent anywhere."))
	}

	private var progressRow: some View {
		HStack(alignment: .center, spacing: 8) {
			label
			Text(fraction ?? 0 >= 1 ? NSLocalizedString("Finishing…", comment: "Info Inspector, Music Analysis after the whole track was read")
				: NSLocalizedString("Analyzing…", comment: "Info Inspector, Music Analysis in progress"))
				.foregroundColor(.secondary)
				.lineLimit(1)
				.fixedSize()
			if let fraction, fraction < 1 {
				ProgressView(value: fraction)
					.progressViewStyle(.linear)
					.controlSize(.small)
			} else {
				ProgressView()
					.progressViewStyle(.linear)
					.controlSize(.small)
			}
		}
		.help(Text("Analysis runs on this Mac, one track at a time. It goes on if you select another track, and is kept."))
	}

	private var label: some View {
		Text("Tempo & Key:")
			.lineLimit(1)
			.fixedSize()
			.frame(width: labelWidth > 0 ? labelWidth : nil, alignment: .trailing)
	}
}

/// What the inspector shows of an analysis, in the person's language.
private struct AnalysisSummary {
	var tempo: String?
	var key: String?
	var loudness: String?
	var vocals: String?

	var help: String {
		NSLocalizedString("Found by Music Analysis, on this Mac.", comment: "Info Inspector, tooltip on Music Analysis rows")
	}

	/// The track's analysis, kept or done now; nil if there is none, as for
	/// a stream.
	@MainActor static func load(_ url: URL) async -> AnalysisSummary? {
		#if canImport(MusicUnderstanding)
		guard #available(macOS 27, *) else { return nil }
		// A track picked in the playlist may not be the one playing, whose
		// folder is open already.
		let access = url.isFileURL ? SandboxBroker.shared().beginFolderAccess(url) : nil
		defer { if let access { SandboxBroker.shared().endFolderAccess(access) } }
		guard let analysis = await TrackAnalysisCache.shared.analysis(for: url) else { return nil }
		return AnalysisSummary(analysis)
		#else
		return nil
		#endif
	}

	#if canImport(MusicUnderstanding)
	@available(macOS 27, *)
	init(_ analysis: TrackAnalysis) {
		if let bpm = analysis.beatsPerMinute {
			tempo = String.localizedStringWithFormat(NSLocalizedString("%d BPM", comment: "Tempo in beats per minute"), Int(bpm.rounded()))
		}
		if let name = analysis.keyName {
			key = MusicalKeyText.string(name)
		}
		if let lufs = analysis.integratedLoudness, lufs.isFinite {
			loudness = String.localizedStringWithFormat(NSLocalizedString("%.1f LUFS", comment: "Integrated loudness"), lufs)
		}
		if let hasVocals = analysis.hasVocals {
			vocals = hasVocals ? NSLocalizedString("Yes", comment: "Info Inspector, the track has vocals")
				: NSLocalizedString("No (instrumental)", comment: "Info Inspector, the track has no vocals")
		}
	}
	#endif
}

/// A key's name, as "C♯ minor", or "Do♯ menor" in Spanish.
enum MusicalKeyText {
	#if canImport(MusicUnderstanding)
	@available(macOS 27, *)
	static func string(_ name: TrackAnalysis.KeyName) -> String {
		let note = noteName(name.letter) + name.accidental
		let format = name.isMinor ? NSLocalizedString("%@ minor", comment: "A minor key, as C♯ minor") : NSLocalizedString("%@ major", comment: "A major key, as C major")
		return String(format: format, note)
	}
	#endif

	private static func noteName(_ letter: String) -> String {
		switch letter {
		case "A": return NSLocalizedString("NoteA", comment: "The note A")
		case "B": return NSLocalizedString("NoteB", comment: "The note B")
		case "C": return NSLocalizedString("NoteC", comment: "The note C")
		case "D": return NSLocalizedString("NoteD", comment: "The note D")
		case "E": return NSLocalizedString("NoteE", comment: "The note E")
		case "F": return NSLocalizedString("NoteF", comment: "The note F")
		case "G": return NSLocalizedString("NoteG", comment: "The note G")
		default: return letter
		}
	}
}

private struct InfoRow: View {
	let label: Text
	let value: String
	var help: String?
	let labelWidth: CGFloat
	/// A raw tag's name can be any length; it is cut short where a field's
	/// label, which sets the column's width, never is.
	var truncatesLabel = false

	var body: some View {
		HStack(alignment: .firstTextBaseline, spacing: 8) {
			labelView
				.frame(width: labelWidth > 0 ? labelWidth : nil, alignment: .trailing)
			Text(value)
				.lineLimit(1)
				.truncationMode(.middle)
				.textSelection(.enabled)
				.frame(maxWidth: .infinity, alignment: .leading)
				.help(help ?? value)
		}
	}

	@ViewBuilder private var labelView: some View {
		if truncatesLabel {
			label
				.lineLimit(1)
				.truncationMode(.tail)
				.textSelection(.enabled)
				.frame(maxWidth: 120, alignment: .trailing)
				.background(GeometryReader { proxy in
					Color.clear.preference(key: LabelWidthKey.self, value: proxy.size.width)
				})
		} else {
			label
				.lineLimit(1)
				.fixedSize()
				.background(GeometryReader { proxy in
					Color.clear.preference(key: LabelWidthKey.self, value: proxy.size.width)
				})
		}
	}
}

private struct LabelWidthKey: PreferenceKey {
	static let defaultValue: CGFloat = 0

	static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
		value = max(value, nextValue())
	}
}

/// Scales the art down to fit, never up, falling back to the missing-art image.
private struct AlbumArtView: View {
	let image: NSImage?

	var body: some View {
		let art = image ?? NSImage(named: "missingArt") ?? NSImage()
		Image(nsImage: art)
			.resizable()
			.aspectRatio(contentMode: .fit)
			.frame(maxWidth: art.size.width, maxHeight: art.size.height)
			.frame(maxWidth: .infinity, maxHeight: .infinity)
	}
}

#Preview {
	InfoInspectorView(model: InfoInspectorModel())
}
