//
//  TrackMapCanvas.swift
//  Cog
//
//  The Track Map's drawing, shared by the macOS pane and iOS's Now
//  Playing: sections across the top, the key where it changes, a lane for
//  each instrument, the loudness below and bar lines through it all, with
//  a playhead at what is heard. Pinching zooms about where it began, the
//  map scrolls when zoomed in, and it turns the page as the playhead leaves
//  it. Only what is in view is drawn.
//

import SwiftUI

/// What the map needs of playback.
struct TrackMapPlayback {
	/// What is heard of the track, in seconds.
	let position: () -> Double
	let seek: (Double) -> Void
	let canSeek: () -> Bool
}

/// Where each part of the map goes, for a given size.
struct TrackMapLayout {
	static let keyHeight: CGFloat = 14
	static let sectionHeight: CGFloat = 16
	static let gap: CGFloat = 2

	let size: CGSize
	let laneCount: Int
	let hasLoudness: Bool

	init(size: CGSize, map: TrackMap) {
		self.size = size
		laneCount = map.lanes.count
		hasLoudness = !map.loudness.isEmpty
	}

	var keys: CGRect { CGRect(x: 0, y: 0, width: size.width, height: Self.keyHeight) }
	var sections: CGRect { CGRect(x: 0, y: keys.maxY, width: size.width, height: Self.sectionHeight) }
	/// Lanes and loudness share what is left, three to two; either has it
	/// all without the other.
	private var rest: CGRect {
		let top = sections.maxY + Self.gap
		return CGRect(x: 0, y: top, width: size.width, height: max(0, size.height - top))
	}

	var lanes: CGRect {
		CGRect(x: 0, y: rest.minY, width: size.width, height: laneCount > 0 ? rest.height * (hasLoudness ? 0.6 : 1) : 0)
	}

	func lane(_ index: Int) -> CGRect {
		let height = lanes.height / CGFloat(max(laneCount, 1))
		return CGRect(x: 0, y: lanes.minY + CGFloat(index) * height, width: size.width, height: height).insetBy(dx: 0, dy: 0.5)
	}

	var loudness: CGRect {
		guard hasLoudness else { return CGRect(x: 0, y: lanes.maxY, width: size.width, height: 0) }
		return CGRect(x: 0, y: lanes.maxY + Self.gap, width: size.width, height: max(0, size.height - lanes.maxY - Self.gap))
	}
}

/// The part of the track in view: all of it at a zoom of 1.
struct TrackMapWindow {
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

/// The map, zoomable and scrollable, with its playhead. A click (a tap)
/// plays from there, or from the section's start on the sections. In a
/// space wider than tall it is one strip; in one taller than wide, as an
/// iPhone Duo's pane, it wraps into rows, as lines of a score, so that the
/// track has the room its height gives.
@available(macOS 15, iOS 18, *)
struct TrackMapCanvas: View {
	let map: TrackMap
	let playback: TrackMapPlayback
	let isPlaying: Bool
	/// Whether the map can be seen: hidden, nothing moves.
	let isActive: Bool

	@AppStorage(TrackMapSettings.hiddenLanesKey) private var hiddenLanes = ""
	@AppStorage(TrackMapSettings.showsLoudnessKey) private var showsLoudness = true

	var body: some View {
		GeometryReader { proxy in
			let rows = TrackMapRows.rowsFitting(proxy.size)
			let laneShown = map.hidingLanes(TrackMapSettings.hidden(in: hiddenLanes))
			let shown = showsLoudness ? laneShown : laneShown.hidingLoudness()
			let menu = TrackMapShowMenu(kinds: map.lanes.map(\.kind), hasLoudness: !map.loudness.isEmpty)
			if proxy.size.height > proxy.size.width * 0.8, rows >= 2 {
				TrackMapRows(map: shown, showMenu: menu, playback: playback, isPlaying: isPlaying, isActive: isActive, visibleRows: rows)
			} else {
				TrackMapStrip(map: shown, showMenu: menu, playback: playback, isPlaying: isPlaying, isActive: isActive)
			}
		}
	}
}

/// The macOS context menu's choice of instrument lanes, for the lanes the
/// track has, and of the loudness. See ``TrackMapSettings``.
private struct TrackMapShowMenu: View {
	let kinds: [TrackMap.Lane.Kind]
	let hasLoudness: Bool

	@AppStorage(TrackMapSettings.hiddenLanesKey) private var hiddenLanes = ""
	@AppStorage(TrackMapSettings.showsLoudnessKey) private var showsLoudness = true

