import CogAudio
import MetalKit

extension TerrainUniforms {
	mutating func apply(_ map: TrackMap, time: Double, disabled: Int) {
		func enabled(_ effect: TerrainEffect) -> Bool { disabled & effect.bit == 0 }
		if enabled(.sections), let index = map.sections.lastIndex(where: { $0.start <= time && time < $0.end }) {
			func color(_ index: Int) -> SIMD4<Float> {
				let rgb = TrackMap.sectionRGB[index % TrackMap.sectionRGB.count]
				return SIMD4(Float(rgb.red), Float(rgb.green), Float(rgb.blue), 0)
			}
			light = color(index)
			if index > 0 {
				let section = map.sections[index]
				let blend = Self.sectionBlend(time: time, start: section.start, end: section.end, beats: map.beats)
				light = color(index - 1) * (1 - blend) + light * blend
			}
		}
		if enabled(.beats), let beat = map.beats.last(where: { $0 <= time }) {
			light.w = Float(exp(-8 * (time - beat)))
		}
		if enabled(.bars), let start = map.bars.firstIndex(where: { $0 >= time - 1 }) {
			for (i, bar) in map.bars[start...].prefix(4).enumerated() {
				bars[i] = Float((bar - time) * 2)
			}
		}
		for lane in map.lanes {
			let effect: TerrainEffect
			switch lane.kind {
			case .vocals: effect = .vocals
			case .drums: effect = .drums
			case .bass: effect = .bass
			case .other: effect = .other
			}
			let index = Int(time * lane.rate)
			if enabled(effect), lane.activity.indices.contains(index) {
				instruments[effect.rawValue - TerrainEffect.vocals.rawValue] = lane.activity[index]
			}
		}
		if enabled(.loudness), let i = map.loudnessTimes.lastIndex(where: { $0 <= Float(time) }),
		   map.loudness.indices.contains(i), map.loudness[i].isFinite {
			track.z = min(1, max(-1, (map.loudness[i] + 20) / 16))
		}
		if enabled(.keys), let i = map.keyChanges.lastIndex(where: { $0.time <= time }) {
			let blend = Float(min(1, time - map.keyChanges[i].time))
			track.w = sin(Float(i) * 2) * (1 - blend) + sin(Float(i + 1) * 2) * blend
		}
	}
}

private final class TerrainAudio {
	let source = VisualizationController.shared()
	var pcm = [Float](repeating: 0, count: 4096)
	var fft = [Float](repeating: -128, count: 2048)
	var state: UnsafeMutableRawPointer?
	var posted: UInt64 = 0
	var latency = 0.0
	deinit { source.freeFFTState(&state) }

	func read(_ elapsed: Double, scene: TerrainScene, into history: inout TerrainHistory) {
		let landscape = scene == .landscape
		let count = source.samplesPosted()
		guard count > 0 else { return }
		latency = count == posted ? max(-0.25, latency - elapsed) : 0
		posted = count
		if landscape {
			let n = Int(source.copyHeardPCM(&pcm, count: 4096, latencyOffset: latency))
			guard n > 0 else { return }
			for i in n..<4096 { pcm[i] = 0 }
		} else {
			source.copyVisPCM(&pcm, visFFT: &fft, visFFTState: &state, latencyOffset: latency)
		}
		history.append(fft: fft, rate: source.readSampleRate(), pcm: pcm, landscape: landscape, elapsed: elapsed, highway: scene == .highway)
	}
}

@MainActor final class TerrainRenderer: NSObject, MTKViewDelegate {
	private let pipeline: TerrainPipeline
	private let queue: MTLCommandQueue
	var device: MTLDevice { queue.device }
	private let buffers: [MTLBuffer]
	private let slots = DispatchSemaphore(value: 3)
	private var next = 0
	private var quality = TerrainQuality()
	private let audio = TerrainAudio()
	private var history = TerrainHistory()
	private var lastFrame: Double?
	private var lastPosition: Double?
	private var elapsed = 0.0
	private var blend: Float = 0
	private var wave = [Float](repeating: 0, count: 2048)
	var highwayMeters: ((SIMD4<Float>, Int) -> Void)?
	var camera = TerrainCamera()
	var scene = TerrainScene.mountains
	var style = 0
	var mode = 0
	var disabled = 0
	var playing = false {
		didSet { if oldValue != playing { lastFrame = nil } }
	}
	var waveform: (URL?) -> Waveform? = { _ in nil }
	var position: () -> Double = { 0 }
	var duration: () -> Double = { 0 }
	let map = TrackMapModel()

	init?(device: MTLDevice) {
		guard let library = device.makeDefaultLibrary(), let queue = device.makeCommandQueue(),
		      let pipeline = try? TerrainPipeline(device: device, library: library) else { return nil }
		self.pipeline = pipeline
		self.queue = queue
		buffers = (0..<3).compactMap { _ in device.makeBuffer(length: (128 * 128 + 2048) * 4, options: .storageModeShared) }
		guard buffers.count == 3 else { return nil }
		super.init()
	}

	func reset() {
		history = TerrainHistory()
		lastFrame = nil
		lastPosition = nil
		blend = 0
		elapsed = 0
		audio.pcm = [Float](repeating: 0, count: 4096)
	}

