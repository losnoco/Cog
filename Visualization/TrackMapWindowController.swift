//
//  TrackMapWindowController.swift
//  Cog
//
//  The Track Map: the playing track laid out end to end from its Music
//  Analysis, with a playhead at what is heard. Sections across the top, the
//  key where it changes, a lane for each instrument showing where it is
//  heard, the loudness below, and bar lines through it all. A click seeks
//  there; a click on the sections seeks to the section's start.
//

import Cocoa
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
	private var observers: [NSObjectProtocol] = []

	init() {
		let center = NotificationCenter.default
		observers.append(center.addObserver(forName: TrackAnalysisSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
			MainActor.assumeIsolated { self?.reload() }
		})
		observers.append(center.addObserver(forName: TrackAnalysisSettings.progressNotification, object: nil, queue: .main) { [weak self] note in
			let url = note.userInfo?[TrackAnalysisSettings.urlKey] as? URL
			let fraction = note.userInfo?[TrackAnalysisSettings.fractionKey] as? Double
			MainActor.assumeIsolated {
				guard let self, case .analyzing = self.phase, url == self.url else { return }
				self.phase = .analyzing(fraction: fraction)
			}
		})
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
		if #available(macOS 27, *) {
			shownURL = url
			phase = .analyzing(fraction: nil)
			load = Task { [weak self] in
				let analysis = await TrackAnalysisLoader.load(url)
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

/// Owns the Track Map, in its window or docked. Instantiated by MainMenu.xib,
/// which connects `playbackController` and `currentEntryController` and
/// targets showWindow:.
@objc(TrackMapWindowController)
final class TrackMapWindowController: PaneWindowController {
	@IBOutlet var playbackController: PlaybackController?
	@IBOutlet var currentEntryController: NSObjectController?

	private let model = TrackMapModel()
	private var observations: [NSKeyValueObservation] = []

	override var paneIdentifier: String {
		"trackMap"
	}

	override var paneTitle: String {
		NSLocalizedString("Track Map", comment: "Track Map visualizer window title")
	}

	override var defaultPlacement: PanePlacement {
		PanePlacement(edge: .bottom, position: 3, size: 170)
	}

	override var paneAppearance: NSAppearance? {
		NSAppearance(named: .darkAqua)
	}

	override func awakeFromNib() {
		super.awakeFromNib()
		MainActor.assumeIsolated {
			model.position = { [weak self] in self?.playbackController?.audioPlayer.amountPlayed() ?? 0 }
			model.seek = { [weak self] time in self?.playbackController?.seek(self, toTime: time) }
			model.canSeek = { [weak self] in self?.playbackController?.seekable ?? false }
			if let currentEntryController {
				observations.append(currentEntryController.observe(\.content, options: [.initial]) { [weak self] controller, _ in
					let url = (controller.content as? PlaylistEntry)?.url
					MainActor.assumeIsolated { self?.model.url = url }
				})
			}
			let center = NotificationCenter.default
			for name in ["CogPlaybackDidBeginNotificiation", "CogPlaybackDidPauseNotificiation",
			             "CogPlaybackDidResumeNotificiation", "CogPlaybackDidStopNotificiation"] {
				center.addObserver(self, selector: #selector(playbackStatusDidChange(_:)), name: Notification.Name(name), object: nil)
			}
			// Music Understanding came with macOS 27: before it, there is no
			// map to show.
			if !TrackAnalysisSettings.isAvailable {
				Self.menuItems(targeting: self).forEach { $0.isHidden = true }
			}
		}
	}

	private static func menuItems(targeting target: AnyObject) -> [NSMenuItem] {
		func walk(_ menu: NSMenu?) -> [NSMenuItem] {
			(menu?.items ?? []).flatMap { item in (item.target === target ? [item] : []) + walk(item.submenu) }
		}
		return walk(NSApp.mainMenu)
	}

	override func makePaneView() -> NSView {
		hostingView(TrackMapView(model: model))
	}

	override func makeWindow() -> NSWindow {
		let window = NSWindow(
			contentRect: NSRect(x: 196, y: 240, width: 720, height: 170),
			styleMask: [.titled, .closable, .miniaturizable, .resizable],
			backing: .buffered,
			defer: true
		)
		window.title = paneTitle
		window.appearance = NSAppearance(named: .darkAqua)
		window.titlebarAppearsTransparent = true
		window.isReleasedWhenClosed = false
		window.contentMinSize = NSSize(width: 240, height: 110)
		window.setFrameAutosaveName("TrackMap")
		return window
	}

	override func paneVisibilityDidChange() {
		if model.isVisible != isPaneVisible {
			model.isVisible = isPaneVisible
			model.visibilityChanged()
		}
		if isPaneVisible {
			model.status = playbackController?.playbackStatus ?? .stopped
		}
	}

	@objc private func playbackStatusDidChange(_ notification: Notification) {
		// The notifications come before PlaybackController's status changes,
		// so the status is the notification's.
		switch notification.name.rawValue {
		case "CogPlaybackDidBeginNotificiation", "CogPlaybackDidResumeNotificiation":
			model.status = .playing
		case "CogPlaybackDidPauseNotificiation":
			model.status = .paused
		default:
			model.status = .stopped
		}
	}
}

// MARK: - Views

private struct TrackMapView: View {
	@ObservedObject var model: TrackMapModel

	var body: some View {
		ZStack {
			Color.black
			switch model.phase {
			case .off:
				VStack(spacing: 6) {
					Button("Turn On Music Analysis…") {
						NSApp.sendAction(#selector(AppController.showMusicAnalysisSettings(_:)), to: nil, from: nil)
					}
					Text("The Track Map shows the playing track’s sections, instruments and loudness. Analysis runs on this Mac; nothing is sent anywhere.")
						.font(.caption)
						.foregroundColor(.secondary)
						.multilineTextAlignment(.center)
						.frame(maxWidth: 360)
				}
				.padding()
			case .idle:
				message(Text("Nothing is playing."))
			case let .analyzing(fraction):
				VStack(spacing: 6) {
					Text(fraction ?? 0 >= 1 ? "Finishing…" : "Analyzing…")
						.foregroundColor(.secondary)
					if let fraction, fraction < 1 {
						ProgressView(value: fraction).frame(maxWidth: 240)
					} else {
						ProgressView().progressViewStyle(.linear).frame(maxWidth: 240)
					}
				}
				.font(.caption)
			case let .found(map):
				if #available(macOS 27, *) {
					// A new track starts whole, not at the last one's zoom.
					TrackMapCanvas(map: map, model: model)
						.id(model.url)
				}
			case .unavailable:
				message(Text("Not available for this track"))
			}
		}
	}

	private func message(_ text: Text) -> some View {
		text.font(.caption).foregroundColor(.secondary)
	}
}

/// Where each part of the map goes, for a given size.
private struct TrackMapLayout {
	static let keyHeight: CGFloat = 14
	static let sectionHeight: CGFloat = 16
	static let gap: CGFloat = 2

	let size: CGSize
	let laneCount: Int

	var keys: CGRect { CGRect(x: 0, y: 0, width: size.width, height: Self.keyHeight) }
	var sections: CGRect { CGRect(x: 0, y: keys.maxY, width: size.width, height: Self.sectionHeight) }
	/// Lanes and loudness share what is left, three to two.
	private var rest: CGRect {
		let top = sections.maxY + Self.gap
		return CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
	}

	var lanes: CGRect {
		CGRect(x: 0, y: rest.minY, width: size.width, height: laneCount > 0 ? rest.height * 0.6 : 0)
	}

	func lane(_ index: Int) -> CGRect {
		let height = lanes.height / CGFloat(max(laneCount, 1))
		return CGRect(x: 0, y: lanes.minY + CGFloat(index) * height, width: size.width, height: height).insetBy(dx: 0, dy: 0.5)
	}

	var loudness: CGRect {
		CGRect(x: 0, y: lanes.maxY + Self.gap, width: size.width, height: max(0, size.height - lanes.maxY - Self.gap))
	}
}

/// The part of the track in view: all of it at a zoom of 1.
private struct TrackMapWindow {
	let duration: Double
	/// In seconds.
	var start: Double
	var span: Double

	func x(_ time: Double, width: CGFloat) -> CGFloat {
		span > 0 ? CGFloat((time - start) / span) * width : 0
	}

	func time(_ x: CGFloat, width: CGFloat) -> Double {
		width > 0 ? start + Double(x / width) * span : start
	}
}

@available(macOS 27, *)
private struct TrackMapCanvas: View {
	let map: TrackMap
	@ObservedObject var model: TrackMapModel

	/// 1 shows the whole track; at most, five seconds fill the width.
	@State private var zoom: CGFloat = 1
	/// The zoom when a pinch began.
	@State private var pinchZoom: CGFloat?
	/// The time under the fingers when a pinch began, and how far from the
	/// left it was: held for the whole pinch.
	@State private var pinchAnchor: (time: Double, x: CGFloat)?
	/// How far the zoomed map is scrolled, in points.
	@State private var offset: CGFloat = 0
	/// Where a zoom wants the map scrolled to, until the scroll view has
	/// laid out the content at its new width: asked before, it clamps the
	/// offset to the old width, and the map drifts.
	@State private var pendingOffset: CGFloat?
	@State private var scroll = ScrollPosition()
	/// When the map was last scrolled by hand: it does not follow the
	/// playhead away from where it was put for a while.
	@State private var lastScrolled = Date.distantPast

	private static let shortestSpan: Double = 5
	private static let followDelay: TimeInterval = 3

	private var maximumZoom: CGFloat {
		max(1, CGFloat(map.duration / Self.shortestSpan))
	}

	var body: some View {
		GeometryReader { proxy in
			let width = proxy.size.width
			let layout = TrackMapLayout(size: proxy.size, laneCount: map.lanes.count)
			let window = window(width: width)
			ZStack(alignment: .topLeading) {
				// Only what is in view is drawn, again as it scrolls or zooms.
				Canvas { context, size in
					TrackMapDrawing(map: map, layout: TrackMapLayout(size: size, laneCount: map.lanes.count), window: window).draw(in: &context)
				}
				Playhead(model: model, window: window, height: proxy.size.height)
				laneLabels(layout)
				// Scrolls the zoomed map, natively, and takes the clicks.
				ScrollView(.horizontal) {
					Color.clear
						.frame(width: width * zoom, height: proxy.size.height)
						.contentShape(Rectangle())
						.onTapGesture(coordinateSpace: .local) { location in
							seek(to: location, contentWidth: width * zoom, layout: layout)
						}
						// On the content, so that where a pinch begins is a
						// point in the whole track, not in the view.
						.gesture(MagnifyGesture().onChanged { value in
							pinch(value, width: width)
						}.onEnded { _ in
							pinchZoom = nil
							pinchAnchor = nil
						})
				}
				.scrollPosition($scroll)
				.scrollIndicators(zoom > 1 ? .automatic : .hidden)
				.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.x } action: { _, newOffset in
					// While a zoom waits for the new width, what the scroll view
					// says is the old width's.
					if pendingOffset == nil { offset = newOffset }
				}
				.onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.width } action: { _, contentWidth in
					guard let pending = pendingOffset, abs(contentWidth - width * zoom) < 0.5 else { return }
					pendingOffset = nil
					offset = pending
					scroll.scrollTo(x: pending)
				}
				.onScrollPhaseChange { _, phase in
					if phase == .interacting || phase == .decelerating {
						lastScrolled = Date()
					}
				}
			}
			.contextMenu {
				Button("Zoom In") { zoom(by: 2, around: model.position(), width: width) }
					.disabled(zoom >= maximumZoom)
				Button("Zoom Out") { zoom(by: 0.5, around: model.position(), width: width) }
					.disabled(zoom <= 1)
				Button("Zoom to Fit") { zoom(to: 1, keeping: 0, at: 0, width: width) }
					.disabled(zoom <= 1)
			}
			.help(Text("Click to play from there; click a section to play it from its start. Pinch to zoom."))
			// Zoomed in, the map turns the page as the playhead leaves it.
			.onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
				follow(width: width)
			}
		}
	}

	/// Where the map is scrolled to, or is about to be.
	private var effectiveOffset: CGFloat {
		pendingOffset ?? offset
	}

	private func window(width: CGFloat) -> TrackMapWindow {
		let span = map.duration / Double(zoom)
		let contentWidth = width * zoom
		let start = contentWidth > 0 ? Double(effectiveOffset / contentWidth) * map.duration : 0
		return TrackMapWindow(duration: map.duration, start: max(0, min(start, map.duration - span)), span: span)
	}

	/// Keeps the point the pinch began at under the fingers.
	///
	/// `startLocation` is in the content's coordinates as they are now, so
	/// it moves as the content widens: read once, at the first change, when
	/// the content is as wide as when the pinch began, it gives the anchor
	/// for the whole pinch.
	private func pinch(_ value: MagnifyGesture.Value, width: CGFloat) {
		guard width > 0, map.duration > 0 else { return }
		if pinchZoom == nil {
			let base = zoom
			let offset = effectiveOffset
			let contentX = value.startLocation.x
			pinchZoom = base
			pinchAnchor = (time: Double(contentX / (width * base)) * map.duration, x: contentX - offset)
		}
		guard let base = pinchZoom, let anchor = pinchAnchor else { return }
		zoom(to: base * value.magnification, keeping: anchor.time, at: anchor.x, width: width)
	}

	private func zoom(by factor: CGFloat, around time: Double, width: CGFloat) {
		let current = window(width: width)
		let x = time >= current.start && time <= current.start + current.span ? current.x(time, width: width) : width / 2
		let anchor = time >= current.start && time <= current.start + current.span ? time : current.time(width / 2, width: width)
		zoom(to: zoom * factor, keeping: anchor, at: x, width: width)
	}

	/// Zooms, keeping `time` at `x` points from the left.
	private func zoom(to newZoom: CGFloat, keeping time: Double, at x: CGFloat, width: CGFloat) {
		let clamped = max(1, min(maximumZoom, newZoom))
		let contentWidth = width * clamped
		let target = map.duration > 0 ? CGFloat(time / map.duration) * contentWidth - x : 0
		let newOffset = max(0, min(contentWidth - width, target))
		if abs(clamped - zoom) < 0.0001 {
			// The width stays: scroll at once.
			pendingOffset = nil
			offset = newOffset
			scroll.scrollTo(x: newOffset)
		} else {
			zoom = clamped
			pendingOffset = newOffset
		}
	}

	private func follow(width: CGFloat) {
		guard zoom > 1, model.status == .playing, model.isVisible, pinchZoom == nil, pendingOffset == nil,
		      Date().timeIntervalSince(lastScrolled) > Self.followDelay else { return }
		let window = window(width: width)
		let position = model.position()
		guard position < window.start || position > window.start + window.span else { return }
		// The playhead a little in from the left, with the page ahead of it.
		let contentWidth = width * zoom
		let target = CGFloat((position - window.span * 0.05) / map.duration) * contentWidth
		let newOffset = max(0, min(contentWidth - width, target))
		offset = newOffset
		scroll.scrollTo(x: newOffset)
	}

	private func laneLabels(_ layout: TrackMapLayout) -> some View {
		ZStack(alignment: .topLeading) {
			ForEach(Array(map.lanes.enumerated()), id: \.offset) { index, lane in
				let frame = layout.lane(index)
				if frame.height >= 10 {
					Text(TrackMapDrawing.name(lane.kind))
						.font(.system(size: min(10, frame.height - 2)))
						.foregroundColor(.white.opacity(0.75))
						.padding(.horizontal, 3)
						.background(Color.black.opacity(0.55))
						.offset(x: 2, y: frame.midY - min(10, frame.height - 2) * 0.65)
				}
			}
		}
		.allowsHitTesting(false)
	}

	/// `location` is in the zoomed content, which spans the whole track.
	private func seek(to location: CGPoint, contentWidth: CGFloat, layout: TrackMapLayout) {
		guard model.canSeek(), contentWidth > 0, map.duration > 0 else { return }
		var time = max(0, min(map.duration, Double(location.x / contentWidth) * map.duration))
		if location.y < layout.sections.maxY, let section = map.section(at: time) {
			time = section.start
		}
		model.seek(time)
	}
}