	var body: some View {
		if !kinds.isEmpty {
			Menu("Lanes") {
				ForEach(kinds, id: \.self) { kind in
					Toggle(TrackMapDrawing.name(kind), isOn: Binding {
						!TrackMapSettings.hidden(in: hiddenLanes).contains(kind)
					} set: {
						hiddenLanes = TrackMapSettings.setting(kind, shown: $0, in: hiddenLanes)
					})
				}
			}
		}
		if hasLoudness {
			Toggle("Loudness", isOn: $showsLoudness)
		}
	}
}

/// The map as one strip, scrolled sideways when zoomed in.
@available(macOS 15, iOS 18, *)
private struct TrackMapStrip: View {
	let map: TrackMap
	/// What can be shown or hidden, for the context menu.
	let showMenu: TrackMapShowMenu
	let playback: TrackMapPlayback
	let isPlaying: Bool
	/// Whether the map can be seen: hidden, nothing moves.
	let isActive: Bool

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
			let layout = TrackMapLayout(size: proxy.size, map: map)
			let window = window(width: width)
			ZStack(alignment: .topLeading) {
				// Only what is in view is drawn, again as it scrolls or zooms.
				Canvas { context, size in
					TrackMapDrawing(map: map, layout: TrackMapLayout(size: size, map: map), window: window).draw(in: &context)
				}
				Playhead(window: window, playback: playback, isPlaying: isPlaying, isActive: isActive, height: proxy.size.height)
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
						// point in the whole track, not in the view. Alongside
						// the scroll view's own: on iOS its pan takes two
						// fingers too, and a plain gesture never began.
						.simultaneousGesture(MagnifyGesture().onChanged { value in
							pinch(value, width: width)
						}.onEnded { _ in
							pinchZoom = nil
							pinchAnchor = nil
						})
				}
				.scrollPosition($scroll)
				// Not panned by the pinching fingers, which would fight the
				// pinch's anchor.
				.scrollDisabled(pinchZoom != nil)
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
			// On iOS, what it shows is chosen from a toolbar button, around
			// the map: TrackMapShowButton.
			#if os(macOS)
			.contextMenu {
				Button("Zoom In") { zoom(by: 2, around: playback.position(), width: width) }
					.disabled(zoom >= maximumZoom)
				Button("Zoom Out") { zoom(by: 0.5, around: playback.position(), width: width) }
					.disabled(zoom <= 1)
				Button("Zoom to Fit") { zoom(to: 1, keeping: 0, at: 0, width: width) }
					.disabled(zoom <= 1)
				Divider()
				showMenu
			}
			#endif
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
		guard zoom > 1, isPlaying, isActive, pinchZoom == nil, pendingOffset == nil,
		      Date().timeIntervalSince(lastScrolled) > Self.followDelay else { return }
		let window = window(width: width)
		let position = playback.position()
		guard position < window.start || position > window.start + window.span else { return }
		// The playhead a little in from the left, with the page ahead of it.
		let contentWidth = width * zoom
		let target = CGFloat((position - window.span * 0.05) / map.duration) * contentWidth
		let newOffset = max(0, min(contentWidth - width, target))
		offset = newOffset
		scroll.scrollTo(x: newOffset)
	}

	private func laneLabels(_ layout: TrackMapLayout) -> some View {
		TrackMapLaneLabels(map: map, layout: layout)
	}

	/// `location` is in the zoomed content, which spans the whole track.
	private func seek(to location: CGPoint, contentWidth: CGFloat, layout: TrackMapLayout) {
		guard playback.canSeek(), contentWidth > 0, map.duration > 0 else { return }
		var time = max(0, min(map.duration, Double(location.x / contentWidth) * map.duration))
		if location.y < layout.sections.maxY, let section = map.section(at: time) {
			time = section.start
		}
		playback.seek(time)
	}
}

/// The line at what is heard. While the map can be seen it follows playback
/// closely, and a few times a second otherwise, so a seek while paused
/// shows too.
private struct Playhead: View {
	let window: TrackMapWindow
	let playback: TrackMapPlayback
	let isPlaying: Bool
	let isActive: Bool
	let height: CGFloat

