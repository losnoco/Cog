import CogAudio
import CogPlaylist
import MediaPlayer
import MetalKit
import SwiftUI

/// Keep the Metal resources alive across rotation, folding and scene changes.
struct TerrainFullScreen: View {
	@EnvironmentObject private var player: Player
	@EnvironmentObject private var model: PlaylistModel
	@Environment(\.dismiss) private var dismiss
	@Environment(\.scenePhase) private var phase
	@Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
	@StateObject private var session = TerrainSession()
	@AppStorage("terrainScene") private var scene = TerrainScene.mountains
	@AppStorage("terrainDisabledEffects") private var disabled = 0
	@AppStorage("visualizerFrameRate") private var fps = 60
	@State private var camera = 0
	@State private var style = 0
	@State private var visible = true
	@State private var activity = 0
	@GestureState private var touching = false

	private var track: URL? { player.status == .stopped ? nil : model.currentEntry?.url }

	var body: some View {
		GeometryReader { geometry in
			let short = geometry.size.height < 480
			ZStack {
				Color.black.ignoresSafeArea()
				if let renderer = session.renderer {
					TerrainSurface(renderer: renderer, scene: scene, camera: camera, style: style,
					               disabled: disabled, fps: fps, playing: player.isPlaying && phase == .active)
						.ignoresSafeArea()
						.onTapGesture {
							visible = voiceOver || !visible
							activity += 1
						}
					VStack(spacing: 8) {
						header.opacity(visible ? 1 : 0).allowsHitTesting(visible).accessibilityHidden(!visible)
						TerrainProgress(map: renderer.map).frame(maxWidth: 300)
						Spacer(minLength: 0)
						if scene == .highway {
							HighwayLevels(meters: session.meters).frame(maxWidth: 440)
						}
						if visible { playback(short: short) }
					}
					.padding(.horizontal, 12)
					.padding(.vertical, short ? 4 : 10)
				} else {
					VStack {
						Text("3D rendering unavailable")
						Button("Close") { dismiss() }
					}
				}
			}
		}
		.tint(.white)
		.foregroundStyle(.white)
		.environment(\.colorScheme, .dark)
		.statusBarHidden()
		.persistentSystemOverlays(visible ? .automatic : .hidden)
		.animation(.easeInOut(duration: 0.25), value: visible)
		.simultaneousGesture(DragGesture(minimumDistance: 0).updating($touching) { _, held, _ in held = true })
		.onChange(of: touching) { activity += 1 }
		.onChange(of: player.isPlaying) { visible = true; activity += 1 }
		.onChange(of: voiceOver) { visible = true; activity += 1 }
		.task(id: activity) {
			guard visible, player.isPlaying, !touching, !voiceOver else { return }
			try? await Task.sleep(for: .seconds(4))
			if !Task.isCancelled { visible = false }
		}
		.onChange(of: scene, initial: true) {
			camera = min(3, max(0, UserDefaults.standard.integer(forKey: scene.preferencePrefix + "Camera")))
			style = min(3, max(0, UserDefaults.standard.integer(forKey: scene.preferencePrefix + "Style")))
			session.renderer?.camera = TerrainCamera()
			updateTrack()
		}
		.onChange(of: track) { updateTrack() }
		.onDisappear {
			player.waveform.landscapeVisible = false
			session.renderer?.map.isVisible = false
			session.renderer?.map.url = nil
		}
	}

	private func updateTrack() {
		guard let renderer = session.renderer else { return }
		renderer.reset()
		renderer.position = { [weak player] in player?.audioPlayer.amountPlayed() ?? 0 }
		renderer.duration = { [weak player] in player?.currentEntry?.length.doubleValue ?? 0 }
		renderer.waveform = { [weak player] in player?.waveform.landscapeWaveform(for: $0) }
		player.waveform.landscapeVisible = scene == .landscape && track != nil
		renderer.map.isVisible = scene.usesMap && track != nil
		renderer.map.url = scene.usesMap ? track : nil
		activity += 1
	}

