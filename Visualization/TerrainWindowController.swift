import Cocoa
import CogAudio
import CogPlaylist
import MetalKit
import SwiftUI

@objc(TerrainWindowController)
final class TerrainWindowController: PaneWindowController {
	@IBOutlet var playbackController: PlaybackController?
	@IBOutlet var currentEntryController: NSObjectController?
	private var surface: TerrainView?
	private var entryObservation: NSKeyValueObservation?
	private var entry: PlaylistEntry? { currentEntryController?.content as? PlaylistEntry }

	override var paneIdentifier: String { "terrain3D" }
	override var paneTitle: String { NSLocalizedString("3D Visualizer", comment: "3D pane") }
	override var defaultPlacement: PanePlacement { PanePlacement(edge: .bottom, position: 4, size: 280) }
	override var paneAppearance: NSAppearance? { NSAppearance(named: .darkAqua) }

	override func awakeFromNib() {
		super.awakeFromNib()
		MainActor.assumeIsolated {
			// Observe track starts even if the pane first opens mid-song.
			_ = WaveformController.shared
			entryObservation = currentEntryController?.observe(\.content) { [weak self] _, _ in
				MainActor.assumeIsolated { self?.refresh() }
			}
		}
		let center = NotificationCenter.default
		for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
			center.addObserver(self, selector: #selector(fullScreenChanged(_:)), name: name, object: nil)
		}
		for name in ["CogPlaybackDidBeginNotificiation", "CogPlaybackDidPauseNotificiation",
		             "CogPlaybackDidResumeNotificiation", "CogPlaybackDidStopNotificiation"] {
			center.addObserver(self, selector: #selector(playbackChanged), name: Notification.Name(name), object: nil)
		}
	}

	@objc private func playbackChanged() {
		// Notifications precede the change to playbackStatus.
		DispatchQueue.main.async { [weak self] in self?.refresh() }
	}

	@objc private func fullScreenChanged(_ note: Notification) {
		guard let host = note.object as? NSWindow, host === surface?.window else { return }
		refresh()
	}

	private func refresh() {
		guard let surface else { return }
		let status = playbackController?.playbackStatus ?? .stopped
		let fullscreen = isPaneVisible && !PaneManager.shared.isDocked(self) && surface.window?.styleMask.contains(.fullScreen) == true
		surface.updateTransport(fullscreen: fullscreen, entry: entry, status: status)
		surface.sync(visible: isPaneVisible, status: status, url: status == .stopped ? nil : entry?.url)
	}

	override func paneVisibilityDidChange() { refresh() }

	override func makePaneView() -> NSView {
		guard let device = MTLCreateSystemDefaultDevice(), let renderer = TerrainRenderer(device: device) else {
			return NSTextField(wrappingLabelWithString: NSLocalizedString("3D rendering unavailable", comment: "Metal unavailable"))
		}
		renderer.waveform = { WaveformController.shared.landscapeWaveform(for: $0) }
		renderer.position = { [weak self] in self?.playbackController?.audioPlayer.amountPlayed() ?? 0 }
		renderer.duration = { [weak self] in self?.entry?.length.doubleValue ?? 0 }
		let view = TerrainView(device: device, renderer: renderer)
		view.transport.playbackController = playbackController
		view.fullScreen = { [weak self] in
			guard let self else { return }
			if PaneManager.shared.isDocked(self) { PaneManager.shared.float(self) }
			self.window?.toggleFullScreen(nil)
		}
		surface = view
		return view
	}

	override func makeWindow() -> NSWindow {
		let window = NSWindow(contentRect: NSRect(x: 196, y: 240, width: 800, height: 450),
		                      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
		window.title = paneTitle
		window.appearance = paneAppearance
		window.collectionBehavior.insert(.fullScreenPrimary)
		window.isReleasedWhenClosed = false
		return window
	}
}

@MainActor private final class TerrainTransport: VisualizerTransport {
	weak var playbackController: PlaybackController?
	@Published var entry: PlaylistEntry?
	@Published var status: CogStatus = .stopped
	@Published var position = 0.0
	@Published var isSeekable = false
	@Published var volume = 0.0
}

private final class ProgressHost: NSHostingView<TerrainProgress> {
	override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// Keep the noninteractive meter panel transparent to camera gestures.
@available(macOS 26, *)
private final class MeterGlass: NSGlassEffectView {
	override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class TerrainView: MTKView {
	let transport = TerrainTransport()
	private var hud: NSView?
	private var positionTimer: Timer?
	private var mouseMonitor: Any?
	private var progressTop: NSLayoutConstraint!
	private var compactPlacement: [NSLayoutConstraint] = []
	private var fullscreenPlacement: [NSLayoutConstraint] = []
	let renderer: TerrainRenderer
	var fullScreen: () -> Void = {}
	private let buttons = NSStackView()
	private let meters = HighwayMeters()
	private lazy var overlay = panel(buttons, radius: 12, interactive: true)
	private lazy var meterPanel = panel(meters, radius: 9, interactive: false)
	private var tracking: NSTrackingArea?
	private let defaults = UserDefaults.standard
	private var visible = false
	private var status: CogStatus = .stopped
	private var track: URL?
	private let scenes = TerrainScene.allCases.map(\.title)
	private var prefix: String { renderer.scene.preferencePrefix }

	init(device: MTLDevice, renderer: TerrainRenderer) {
		self.renderer = renderer
		super.init(frame: NSRect(x: 0, y: 0, width: 800, height: 450), device: device)
		depthStencilPixelFormat = .depth32Float
		isPaused = true
		delegate = renderer
		let progress = ProgressHost(rootView: TerrainProgress(map: renderer.map))
		progress.translatesAutoresizingMaskIntoConstraints = false
		if #available(macOS 13, *) { progress.sizingOptions = [] }
		addSubview(progress)
		let progressWidth = progress.widthAnchor.constraint(equalToConstant: 200)
		progressWidth.priority = .defaultHigh
		progressTop = progress.topAnchor.constraint(equalTo: topAnchor, constant: 8)
		NSLayoutConstraint.activate([progressWidth, progressTop,
		                             progress.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.92),
		                             progress.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
		                             progress.heightAnchor.constraint(equalToConstant: 38)])
		meterPanel.translatesAutoresizingMaskIntoConstraints = false
		addSubview(meterPanel)
		let idealWidth = meterPanel.widthAnchor.constraint(equalToConstant: 328)
		idealWidth.priority = .defaultHigh
		NSLayoutConstraint.activate([idealWidth, meterPanel.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.96),
		                             meterPanel.heightAnchor.constraint(equalToConstant: 32),
		                             meterPanel.centerXAnchor.constraint(equalTo: centerXAnchor),
		                             meterPanel.topAnchor.constraint(equalTo: topAnchor, constant: 8)])
		renderer.highwayMeters = { [weak self] levels, mask in self?.meters.update(levels, mapped: mask) }
		buttons.orientation = .horizontal
		buttons.spacing = 5
		buttons.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
		for (tag, icon) in ["mountain.2", "camera", "gearshape", "arrow.up.left.and.arrow.down.right"].enumerated() {
			let label = localized(["Scene", "Camera", "Settings", "Full Screen"][tag])
			let symbol = NSImage(systemSymbolName: icon, accessibilityDescription: label)
				?? NSImage(systemSymbolName: "waveform", accessibilityDescription: label)!
			let button = NSButton(image: symbol, target: self, action: #selector(openControl(_:)))
			button.tag = tag
			button.toolTip = label
			button.bezelStyle = .texturedRounded
			if #available(macOS 26, *) {
				button.isBordered = false
				button.widthAnchor.constraint(equalToConstant: 30).isActive = true
				button.heightAnchor.constraint(equalToConstant: 28).isActive = true
			}
			buttons.addArrangedSubview(button)
		}
		overlay.translatesAutoresizingMaskIntoConstraints = false
		addSubview(overlay)
		compactPlacement = [overlay.centerXAnchor.constraint(equalTo: centerXAnchor),
		                    overlay.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10)]
		fullscreenPlacement = [overlay.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
		                       overlay.topAnchor.constraint(equalTo: topAnchor, constant: 12)]
		NSLayoutConstraint.activate(compactPlacement)
		NotificationCenter.default.addObserver(self, selector: #selector(rateChanged), name: UserDefaults.didChangeNotification, object: defaults)
		rateChanged()
		loadScene()
	}

	private func panel(_ content: NSView, radius: CGFloat, interactive: Bool) -> NSView {
		if #available(macOS 26, *) {
			let glass = interactive ? NSGlassEffectView() : MeterGlass()
			glass.style = .regular
			glass.cornerRadius = radius
			if #available(macOS 27, *) { glass.effectIsInteractive = interactive }
			// The buttons size their glass, while the responsive meter panel
			// sizes its contents as the pane resizes.
			content.translatesAutoresizingMaskIntoConstraints = false
			glass.contentView = content
			NSLayoutConstraint.activate([
				content.leadingAnchor.constraint(equalTo: glass.leadingAnchor),
				content.trailingAnchor.constraint(equalTo: glass.trailingAnchor),
				content.topAnchor.constraint(equalTo: glass.topAnchor),
				content.bottomAnchor.constraint(equalTo: glass.bottomAnchor),
			])
			return glass
		}
		content.wantsLayer = true
		content.layer?.backgroundColor = NSColor.black.withAlphaComponent(interactive ? 0.72 : 0.73).cgColor
		content.layer?.cornerRadius = radius
		return content
	}

	required init(coder: NSCoder) { fatalError("Created programmatically") }

	private func localized(_ key: String) -> String { NSLocalizedString(key, comment: "3D visualizer") }

	@objc private func rateChanged() {
		let value = defaults.integer(forKey: "visualizerFrameRate")
		let rate = [15, 20, 30, 60].contains(value) ? value : 30
		if preferredFramesPerSecond != rate { preferredFramesPerSecond = rate }
	}

	private func loadScene() {
		let legacy = defaults.bool(forKey: "terrainLandscapeSelected") ? 1 : 0
		let saved = defaults.object(forKey: "terrainScene") as? Int ?? legacy
		renderer.scene = TerrainScene(rawValue: saved) ?? .mountains
		meterPanel.isHidden = renderer.scene != .highway
		progressTop.constant = meterPanel.isHidden ? 8 : 44
		renderer.mode = min(3, max(0, defaults.integer(forKey: prefix + "Camera")))
		renderer.style = min(3, max(0, defaults.integer(forKey: prefix + "Style")))
		renderer.disabled = defaults.integer(forKey: "terrainDisabledEffects")
		renderer.camera = TerrainCamera()
		renderer.reset()
	}

	/// Host only the transport's actual bounds so camera drags and the
	/// contextual menu still reach the Metal view everywhere else.
	func updateTransport(fullscreen: Bool, entry: PlaylistEntry?, status: CogStatus) {
		let previous = transport.status
		transport.status = status
		transport.entry = fullscreen ? entry : nil
		if !fullscreen {
			guard let hud else { return }
			positionTimer?.invalidate()
			positionTimer = nil
			if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
			mouseMonitor = nil
			hud.removeFromSuperview()
			self.hud = nil
			NSLayoutConstraint.deactivate(fullscreenPlacement)
			NSLayoutConstraint.activate(compactPlacement)
			reveal()
			return
		}
		transport.refreshTransport()
		if hud != nil {
			if previous != status { reveal() }
			return
		}
		NSLayoutConstraint.deactivate(compactPlacement)
		NSLayoutConstraint.activate(fullscreenPlacement)
		let controls = NSHostingView(rootView: VisualizerHUD(model: transport))
		controls.translatesAutoresizingMaskIntoConstraints = false
		addSubview(controls)
		let width = controls.widthAnchor.constraint(equalToConstant: 744)
		width.priority = .defaultHigh
		NSLayoutConstraint.activate([width, controls.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor),
		                             controls.centerXAnchor.constraint(equalTo: centerXAnchor),
		                             controls.bottomAnchor.constraint(equalTo: bottomAnchor)])
		hud = controls
		positionTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
			MainActor.assumeIsolated { self?.transport.refreshTransport() }
		}
		mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDown, .leftMouseDragged, .scrollWheel]) { [weak self] event in
			MainActor.assumeIsolated {
				if let self, let host = self.window, host === event.window { self.reveal() }
			}
			return event
		}
		reveal()
	}

	func sync(visible: Bool, status: CogStatus, url: URL?) {
		if track != url || status == .stopped { renderer.reset() }
		if visible && !self.visible { reveal() }
		self.visible = visible
		self.status = status
		track = url
		let needsTerrain = visible && renderer.scene.usesMap && url != nil
		WaveformController.shared.landscapeVisible = needsTerrain && renderer.scene == .landscape
		let map = renderer.map
		map.isVisible = needsTerrain
		map.url = needsTerrain ? url : nil
		map.visibilityChanged()
		renderer.playing = status == .playing
		isPaused = !visible || !renderer.playing
		if visible && isPaused { draw() }
	}

	private func choices(_ titles: [String], selected: Int, offset: Int) -> NSMenu {
		let menu = NSMenu()
		for (index, title) in titles.enumerated() {
			let item = menu.addItem(withTitle: localized(title), action: #selector(selectOption(_:)), keyEquivalent: "")
			item.target = self
			item.tag = offset + index
			item.state = index == selected ? .on : .off
		}
		return menu
	}

	private func options(_ section: Int) -> NSMenu {
		switch section {
		case 0: return choices(scenes, selected: renderer.scene.rawValue, offset: 0)
		case 1: return choices(TerrainLabels.modes, selected: renderer.mode, offset: 10)
		default:
			let menu = choices(TerrainLabels.styles, selected: renderer.style, offset: 20)
			if renderer.scene == .landscape {
				let submenu = choices(TerrainLabels.effects, selected: -1, offset: 30)
				for (index, item) in submenu.items.enumerated() {
					item.state = renderer.disabled & (1 << index) == 0 ? .on : .off
				}
				menu.addItem(withTitle: localized("Track Map effects"), action: nil, keyEquivalent: "").submenu = submenu
			}
			menu.addItem(.separator())
			let reset = menu.addItem(withTitle: localized("Reset Camera"), action: #selector(selectOption(_:)), keyEquivalent: "")
			reset.target = self
			reset.tag = 40
			return menu
		}
	}

	override func menu(for event: NSEvent) -> NSMenu? {
		let menu = options(2)
		menu.insertItem(.separator(), at: 0)
		for (index, title) in ["Scene", "Camera"].enumerated() {
			menu.insertItem(withTitle: localized(title), action: nil, keyEquivalent: "", at: index).submenu = options(index)
		}
		return menu
	}

	@objc private func openControl(_ button: NSButton) {
		if button.tag == 3 { fullScreen(); return }
		options(button.tag).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
		reveal()
	}

	@objc private func selectOption(_ item: NSMenuItem) {
		switch item.tag {
		case 0..<TerrainScene.allCases.count:
			defaults.set(item.tag, forKey: "terrainScene")
			loadScene()
		case 10...13:
			renderer.mode = item.tag - 10
			defaults.set(renderer.mode, forKey: prefix + "Camera")
		case 20...23:
			renderer.style = item.tag - 20
			defaults.set(renderer.style, forKey: prefix + "Style")
		case 30...38:
			renderer.disabled ^= 1 << (item.tag - 30)
			defaults.set(renderer.disabled, forKey: "terrainDisabledEffects")
		default: renderer.camera = TerrainCamera()
		}
		sync(visible: visible, status: status, url: track)
	}

	override func updateTrackingAreas() {
		super.updateTrackingAreas()
		if let tracking { removeTrackingArea(tracking) }
		let area = NSTrackingArea(rect: .zero, options: [.activeInActiveApp, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self)
		addTrackingArea(area)
		tracking = area
	}

	private func reveal() {
		NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(fade), object: nil)
		overlay.alphaValue = 1
		hud?.alphaValue = 1
		perform(#selector(fade), with: nil, afterDelay: hud == nil ? 2.5 : 3)
	}

	@objc private func fade() {
		if hud != nil && transport.status == .stopped { return }
		NSAnimationContext.runAnimationGroup { context in
			context.duration = hud == nil ? 0.25 : 0.6
			overlay.animator().alphaValue = 0
			hud?.animator().alphaValue = 0
		}
		if hud != nil, window?.isKeyWindow == true { NSCursor.setHiddenUntilMouseMoves(true) }
	}
	override func mouseEntered(with event: NSEvent) { reveal() }
	override func mouseMoved(with event: NSEvent) { reveal() }
	override var mouseDownCanMoveWindow: Bool { false }
	override func mouseDown(with event: NSEvent) { reveal() }

	override func mouseDragged(with event: NSEvent) {
		guard renderer.mode == 3 else { return }
		let dx = Float(event.deltaX), dy = Float(event.deltaY)
		if event.modifierFlags.contains(.shift) {
			renderer.camera.pan.x = min(9, max(-9, renderer.camera.pan.x - dx * 0.025))
			renderer.camera.pan.z = min(4, max(-18, renderer.camera.pan.z - dy * 0.025))
		} else {
			renderer.camera.yaw += dx * 0.009
			renderer.camera.pitch = min(1.5, max(0.16, renderer.camera.pitch + dy * 0.008))
		}
		if isPaused { draw() }
	}

	override func scrollWheel(with event: NSEvent) {
		guard renderer.mode == 3 else { super.scrollWheel(with: event); return }
		renderer.camera.distance = min(28, max(4, renderer.camera.distance - Float(event.scrollingDeltaY) * 0.09))
		if isPaused { draw() }
	}
}

/// The color key stays with the highway when the transport overlay fades.
/// A frequency band is labeled as such until the corresponding analysis arrives.
private final class HighwayMeters: NSView {
	private var levels = SIMD4<Float>.zero
	private var mask = -1
	private var labels = [NSAttributedString]()
	private let colors = TrackMap.Lane.Kind.allCases.map { NSColor(TrackMapDrawing.color($0)) }

	override func hitTest(_ point: NSPoint) -> NSView? { nil }

	func update(_ values: SIMD4<Float>, mapped: Int) {
		guard levels != values || mask != mapped else { return }
		levels = values
		if mask != mapped {
			mask = mapped
			labels = TrackMap.Lane.Kind.allCases.enumerated().map { index, kind in
				let title = mapped & (1 << index) == 0 ? NSLocalizedString(TerrainLabels.bands[index], comment: "Highway frequency band") : TrackMapDrawing.name(kind)
				return NSAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold),
				                                                       .foregroundColor: NSColor.white])
			}
		}
		needsDisplay = true
	}

	override func draw(_ dirtyRect: NSRect) {
		let column = bounds.width / 4
		for (index, label) in labels.enumerated() {
			let x = CGFloat(index) * column
			let width = max(0, column - 12)
			let size = label.size()
			if size.width <= column - 2 {
				label.draw(at: NSPoint(x: x + (column - size.width) / 2, y: 14))
			}
			let bar = NSRect(x: x + 6, y: 6, width: width, height: 5)
			colors[index].withAlphaComponent(0.25).setFill()
			NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
			var active = bar
			active.size.width *= CGFloat(min(1, max(0, levels[index])))
			colors[index].setFill()
			if active.width > 0 { NSBezierPath(roundedRect: active, xRadius: 2, yRadius: 2).fill() }
		}
	}
}