	var body: some View {
		GeometryReader { proxy in
			// The position is read here, in the timeline's own content, which
			// is made anew on each tick; read inside a view below it, it was
			// read only when that view's size changed.
			TimelineView(.animation(minimumInterval: isPlaying ? 1.0 / 30 : 0.25, paused: !isActive)) { _ in
				PlayheadLine(x: window.x(playback.position(), width: proxy.size.width), width: proxy.size.width, height: height)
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

/// The lanes' names, at their left.
private struct TrackMapLaneLabels: View {
	let map: TrackMap
	let layout: TrackMapLayout

	var body: some View {
		ZStack(alignment: .topLeading) {
			ForEach(Array(map.lanes.enumerated()), id: \.offset) { index, lane in
				let frame = layout.lane(index)
				if frame.height >= 9 {
					let size = min(10, frame.height - 1)
					Text(TrackMapDrawing.name(lane.kind))
						.font(.system(size: size))
						.foregroundColor(.white.opacity(0.75))
						.padding(.horizontal, 3)
						.background(Color.black.opacity(0.55))
						.offset(x: 2, y: frame.midY - size * 0.65)
				}
			}
		}
		.allowsHitTesting(false)
	}
}

/// The map wrapped into rows, each a stretch of the track, read top to
/// bottom; zoomed in from the context menu, on macOS, each row holds less
/// and the rows scroll. Not pinched: with the track moving from row to row as the
/// fingers spread, it was dizzying to follow.
@available(macOS 15, iOS 18, *)
private struct TrackMapRows: View {
	let map: TrackMap
	/// What can be shown or hidden, for the context menu.
	let showMenu: TrackMapShowMenu
	let playback: TrackMapPlayback
	let isPlaying: Bool
	let isActive: Bool
	/// How many rows the view shows at once.
	let visibleRows: Int

	@State private var zoom: CGFloat = 1
	@State private var offset: CGFloat = 0
	/// As the strip's: where a zoom wants the rows scrolled to, until the
	/// scroll view has laid out their new height.
	@State private var pendingOffset: CGFloat?
	@State private var scroll = ScrollPosition()
	@State private var lastScrolled = Date.distantPast

	/// A row needs this much for the key, sections, lanes and loudness.
	static let shortestRow: CGFloat = 110
	private static let mostRows = 6
	private static let rowGap: CGFloat = 6
	private static let shortestSpan: Double = 5
	private static let followDelay: TimeInterval = 3

	static func rowsFitting(_ size: CGSize) -> Int {
		min(mostRows, Int(size.height / shortestRow))
	}

	private var maximumZoom: CGFloat {
		max(1, CGFloat(map.duration / Self.shortestSpan / Double(visibleRows)))
	}

	/// How much of the track each row holds.
	private var rowSpan: Double {
		map.duration / Double(visibleRows) / Double(zoom)
	}

	private var rowCount: Int {
		Self.rows(for: map.duration, span: rowSpan)
	}

	/// Rows enough to hold the track; not one more for the rounding of a
	/// track that fills them exactly.
	private static func rows(for duration: Double, span: Double) -> Int {
		span > 0 ? max(1, Int((duration / span - 0.0001).rounded(.up))) : 1
	}

	private var effectiveOffset: CGFloat {
		pendingOffset ?? offset
	}

	var body: some View {
		GeometryReader { proxy in
			let width = proxy.size.width
			let rowHeight = proxy.size.height / CGFloat(visibleRows)
			let layout = TrackMapLayout(size: CGSize(width: width, height: rowHeight - Self.rowGap), map: map)
			ScrollView(.vertical) {
				LazyVStack(spacing: 0) {
					ForEach(0..<rowCount, id: \.self) { row in
						let window = TrackMapWindow(duration: map.duration, start: Double(row) * rowSpan, span: rowSpan)
						ZStack(alignment: .topLeading) {
							Canvas { context, size in
								TrackMapDrawing(map: map, layout: TrackMapLayout(size: size, map: map), window: window).draw(in: &context)
							}
							Playhead(window: window, playback: playback, isPlaying: isPlaying, isActive: isActive, height: layout.size.height)
							if row == 0 {
								TrackMapLaneLabels(map: map, layout: layout)
							}
						}
						.frame(width: width, height: layout.size.height)
						.padding(.bottom, Self.rowGap)
						.contentShape(Rectangle())
						.onTapGesture(coordinateSpace: .local) { location in
							seek(to: window.time(location.x, width: width), at: location.y, layout: layout)
						}
					}
				}
			}
			.scrollPosition($scroll)
			.scrollIndicators(zoom > 1 ? .automatic : .hidden)
			.onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, newOffset in
				if pendingOffset == nil { offset = newOffset }
			}
			.onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, contentHeight in
				guard let pending = pendingOffset, abs(contentHeight - CGFloat(rowCount) * rowHeight) < 0.5 else { return }
				pendingOffset = nil
				offset = pending
				scroll.scrollTo(y: pending)
			}
			.onScrollPhaseChange { _, phase in
				if phase == .interacting || phase == .decelerating {
					lastScrolled = Date()
				}
			}
			// On iOS, what it shows is chosen from a toolbar button, around
			// the map: TrackMapShowButton.
			#if os(macOS)
			.contextMenu {
				Button("Zoom In") { zoom(to: zoom * 2, keeping: playback.position(), at: rowHeight, rowHeight: rowHeight, height: proxy.size.height) }
					.disabled(zoom >= maximumZoom)
				Button("Zoom Out") { zoom(to: zoom / 2, keeping: playback.position(), at: rowHeight, rowHeight: rowHeight, height: proxy.size.height) }
					.disabled(zoom <= 1)
				Button("Zoom to Fit") { zoom(to: 1, keeping: 0, at: 0, rowHeight: rowHeight, height: proxy.size.height) }
					.disabled(zoom <= 1)
				Divider()
				showMenu
			}
			#endif
			.onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
				follow(rowHeight: rowHeight, height: proxy.size.height)
			}
		}
	}

	private func seek(to time: Double, at y: CGFloat, layout: TrackMapLayout) {
		guard playback.canSeek(), map.duration > 0, time >= 0, time <= map.duration else { return }
		var target = time
		if y < layout.sections.maxY, let section = map.section(at: time) {
			target = section.start
		}
		playback.seek(target)
	}

	/// Zooms, keeping the row holding `time` at `y` from the view's top.
	private func zoom(to newZoom: CGFloat, keeping time: Double, at y: CGFloat, rowHeight: CGFloat, height: CGFloat) {
		let clamped = max(1, min(maximumZoom, newZoom))
		let span = map.duration / Double(visibleRows) / Double(clamped)
		let contentHeight = CGFloat(Self.rows(for: map.duration, span: span)) * rowHeight
		let row = CGFloat(Int(time / span))
		// The row's middle where the anchor was.
		let target = row * rowHeight + rowHeight / 2 - y
		let newOffset = max(0, min(contentHeight - height, target))
		if abs(clamped - zoom) < 0.0001 {
			pendingOffset = nil
			offset = newOffset
			scroll.scrollTo(y: newOffset)
		} else {
			zoom = clamped
			pendingOffset = newOffset
		}
	}

	/// Zoomed in and playing, the playhead's row is kept in view: put at
	/// the top when it goes below the last row shown, or above the first.
	private func follow(rowHeight: CGFloat, height: CGFloat) {
		guard zoom > 1, isPlaying, isActive, pendingOffset == nil,
		      Date().timeIntervalSince(lastScrolled) > Self.followDelay, rowHeight > 0 else { return }
		let row = CGFloat(Int(playback.position() / rowSpan))
		let top = row * rowHeight
		guard top < effectiveOffset || top + rowHeight > effectiveOffset + height else { return }
		let newOffset = max(0, min(CGFloat(rowCount) * rowHeight - height, top))
		offset = newOffset
		scroll.scrollTo(y: newOffset)
	}
}

/// Draws everything but the playhead, of the part of the track in view.
struct TrackMapDrawing {
	let map: TrackMap
	let layout: TrackMapLayout
	let window: TrackMapWindow

