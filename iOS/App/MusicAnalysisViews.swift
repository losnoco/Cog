//
//  MusicAnalysisViews.swift
//  Cog (iOS)
//
//  Music Analysis, as the macOS app has it: off until turned on, here in
//  Settings or from a track's Info, and run on this device alone. The Info
//  screen shows what it found: tempo, key, loudness and vocals.
//

import CogAudio
import SwiftUI

/// Settings: turning Music Analysis on or off, what it does and where.
/// Shown only on iOS 27 and later, which have Music Understanding.
struct MusicAnalysisSection: View {
	@State private var enabled = TrackAnalysisSettings.isEnabled
	@State private var keptSize = 0

	var body: some View {
		Section {
			Toggle("Analyze Tracks", isOn: Binding(get: { enabled }, set: { newValue in
				enabled = newValue
				TrackAnalysisSettings.setEnabled(newValue)
			}))
			if keptSize > 0 {
				Button("Delete Analyses", role: .destructive) {
					TrackAnalysisSettings.deleteAnalyses()
				}
			}
		} header: {
			Text("Music Analysis")
		} footer: {
			VStack(alignment: .leading, spacing: 6) {
				Text("Finds each track’s tempo, key, loudness and vocals, with the Music Understanding models built into iOS.")
				Text("Everything stays on this device. Your music and what is found in it are never sent anywhere: not to Apple, not to Cog’s developers, not to anyone. Turning analysis off deletes the results.")
			}
		}
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.didChangeNotification)) { _ in
			enabled = TrackAnalysisSettings.isEnabled
		}
		// Measured off the main thread, when shown and as analyses are kept
		// or deleted.
		.task { await measure() }
		.onReceive(NotificationCenter.default.publisher(for: TrackAnalysisSettings.keptAnalysesDidChangeNotification)) { _ in
			Task { await measure() }
		}
	}

	private func measure() async {
		keptSize = await Task.detached(priority: .utility) { TrackAnalysisSettings.keptSize }.value
	}
}

/// Info: what Music Analysis found in the track, or an offer to turn it on.
struct InfoAnalysisSection: View {
	let url: URL?
	let rows: Color?

	@State private var enabled = TrackAnalysisSettings.isEnabled
	@State private var phase = Phase.loading
	@State private var confirming = false
	/// How much of the track has gone to the models; nil before the first
	/// report, 1 while they finish.
	@State private var fraction: Double?

	private enum Phase {
		case loading
		case found(AnalysisSummary)
		/// Nothing to analyze, or nothing found (a stream, or a file that
		/// would not decode).
		case none
	}

	private struct Load: Equatable {
		let url: URL?
		let enabled: Bool
	}

	var body: some View {
		Group {
			if TrackAnalysisSettings.isAvailable {
				Section {
					content
				} header: {
					Text("Music Analysis")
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
		.alert("Turn On Music Analysis?", isPresented: $confirming) {
			Button("Turn On") { TrackAnalysisSettings.setEnabled(true) }
			Button("Cancel", role: .cancel) {}
		} message: {
			Text("Cog will find each track’s tempo, key, loudness and vocals. Everything stays on this device: nothing is sent to Apple, to Cog’s developers, or to anyone. You can turn it off in Settings, which deletes the results.")
		}
	}

	@ViewBuilder private var content: some View {
		if !enabled {
			Button("Find Tempo, Key and Loudness…") { confirming = true }
				.listRowBackground(rows)
		} else {
			switch phase {
			case .loading:
				VStack(alignment: .leading, spacing: 6) {
					Text(fraction ?? 0 >= 1 ? "Finishing…" : "Analyzing…")
						.foregroundStyle(.secondary)
					if let fraction, fraction < 1 {
						ProgressView(value: fraction)
					} else {
						ProgressView()
							.frame(maxWidth: .infinity, alignment: .leading)
					}
				}
				.listRowBackground(rows)
			case let .found(summary):
				row("Tempo", summary.tempo)
				row("Key", summary.key)
				row("Loudness", summary.loudness)
				row("Vocals", summary.vocals)
			case .none:
				Text("This track can’t be analyzed.")
					.foregroundStyle(.secondary)
					.listRowBackground(rows)
			}
		}
	}

	@ViewBuilder private func row(_ label: LocalizedStringKey, _ value: String?) -> some View {
		if let value {
			LabeledContent(label) {
				Text(value).textSelection(.enabled)
			}
			.listRowBackground(rows)
		}
	}
}

/// What Info shows of an analysis, in the person's language.
private struct AnalysisSummary {
	var tempo: String?
	var key: String?
	var loudness: String?
	var vocals: String?

	@MainActor static func load(_ url: URL) async -> AnalysisSummary? {
		guard #available(iOS 27, *) else { return nil }
		guard let analysis = await TrackAnalysisCache.shared.analysis(for: url) else { return nil }
		return AnalysisSummary(analysis)
	}

	@available(iOS 27, *)
	init(_ analysis: TrackAnalysis) {
		if let bpm = analysis.beatsPerMinute {
			tempo = String(localized: "\(Int(bpm.rounded())) BPM", comment: "Tempo in beats per minute")
		}
		if let name = analysis.keyName {
			let note = Self.noteName(name.letter) + name.accidental
			key = name.isMinor ? String(localized: "\(note) minor", comment: "A minor key, as C♯ minor")
				: String(localized: "\(note) major", comment: "A major key, as C major")
		}
		if let lufs = analysis.integratedLoudness, lufs.isFinite {
			loudness = String(localized: "\(lufs.formatted(.number.precision(.fractionLength(1)))) LUFS", comment: "Integrated loudness")
		}
		if let hasVocals = analysis.hasVocals {
			vocals = hasVocals ? String(localized: "Yes") : String(localized: "No (instrumental)", comment: "Info, the track has no vocals")
		}
	}

	private static func noteName(_ letter: String) -> String {
		switch letter {
		case "A": return String(localized: "NoteA", comment: "The note A")
		case "B": return String(localized: "NoteB", comment: "The note B")
		case "C": return String(localized: "NoteC", comment: "The note C")
		case "D": return String(localized: "NoteD", comment: "The note D")
		case "E": return String(localized: "NoteE", comment: "The note E")
		case "F": return String(localized: "NoteF", comment: "The note F")
		case "G": return String(localized: "NoteG", comment: "The note G")
		default: return letter
		}
	}
}