/// The line at what is heard. While the map can be seen it follows playback
/// closely, and a few times a second otherwise, so a seek while paused
/// shows too.
@available(macOS 27, *)
private struct Playhead: View {
	@ObservedObject var model: TrackMapModel
	let window: TrackMapWindow
	let height: CGFloat

	var body: some View {
		GeometryReader { proxy in
			// The position is read here, in the timeline's own content, which
			// is made anew on each tick; read inside a view below it, it was
			// read only when that view's size changed.
			TimelineView(.animation(minimumInterval: model.status == .playing ? 1.0 / 30 : 0.25, paused: !model.isVisible)) { _ in
				PlayheadLine(x: window.x(model.position(), width: proxy.size.width), width: proxy.size.width, height: height)
			}
		}
		.allowsHitTesting(false)
	}
}

private struct PlayheadLine: View {
	let x: CGFloat
	let width: CGFloat
	let height: CGFloat

	var body: some View {
		ZStack(alignment: .topLeading) {
			// What has been heard, a little dimmer.
			Rectangle()
				.fill(Color.black.opacity(0.25))
				.frame(width: max(0, min(width, x)), height: height)
			if x >= 0, x <= width {
				Rectangle()
					.fill(Color.white)
					.frame(width: 1.5, height: height)
					.offset(x: x - 0.75)
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
	}
}

/// Draws everything but the playhead, of the part of the track in view.
private struct TrackMapDrawing {
	let map: TrackMap
	let layout: TrackMapLayout
	let window: TrackMapWindow

	static let sectionColors: [Color] = [
		Color(red: 0.36, green: 0.55, blue: 0.95), Color(red: 0.93, green: 0.55, blue: 0.27),
		Color(red: 0.45, green: 0.78, blue: 0.47), Color(red: 0.80, green: 0.45, blue: 0.85),
		Color(red: 0.95, green: 0.78, blue: 0.30), Color(red: 0.35, green: 0.78, blue: 0.82),
	]

	static func color(_ kind: TrackMap.Lane.Kind) -> Color {
		switch kind {
		case .vocals: return Color(red: 1.0, green: 0.42, blue: 0.62)
		case .drums: return Color(red: 1.0, green: 0.66, blue: 0.25)
		case .bass: return Color(red: 0.38, green: 0.62, blue: 1.0)
		case .other: return Color(red: 0.50, green: 0.85, blue: 0.55)
		}
	}

	static func name(_ kind: TrackMap.Lane.Kind) -> String {
		switch kind {
		case .vocals: return NSLocalizedString("Vocals", comment: "Track Map lane")
		case .drums: return NSLocalizedString("Drums", comment: "Track Map lane")
		case .bass: return NSLocalizedString("Bass", comment: "Track Map lane")
		case .other: return NSLocalizedString("Other", comment: "Track Map lane: instruments other than vocals, drums and bass")
		}
	}

	private var width: CGFloat { layout.size.width }
	private var end: Double { window.start + window.span }

	private func x(_ time: Double) -> CGFloat {
		window.x(time, width: width)
	}

	private func visible(_ from: Double, _ to: Double) -> Bool {
		to >= window.start && from <= end
	}

	func draw(in context: inout GraphicsContext) {
		guard width > 0, map.duration > 0, window.span > 0 else { return }
		drawSections(&context)
		drawKeys(&context)
		drawLanes(&context)
		drawLoudness(&context)
		drawBeats(&context)
	}

	private func drawSections(_ context: inout GraphicsContext) {
		let band = layout.sections
		for (index, section) in map.sections.enumerated() where visible(section.start, section.end) {
			let rect = CGRect(x: x(section.start), y: band.minY, width: max(1, x(section.end) - x(section.start)), height: band.height)
			let color = Self.sectionColors[index % Self.sectionColors.count]
			context.fill(Path(rect.insetBy(dx: 0.5, dy: 0)), with: .color(color.opacity(0.85)))
		}
		// Segments within the sections, as ticks along the band's foot.
		for start in map.segmentStarts where visible(start, start) {
			context.fill(Path(CGRect(x: x(start), y: band.maxY - 5, width: 1, height: 5)), with: .color(.black.opacity(0.6)))
		}
	}

	private func drawKeys(_ context: inout GraphicsContext) {
		let band = layout.keys
		for (index, change) in map.keyChanges.enumerated() {
			let changeEnd = index + 1 < map.keyChanges.count ? map.keyChanges[index + 1].time : map.duration
			guard visible(change.time, changeEnd) else { continue }
			let left = x(change.time)
			if index > 0, left >= 0 {
				context.fill(Path(CGRect(x: left, y: band.minY, width: 1, height: band.height)), with: .color(.white.opacity(0.5)))
			}
			// At the key's start, or the left edge for a key begun before the
			// view; only where there is room for it.
			let from = max(0, left)
			let to = min(width, x(changeEnd))
			let text = context.resolve(Text(change.name).font(.system(size: 10)).foregroundColor(.white.opacity(0.85)))
			let size = text.measure(in: CGSize(width: .greatestFiniteMagnitude, height: band.height))
			if size.width + 6 <= to - from {
				context.draw(text, at: CGPoint(x: from + 3, y: band.midY), anchor: .leading)
			}
		}
	}

	private func drawLanes(_ context: inout GraphicsContext) {
		let columns = max(1, Int(width.rounded(.up)))
		let columnWidth = width / CGFloat(columns)
		for (index, lane) in map.lanes.enumerated() {
			let frame = layout.lane(index)
			let color = Self.color(lane.kind)
			context.fill(Path(frame), with: .color(color.opacity(0.06)))
			guard !lane.activity.isEmpty else { continue }
			// The most heard in each column of pixels: zoomed in far, a value
			// spans several columns.
			for column in 0..<columns {
				let from = Int(window.time(CGFloat(column) * columnWidth, width: width) * lane.rate)
				let to = max(from + 1, Int(window.time(CGFloat(column + 1) * columnWidth, width: width) * lane.rate))
				guard from >= 0, from < lane.activity.count else { continue }
				let level = lane.activity[from..<min(to, lane.activity.count)].max() ?? 0
				guard level > 0.05 else { continue }
				let rect = CGRect(x: CGFloat(column) * columnWidth, y: frame.minY, width: columnWidth + 0.5, height: frame.height)
				context.fill(Path(rect), with: .color(color.opacity(Double(level) * 0.9)))
			}
		}
	}

	/// Short-term loudness from −40 LUFS (the floor) up to 0, as a filled
	/// curve, and the track's integrated loudness as a line across.
	private func drawLoudness(_ context: inout GraphicsContext) {
		let frame = layout.loudness
		guard frame.height > 4, !map.loudness.isEmpty else { return }
		let floor: Float = -40
		func y(_ lufs: Float) -> CGFloat {
			let level = CGFloat(max(0, min(1, (lufs - floor) / -floor)))
			return frame.maxY - level * frame.height
		}
		// The points in view, and one either side, so the curve reaches the
		// edges.
		let times = map.loudnessTimes
		let first = max(0, (times.firstIndex { Double($0) >= window.start } ?? times.count) - 1)
		let last = min(times.count - 1, times.firstIndex { Double($0) > end } ?? times.count - 1)
		guard first <= last else { return }
		var curve = Path()
		curve.move(to: CGPoint(x: x(Double(times[first])), y: frame.maxY))
		for index in first...last {
			let lufs = map.loudness[index]
			curve.addLine(to: CGPoint(x: x(Double(times[index])), y: y(lufs.isFinite ? lufs : floor)))
		}
		curve.addLine(to: CGPoint(x: x(Double(times[last])), y: frame.maxY))
		curve.closeSubpath()
		context.fill(curve, with: .linearGradient(Gradient(colors: [Color.white.opacity(0.55), Color.white.opacity(0.12)]),
		                                          startPoint: CGPoint(x: 0, y: frame.minY), endPoint: CGPoint(x: 0, y: frame.maxY)))
		if let integrated = map.integratedLoudness, integrated.isFinite {
			var line = Path()
			line.move(to: CGPoint(x: 0, y: y(integrated)))
			line.addLine(to: CGPoint(x: width, y: y(integrated)))
			context.stroke(line, with: .color(.yellow.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
		}
	}

	/// Bar lines through the lanes and loudness, and beats between them
	/// where there is room to tell them apart.
	private func drawBeats(_ context: inout GraphicsContext) {
		let top = layout.lanes.minY
		let height = layout.size.height - top
		func lines(_ times: [Double], opacity: Double) {
			var path = Path()
			for time in times where visible(time, time) {
				path.addRect(CGRect(x: x(time), y: top, width: 0.5, height: height))
			}
			context.fill(path, with: .color(.white.opacity(opacity)))
		}
		func spacing(_ times: [Double]) -> CGFloat {
			guard times.count > 1, map.duration > 0 else { return 0 }
			return CGFloat(map.duration / Double(times.count) / window.span) * width
		}
		if spacing(map.beats) >= 6 {
			lines(map.beats, opacity: 0.08)
		}
		if spacing(map.bars) >= 4 {
			lines(map.bars, opacity: 0.22)
		}
	}
}