	static let sectionColors: [Color] = TrackMap.sectionRGB.map { Color(red: $0.red, green: $0.green, blue: $0.blue) }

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

	/// Each lane filled from its foot to how much the instrument is heard,
	/// as a small area chart: the most heard in each column of pixels, so
	/// zoomed in far a value spans several columns.
	private func drawLanes(_ context: inout GraphicsContext) {
		let columns = max(1, Int(width.rounded(.up)))
		let columnWidth = width / CGFloat(columns)
		for (index, lane) in map.lanes.enumerated() {
			let frame = layout.lane(index)
			let color = Self.color(lane.kind)
			context.fill(Path(frame), with: .color(color.opacity(0.08)))
			guard !lane.activity.isEmpty else { continue }
			var area = Path()
			for column in 0..<columns {
				let from = Int(window.time(CGFloat(column) * columnWidth, width: width) * lane.rate)
				let to = max(from + 1, Int(window.time(CGFloat(column + 1) * columnWidth, width: width) * lane.rate))
				guard from >= 0, from < lane.activity.count else { continue }
				let level = CGFloat(lane.activity[from..<min(to, lane.activity.count)].max() ?? 0)
				guard level > 0.03 else { continue }
				let height = level * frame.height
				area.addRect(CGRect(x: CGFloat(column) * columnWidth, y: frame.maxY - height, width: columnWidth + 0.5, height: height))
			}
			context.fill(area, with: .color(color.opacity(0.7)))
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