	private func preference(_ key: String, _ value: Binding<Int>) -> Binding<Int> {
		Binding(get: { value.wrappedValue }, set: {
			value.wrappedValue = $0
			UserDefaults.standard.set($0, forKey: scene.preferencePrefix + key)
			activity += 1
		})
	}

	private var header: some View {
		HStack(spacing: 4) {
			Button("Close", systemImage: "xmark") { dismiss() }
				.labelStyle(.iconOnly).frame(width: 44, height: 44)
			Spacer(minLength: 0)
			Menu {
				Picker("Scene", selection: $scene) {
					ForEach(TerrainScene.allCases, id: \.self) { item in
						Text(LocalizedStringKey(item.title)).tag(item)
					}
				}
			} label: {
				HStack(spacing: 6) {
					Text(LocalizedStringKey(scene.title)).font(.headline).lineLimit(1).minimumScaleFactor(0.7)
					Image(systemName: "chevron.down").font(.caption.bold())
				}.frame(minHeight: 44)
			}
			Spacer(minLength: 0)
			Menu {
				Picker("Camera", selection: preference("Camera", $camera)) {
					ForEach(TerrainLabels.modes.indices, id: \.self) { Text(LocalizedStringKey(TerrainLabels.modes[$0])).tag($0) }
				}
				Picker("Visualizer Style", selection: preference("Style", $style)) {
					ForEach(TerrainLabels.styles.indices, id: \.self) { Text(LocalizedStringKey(TerrainLabels.styles[$0])).tag($0) }
				}
				if scene == .landscape && TrackAnalysisSettings.isAvailable {
					Menu("Track Map effects") {
						ForEach(TerrainEffect.allCases, id: \.self) { effect in
							Toggle(LocalizedStringKey(TerrainLabels.effects[effect.rawValue]), isOn: Binding(
								get: { disabled & effect.bit == 0 },
								set: { disabled = $0 ? disabled & ~effect.bit : disabled | effect.bit }
							))
							.menuActionDismissBehavior(.disabled)
						}
					}
				}
				Button("Reset Camera") { session.renderer?.camera = TerrainCamera(); activity += 1 }
			} label: {
				Label("Settings", systemImage: "slider.horizontal.3").labelStyle(.iconOnly).frame(width: 44, height: 44)
			}
		}
		.padding(.horizontal, 4)
		.frame(maxWidth: 470)
		.visualizerPanel(radius: 24, fallback: Material.ultraThinMaterial)
	}

	private func playback(short: Bool) -> some View {
		let layout = short ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 6))
		return layout {
			if let entry = model.currentEntry {
				VStack(spacing: 4) {
					Text([entry.title, entry.artist].compactMap { $0 }.joined(separator: " — "))
						.font(.subheadline.weight(.semibold)).lineLimit(1)
					ProgressBar(clock: player.clock, waveform: player.waveform, entry: entry, tint: .white)
						.disabled(!entry.seekable)
				}
			}
			VStack(spacing: 2) {
				PlaybackButtons(compact: true)
				SystemVolume().frame(maxWidth: 260).frame(height: 32)
			}
			.frame(maxWidth: short ? 260 : .infinity)
		}
		.padding(.horizontal, 16)
		.padding(.vertical, 10)
		.frame(maxWidth: short ? 760 : 480)
		.visualizerPanel(radius: 26, fallback: Material.ultraThinMaterial)
	}
}

private struct SystemVolume: UIViewRepresentable {
	func makeUIView(context: Context) -> MPVolumeView { MPVolumeView() }
	func updateUIView(_ view: MPVolumeView, context: Context) {}
}

@MainActor private final class TerrainSession: ObservableObject {
	let renderer = MTLCreateSystemDefaultDevice().flatMap(TerrainRenderer.init(device:))
	let meters = MeterValues()

