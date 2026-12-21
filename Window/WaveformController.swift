//
//  WaveformController.swift
//  Cog
//
//  The playing track's waveform, for the seek bars to draw: loaded from the
//  cache or scanned as each track begins, while the seek bar or 3D landscape needs it.
//  With Music Analysis on, its sections too, which the bar shades.
//

import CogAudio
import CogPlaylist
import Foundation

@MainActor @objc final class WaveformController: NSObject {
	@objc static let shared = WaveformController()
	/// Posted on the main queue when `waveform` changes.
	@objc nonisolated static let didChangeNotification = Notification.Name("CogWaveformDidChange")

	@objc nonisolated static let enabledKey = "waveformSeekBar"
	@objc nonisolated static let logScaleKey = "waveformLogScale"
	@objc nonisolated static let rectifiedKey = "waveformRectified"

	/// Landscape and the seek bar share one in-flight scan. Neither changes
	/// the other consumer's preference.
	var landscapeVisible = false {
		didSet {
			if oldValue != landscapeVisible, !isEnabled { updateDemand() }
		}
	}

	func landscapeWaveform(for track: URL?) -> Waveform? {
		guard track == url, let waveform, waveform.isComplete else { return nil }
		return waveform
	}

	private var scanningEnabled = false
	private func updateDemand() {
		if scanningEnabled != (isEnabled || landscapeVisible) {
			load(url)
		} else {
			loadSections()
		}
	}

	/// The track's waveform so far; nil when stopped or unreadable.
	private(set) var waveform: Waveform? {
		didSet { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }
	}

	/// The track's sections, in seconds; empty until analyzed, or with
	/// Music Analysis off.
	private(set) var sections: [(start: Double, end: Double)] = [] {
		didSet { NotificationCenter.default.post(name: Self.didChangeNotification, object: self) }
	}

	private var sectionsLoad: Task<Void, Never>?

	private var url: URL?
	/// The track's scan read nothing, so it is scanned again when it next
	/// begins, rather than staying blank.
	private var scanFailed = false
	private var scanner: WaveformScanner?
	private var enabledObservation: NSKeyValueObservation?

	private var isEnabled: Bool { UserDefaults.standard.bool(forKey: Self.enabledKey) }

	override private init() {
		super.init()
		let center = NotificationCenter.default
		center.addObserver(self, selector: #selector(playbackDidBegin(_:)), name: .CogPlaybackDidBeginNotificiation, object: nil)
		center.addObserver(self, selector: #selector(playbackDidStop(_:)), name: .CogPlaybackDidStopNotificiation, object: nil)
		UserDefaults.standard.addObserver(self, forKeyPath: Self.enabledKey, options: [], context: nil)
		center.addObserver(self, selector: #selector(analysisSettingsDidChange(_:)), name: TrackAnalysisSettings.didChangeNotification, object: nil)
	}

	@objc private func analysisSettingsDidChange(_ notification: Notification) {
		loadSections()
	}

	nonisolated override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
		guard keyPath == Self.enabledKey else {
			return super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
		}
		DispatchQueue.main.async {
			MainActor.assumeIsolated {
				self.updateDemand()
			}
		}
	}

	@objc private func playbackDidBegin(_ notification: Notification) {
		// Posted again when a stream's title changes; only a new track counts.
		guard let entry = notification.object as? PlaylistEntry, entry.url != url || scanFailed else { return }
		load(entry.url)
	}

	@objc private func playbackDidStop(_ notification: Notification) {
		load(nil)
	}

	private func load(_ newURL: URL?) {
		scanner?.cancel()
		scanner = nil
		url = newURL
		scanFailed = false
		if waveform != nil {
			waveform = nil
		}
		loadSections()
		scanningEnabled = isEnabled || landscapeVisible
		guard scanningEnabled, let newURL else { return }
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
		guard isEnabled, TrackAnalysisSettings.isEnabled, let url else { return }
		#if canImport(MusicUnderstanding)
		if #available(macOS 27, *) {
			sectionsLoad = Task { [weak self] in
				let analysis = await TrackAnalysisLoader.load(url)
				guard let self, !Task.isCancelled, self.url == url, let analysis else { return }
				self.sections = analysis.sections.map { ($0.start, $0.end) }
			}
		}
		#endif
	}
}
