//
//  TrackAnalysisCache.swift
//  CogAudio
//
//  Analyses already done, kept on disk under Caches/…/Analysis, named for
//  the track and the file's size and date as waveforms are, so an edited
//  file is analyzed again. Nothing here runs unless the person has turned
//  Music Analysis on; turning it off deletes what was kept.
//

import Foundation

/// Whether tracks may be analyzed. Off until the person turns it on: Cog
/// never analyzes anything they have not asked for.
@objc(CogTrackAnalysisSettings)
public final class TrackAnalysisSettings: NSObject {
	/// The user default, a Bool, that turns Music Analysis on.
	@objc public static let enabledKey = "musicAnalysisEnabled"

	/// Whether this system has Music Understanding (macOS 27, iOS 27).
	@objc public static var isAvailable: Bool {
		#if canImport(MusicUnderstanding)
		if #available(macOS 27, iOS 27, *) { return true }
		#endif
		return false
	}

	/// Available, and turned on.
	@objc public static var isEnabled: Bool {
		isAvailable && UserDefaults.standard.bool(forKey: enabledKey)
	}

	/// Posted on the main queue as an analysis goes, a few times a second:
	/// the track's `url`, and how much of it has gone to the models,
	/// `fraction`, 0 to 1. At 1 the models are still finishing.
	@objc public static let progressNotification = Notification.Name("CogTrackAnalysisProgress")
	@objc public static let urlKey = "url"
	@objc public static let fractionKey = "fraction"

	/// Posted on the main queue when analyses are kept or deleted, for
	/// whatever shows the space they take.
	@objc public static let keptAnalysesDidChangeNotification = Notification.Name("CogTrackAnalysesKeptDidChange")

	static func keptAnalysesChanged() {
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: keptAnalysesDidChangeNotification, object: nil)
		}
	}

	/// Posted on the main queue when analysis is turned on or off.
	@objc public static let didChangeNotification = Notification.Name("CogTrackAnalysisSettingsDidChange")

	/// Turns analysis on or off. Off deletes every analysis kept, so nothing
	/// found in the person's music outlives their choice.
	@objc public static func setEnabled(_ enabled: Bool) {
		UserDefaults.standard.set(enabled, forKey: enabledKey)
		if !enabled { deleteAnalyses() }
		NotificationCenter.default.post(name: didChangeNotification, object: nil)
	}

	/// Deletes every analysis kept, on disk and in memory.
	@objc public static func deleteAnalyses() {
		#if canImport(MusicUnderstanding)
		if #available(macOS 27, iOS 27, *) { TrackAnalysisCache.shared.clearMemory() }
		#endif
		guard let directory = WaveformCache.cacheDirectory(TrackAnalysisCacheFolder.name) else { return }
		try? FileManager.default.removeItem(at: directory)
		keptAnalysesChanged()
	}

	/// How many bytes the analyses kept on disk take. Reads the folder:
	/// best called off the main thread.
	@objc public static var keptSize: Int {
		guard let directory = WaveformCache.cacheDirectory(TrackAnalysisCacheFolder.name),
		      let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
		var total = 0
		for case let file as URL in files {
			total += (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
		}
		return total
	}
}

enum TrackAnalysisCacheFolder {
	static let name = "Analysis"
	static let pathExtension = "analysis"
}

#if canImport(MusicUnderstanding)
@available(macOS 27, iOS 27, *)
public final class TrackAnalysisCache: @unchecked Sendable {
	public static let shared = TrackAnalysisCache()

	private static let memoryLimit = 16
	private let lock = NSLock()
	private var memory: [String: TrackAnalysis] = [:]
	private var recent: [String] = []

	/// Analyses under way, by identity: a second request for the same track
	/// waits on the first.
	private var running: [String: Task<TrackAnalysis?, Never>] = [:]

	/// The track's analysis: from memory or disk, else analyzed now and
	/// kept. Nil if Music Analysis is off, the track is not a local file or
	/// inside an archive (a stream is neither), or it could not be read.
	///
	/// Analyses run one at a time. Cancelling the caller gives up a wait for
	/// its turn; once begun, an analysis runs to the end and is kept, so the
	/// work done for a track is not lost by looking away from it. The
	/// caller is then answered when it ends, and should check for its own
	/// cancellation before using the answer.
	public func analysis(for url: URL) async -> TrackAnalysis? {
		await analysis(for: url, analyzer: TrackAnalyzer(url: url))
	}