	init() {
		renderer?.highwayMeters = { [weak self] levels, mask in
			guard self?.renderer?.scene == .highway, let meters = self?.meters, CACurrentMediaTime() - meters.lastUpdate >= 1.0 / 30 else { return }
			meters.lastUpdate = CACurrentMediaTime()
			meters.reading = (levels, mask)
		}
	}
}

@MainActor private final class MeterValues: ObservableObject {
	var lastUpdate = 0.0
	@Published var reading = (SIMD4<Float>.zero, 0)
}

private struct HighwayLevels: View {
	@ObservedObject var meters: MeterValues

	var body: some View {
		HStack {
			ForEach(Array(TrackMap.Lane.Kind.allCases.enumerated()), id: \.offset) { index, kind in
				VStack(spacing: 4) {
					if meters.reading.1 & (1 << index) == 0 {
						Text(LocalizedStringKey(TerrainLabels.bands[index]))
					} else {
						Text(TrackMapDrawing.name(kind))
					}
					ProgressView(value: Double(min(1, max(0, meters.reading.0[index]))))
						.tint(TrackMapDrawing.color(kind))
				}
				.frame(maxWidth: .infinity)
			}
		}
		.font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
		.padding(10)
		.visualizerPanel(radius: 16, fallback: Material.ultraThinMaterial)
		.allowsHitTesting(false)
	}
}

private struct TerrainSurface: UIViewRepresentable {
	let renderer: TerrainRenderer
	let scene: TerrainScene
	let camera: Int
	let style: Int
	let disabled: Int
	let fps: Int
	let playing: Bool

	func makeUIView(context: Context) -> TouchSurface {
		let view = TouchSurface(frame: .zero, device: renderer.device)
		view.isPaused = true
		view.depthStencilPixelFormat = .depth32Float
		view.delegate = renderer
		view.isMultipleTouchEnabled = true
		view.addGestureRecognizer(view.pan)
		view.addGestureRecognizer(view.pinch)
		return view
	}

	func updateUIView(_ view: TouchSurface, context: Context) {
		renderer.scene = scene
		renderer.mode = camera
		renderer.style = style
		renderer.disabled = disabled
		renderer.playing = playing
		view.pan.isEnabled = camera == 3
		view.pinch.isEnabled = camera == 3
		view.preferredFramesPerSecond = max(1, fps)
		view.isPaused = !playing
		view.enableSetNeedsDisplay = !playing
		if !playing { view.setNeedsDisplay() }
	}

	static func dismantleUIView(_ view: TouchSurface, coordinator: ()) {
		view.isPaused = true
		view.delegate = nil
	}
}

private final class TouchSurface: MTKView {
	lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(moveCamera))
	lazy var pinch = UIPinchGestureRecognizer(target: self, action: #selector(zoomCamera))

	@objc func moveCamera(_ gesture: UIPanGestureRecognizer) {
		guard let renderer = delegate as? TerrainRenderer else { return }
		let delta = gesture.translation(in: self)
		gesture.setTranslation(.zero, in: self)
		if gesture.numberOfTouches > 1 {
			renderer.camera.pan.x = min(9, max(-9, renderer.camera.pan.x - Float(delta.x) * 0.025))
			renderer.camera.pan.z = min(4, max(-18, renderer.camera.pan.z - Float(delta.y) * 0.025))
		} else {
			renderer.camera.yaw += Float(delta.x) * 0.009
			renderer.camera.pitch = min(1.5, max(0.16, renderer.camera.pitch + Float(delta.y) * 0.008))
		}
		if isPaused { setNeedsDisplay() }
	}

	@objc func zoomCamera(_ gesture: UIPinchGestureRecognizer) {
		guard let renderer = delegate as? TerrainRenderer else { return }
		renderer.camera.distance = min(28, max(4, renderer.camera.distance / Float(gesture.scale)))
		gesture.scale = 1
		if isPaused { setNeedsDisplay() }
	}
}