	func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

	private func update() -> TerrainUniforms {
		let now = CACurrentMediaTime()
		let dt = playing ? min(0.25, now - (lastFrame ?? (now - 1.0 / 30))) : 0
		let current = position()
		let time = current.isFinite ? max(0, current) : 0
		if let lastPosition, abs(time - lastPosition) > max(0.45, dt * 4) {
			history = TerrainHistory()
		}
		lastPosition = time
		lastFrame = now
		elapsed += dt
		var frame = TerrainUniforms()
		if scene == .landscape {
			let length = duration()
			if length > 0, length.isFinite, let waveform = waveform(map.url) {
				if blend == 0 {
					for i in wave.indices {
						let peak = max(abs(waveform.minimum[i]), abs(waveform.maximum[i]))
						wave[i] = sqrt(min(1, 0.55 * peak + 0.45 * waveform.rms[i]))
					}
				}
				blend = playing ? min(1, blend + Float(dt) * 1.6) : 1
				frame.track.x = Float(time / length)
				frame.track.y = Float(0.5 / length)
			} else {
				blend = 0
			}
		}
		if playing && blend < 1 { audio.read(dt, scene: scene, into: &history) }
		if scene == .tunnel || scene == .nebula {
			// The same latency-corrected read supplies the signed waveform and FFT.
			for i in wave.indices { wave[i] = audio.pcm[i * 2] }
		}
		var analysis: TrackMap?
		if scene.usesMap, case .found(let result) = map.phase {
			analysis = result
			frame.apply(result, time: time, disabled: scene == .landscape ? disabled : 0)
		}
		if scene == .highway || scene == .galaxy {
			updateInstruments(analysis, time: time, frame: &frame)
		}
		frame.scene = SIMD4(Float(scene.rawValue), Float(style), Float(elapsed), Float(quality.level))
		frame.grid = SIMD4(Float(history.head), Float(history.fraction), 0, blend)
		return frame
	}

	/// The playhead is row 64. Analyzed lanes approach it from the horizon.
	/// Live lanes send recent audio back toward the horizon instead.
	private func updateInstruments(_ analysis: TrackMap?, time: Double, frame: inout TerrainUniforms) {
		var mapped = 0
		for (channel, kind) in TrackMap.Lane.Kind.allCases.enumerated() {
			let lane = analysis?.lanes.first { $0.kind == kind && !$0.activity.isEmpty }
			if scene == .galaxy {
				if lane == nil { frame.instruments[channel] = history.row[TerrainHistory.highwayBands[channel]].max() ?? 0 }
				continue
			}
			if let lane {
				mapped |= 1 << channel
				for i in 0..<256 {
					let sample = (time + Double(i - 64) / 32) * lane.rate
					let index = Int(floor(sample))
					var level: Float = 0
					if lane.activity.indices.contains(index) {
						let a = lane.activity[index]
						let b = lane.activity[min(index + 1, lane.activity.count - 1)]
						level = a + (b - a) * Float(sample - floor(sample))
					}
					wave[channel * 256 + i] = level
				}
			} else {
				for i in 0..<256 {
					wave[channel * 256 + i] = history.highwayLevel(channel: channel, age: Double(abs(i - 64)) / 48)
				}
			}
			frame.instruments[channel] = wave[channel * 256 + 64]
		}
		guard scene == .highway else { return }
		highwayMeters?(frame.instruments, mapped)
		for i in 1024..<1280 { wave[i] = 0 }
		if let beats = analysis?.beats, let start = beats.firstIndex(where: { $0 >= time - 2 }) {
			for beat in beats[start...] {
				let sample = (beat - time) * 32 + 64
				if sample >= 256 { break }
				let index = Int(sample)
				wave[1024 + index] = 1 - Float(sample - Double(index))
				if index < 255 { wave[1025 + index] = Float(sample - Double(index)) }
			}
		}
	}

	func draw(in view: MTKView) {
		guard view.bounds.width > 0, view.bounds.height > 0, slots.wait(timeout: .now()) == .success else { return }
		guard let command = queue.makeCommandBuffer(), let pass = view.currentRenderPassDescriptor,
		      let drawable = view.currentDrawable, let encoder = command.makeRenderCommandEncoder(descriptor: pass) else {
			slots.signal()
			return
		}
		var frame = update()
		frame.display.x = Float(view.bounds.width / view.bounds.height)
		frame.transform = camera.matrix(mode: mode, time: frame.scene.z, aspect: frame.display.x, scene: scene)
		let data = buffers[next]
		next = (next + 1) % buffers.count
		history.samples.withUnsafeBytes { data.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
		wave.withUnsafeBytes { data.contents().advanced(by: 128 * 128 * 4).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
		pipeline.encode(encoder, frame: frame, data: data)
		encoder.endEncoding()
		let fps = view.preferredFramesPerSecond
		command.addCompletedHandler { [weak self, slots] buffer in
			slots.signal()
			let seconds = buffer.gpuEndTime - buffer.gpuStartTime
			DispatchQueue.main.async { self?.quality.observe(seconds: seconds, fps: fps) }
		}
		command.present(drawable)
		command.commit()
	}
}
