import CogAudio
import CogPlaylist
import SwiftUI

@MainActor
final class TrackMapModel: ObservableObject {
	enum Phase {
		/// Music Analysis is off.
		case off
		/// Nothing is playing.
		case idle
		/// `fraction` of the track has gone to the models.
		case analyzing(fraction: Double?)
		case found(TrackMap)
		/// The track could not be analyzed, as a stream cannot.
		case unavailable
	}

	@Published var status: CogStatus = .stopped
	@Published var isVisible = false
	@Published private(set) var phase = Phase.idle
	/// The track playing.
	@Published var url: URL? {
		didSet { if url != oldValue { reload() } }
	}

	/// What is heard of the track, in seconds.
	var position: () -> Double = { 0 }
	var seek: (Double) -> Void = { _ in }
	var canSeek: () -> Bool = { false }

	private var load: Task<Void, Never>?
	private final class Observers {
		var tokens = [NSObjectProtocol]()
		deinit {
			for token in tokens { NotificationCenter.default.removeObserver(token) }
		}
	}
	private let observers = Observers()

	init() {
		let center = NotificationCenter.default
		observers.tokens.append(center.addObserver(forName: TrackAnalysisSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.reload() }
		})
		observers.tokens.append(center.addObserver(forName: TrackAnalysisSettings.progressNotification, object: nil, queue: .main) { [weak self] note in
			let url = note.userInfo?[TrackAnalysisSettings.urlKey] as? URL
			let fraction = note.userInfo?[TrackAnalysisSettings.fractionKey] as? Double
			MainActor.assumeIsolated {
				guard let self, case .analyzing = self.phase, url == self.url else { return }
				self.phase = .analyzing(fraction: fraction)
			}
		})
	}

	deinit {
		load?.cancel()
	}

	/// Shown again, the track it missed is loaded.
	func visibilityChanged() {
		if isVisible { reload() }
	}

	/// The track whose map is shown.
	private var shownURL: URL?

	/// Loads the playing track's analysis, while the map can be seen:
	/// hidden, it asks for none.
	func reload() {
		guard TrackAnalysisSettings.isEnabled else {
			cancelLoad()
			phase = .off
			return
		}
		guard let url else {
			cancelLoad()
			phase = .idle
			return
		}
		// Shown already, or on its way.
		if url == shownURL, case .found = phase { return }
		if url == shownURL, load != nil { return }
		cancelLoad()
		guard isVisible else { return }
		#if canImport(MusicUnderstanding)
		if #available(macOS 27, iOS 27, *) {
			shownURL = url
			phase = .analyzing(fraction: nil)
			load = Task { [weak self] in
				#if os(macOS)
				let analysis = await TrackAnalysisLoader.load(url)
				#else
				let analysis = await TrackAnalysisCache.shared.analysis(for: url)
				#endif
				guard let self, !Task.isCancelled, self.url == url else { return }
				self.load = nil
				self.phase = analysis.map { .found(TrackMap($0)) } ?? .unavailable
			}
		}
		#endif
	}

	/// A wait for an analysis is given up; one under way goes on and is
	/// kept, for when the track is shown again.
	private func cancelLoad() {
		load?.cancel()
		load = nil
		shownURL = nil
	}
}

extension View {
	/// Keep the playback and analysis overlays legible above moving imagery.
	@ViewBuilder func visualizerPanel<S: ShapeStyle>(radius: CGFloat, fallback: S) -> some View {
		let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
		if #available(macOS 26, iOS 26, *) {
			glassEffect(.regular, in: shape)
		} else {
			background(fallback, in: shape)
		}
	}
}

/// Observe the same request that supplies the renderer. The indicator stays
/// visible through the final analysis stage, independently of mouse activity.
struct TerrainProgress: View {
	@ObservedObject var map: TrackMapModel

	var body: some View {
		if map.isVisible, case let .analyzing(fraction) = map.phase {
			VStack(spacing: 4) {
				HStack {
					Text("Track Map")
					Spacer()
					if let fraction, fraction < 1 {
						Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
					} else {
						Text(fraction == nil ? "Analyzing…" : "Finishing…")
					}
				}
				.font(.caption)
				if let fraction, fraction < 1 {
					ProgressView(value: fraction)
				} else {
					ProgressView().progressViewStyle(.linear)
				}
			}
			.padding(.horizontal, 10)
			.padding(.vertical, 6)
			.foregroundColor(.white)
			.visualizerPanel(radius: 9, fallback: Color.black.opacity(0.72))
			.environment(\.colorScheme, .dark)
		}
	}
}

enum TerrainLabels {
	static let modes = ["Fixed", "Flythrough", "Cinematic", "Interactive"]
	static let styles = ["Synthwave", "Naturalistic", "Abstract", "Minimalist"]
	static let effects = ["Section colors", "Beat pulses", "Bar landmarks", "Vocal auroras", "Drum ripples",
	                       "Bass movement", "Instrument particles", "Loudness elevation", "Key lighting"]
	static let bands = ["Mids", "Highs", "Lows", "Low mids"]
}
