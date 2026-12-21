//
//  WaveformModel.swift
//  Cog (iOS)
//
//  The playing track's waveform for Now Playing's seek bar, as
//  WaveformController has it on macOS: loaded from the cache or scanned as
//  each track begins, while the seek bar or Track Landscape needs it.
//

import CogAudio
import Combine
import Foundation

@MainActor
final class WaveformModel: ObservableObject {
	static let enabledKey = "waveformSeekBar"
	static let logScaleKey = "waveformLogScale"
	static let rectifiedKey = "waveformRectified"

	/// The track's waveform so far; nil when off, stopped or unreadable.
	@Published private(set) var waveform: Waveform?
	/// The track's sections, in seconds, for the seek bar to shade; empty
	/// until analyzed, or with Music Analysis off.
	@Published private(set) var sections: [WaveformSection] = []
	private var sectionsLoad: Task<Void, Never>?
	private var analysisObserver: NSObjectProtocol?

	var landscapeVisible = false {
		didSet {
			if landscapeVisible != oldValue && !Self.isEnabled { load(url) }
		}
	}

	func landscapeWaveform(for track: URL?) -> Waveform? {
		guard track == url, let waveform, waveform.isComplete else { return nil }
		return waveform
	}

	private var url: URL?
	/// The track's scan read nothing, so it is scanned again when it next
	/// begins, rather than staying blank.
	private var scanFailed = false
	private var scanner: WaveformScanner?
	private var wasEnabled: Bool
	private var defaultsObserver: NSObjectProtocol?

	private static var isEnabled: Bool { UserDefaults.standard.bool(forKey: enabledKey) }

	init() {
		wasEnabled = Self.isEnabled
		defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated {
				// Turned on (or off) mid-track, the playing track is loaded
				// (or let go) at once.
				guard let self, Self.isEnabled != self.wasEnabled else { return }
				self.wasEnabled = Self.isEnabled
				if self.landscapeVisible { self.loadSections() } else { self.load(self.url) }
			}
		}
		analysisObserver = NotificationCenter.default.addObserver(forName: TrackAnalysisSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.loadSections() }
		}
	}

	/// The track that began playing, or nil when playback stops.
	func track(_ newURL: URL?) {
		guard newURL != url || (newURL != nil && scanFailed) else { return }
		load(newURL)
	}

	private func load(_ newURL: URL?) {
		scanner?.cancel()
		scanner = nil
		url = newURL
		scanFailed = false
		waveform = nil
		loadSections()
		guard Self.isEnabled || landscapeVisible, let newURL else { return }
		scanner = WaveformCache.shared.load(newURL, update: { [weak self] waveform in
			guard let self, self.url == newURL else { return }
			self.waveform = waveform
		}, failed: { [weak self] in
			guard let self, self.url == newURL else { return }
			self.scanFailed = true
		})
	}

	/// The playing track's sections, for the waveform seek bar to shade:
	/// analyzed now if they are not kept yet, as Music Analysis is on.
	private func loadSections() {
		sectionsLoad?.cancel()
		sectionsLoad = nil
		if !sections.isEmpty {
			sections = []
		}
		guard Self.isEnabled, TrackAnalysisSettings.isEnabled, let url else { return }
		guard #available(iOS 27, *) else { return }
		sectionsLoad = Task { [weak self] in
			let analysis = await TrackAnalysisCache.shared.analysis(for: url)
			guard let self, !Task.isCancelled, self.url == url, let analysis else { return }
			self.sections = analysis.sections.map { WaveformSection(start: $0.start, end: $0.end) }
		}
	}
}