	func analysis(for url: URL, analyzer: TrackAnalyzer) async -> TrackAnalysis? {
		guard TrackAnalysisSettings.isEnabled, let file = WaveformCache.localFile(url) else { return nil }
		let identity = WaveformCache.identity(url, file: file)
		if let kept = remembered(identity) { return kept }
		let cacheFile = WaveformCache.cacheFile(for: file, identity: identity, folder: TrackAnalysisCacheFolder.name,
		                                        pathExtension: TrackAnalysisCacheFolder.pathExtension)
		if let cacheFile, let kept = Self.read(cacheFile) {
			remember(kept, for: identity)
			return kept
		}
		if let task = inFlight(identity) { return await task.value }

		let gate = TrackAnalysisGate.shared
		guard await gate.enter() else { return nil }
		guard !Task.isCancelled else {
			await gate.leave()
			return nil
		}
		// Analyzed while this one waited.
		if let kept = remembered(identity) {
			await gate.leave()
			return kept
		}
		if let task = inFlight(identity) {
			await gate.leave()
			return await task.value
		}

		// Unstructured, so that the caller's cancellation does not reach it.
		let task = Task.detached(priority: .utility) { [self] () -> TrackAnalysis? in
			let analysis = await analyzer.analyze { fraction in
				DispatchQueue.main.async {
					NotificationCenter.default.post(name: TrackAnalysisSettings.progressNotification, object: nil,
					                                userInfo: [TrackAnalysisSettings.urlKey: url, TrackAnalysisSettings.fractionKey: fraction])
				}
			}
			await gate.leave()
			// Turned off while it ran: keep nothing.
			guard let analysis, TrackAnalysisSettings.isEnabled else { return nil }
			remember(analysis, for: identity)
			if let cacheFile { Self.write(analysis, to: cacheFile) }
			return analysis
		}
		setInFlight(task, for: identity)
		let analysis = await task.value
		setInFlight(nil, for: identity)
		return analysis
	}

	private func inFlight(_ identity: String) -> Task<TrackAnalysis?, Never>? {
		lock.lock()
		defer { lock.unlock() }
		return running[identity]
	}

	private func setInFlight(_ task: Task<TrackAnalysis?, Never>?, for identity: String) {
		lock.lock()
		running[identity] = task
		lock.unlock()
	}

	/// Forgets what is in memory, as when analysis is turned off.
	public func clearMemory() {
		lock.lock()
		memory = [:]
		recent = []
		lock.unlock()
	}

	private func remembered(_ identity: String) -> TrackAnalysis? {
		lock.lock()
		defer { lock.unlock() }
		guard let analysis = memory[identity] else { return nil }
		touch(identity)
		return analysis
	}

	private func remember(_ analysis: TrackAnalysis, for identity: String) {
		lock.lock()
		defer { lock.unlock() }
		memory[identity] = analysis
		touch(identity)
		while recent.count > Self.memoryLimit {
			memory[recent.removeFirst()] = nil
		}
	}

	private func touch(_ identity: String) {
		recent.removeAll { $0 == identity }
		recent.append(identity)
	}

	// MARK: - Disk

	/// Binary property lists, compressed: a long track's beats and loudness
	/// run to tens of thousands of values.
	static func read(_ file: URL) -> TrackAnalysis? {
		guard let data = try? Data(contentsOf: file),
		      let plist = try? (data as NSData).decompressed(using: .lzfse) as Data,
		      let analysis = try? PropertyListDecoder().decode(TrackAnalysis.self, from: plist),
		      analysis.version == TrackAnalysis.currentVersion else { return nil }
		return analysis
	}

	static func write(_ analysis: TrackAnalysis, to file: URL) {
		do {
			let encoder = PropertyListEncoder()
			encoder.outputFormat = .binary
			let data = try (encoder.encode(analysis) as NSData).compressed(using: .lzfse) as Data
			try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
			try data.write(to: file, options: .atomic)
			TrackAnalysisSettings.keptAnalysesChanged()
		} catch {
			NSLog("Could not keep an analysis at %@: %@", file.path, error.localizedDescription)
		}
	}
}
#endif
