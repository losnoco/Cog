// Geometry inputs shared by the 3D scenes and their headless checks.
import Foundation
import simd
import Metal

// Stable IDs are stored in preferences and also select the Metal pass.
enum TerrainScene: Int, CaseIterable {
	case mountains, landscape, tunnel, city, nebula, highway, galaxy

	var title: String {
		switch self {
		case .mountains: return "Spectrum Mountains"
		case .landscape: return "Track Landscape"
		case .tunnel: return "Wave Tunnel"
		case .city: return "Spectral City"
		case .nebula: return "Audio Nebula"
		case .highway: return "Instrument Highway"
		case .galaxy: return "Musical Galaxy"
		}
	}

	var usesMap: Bool { self == .landscape || self == .highway || self == .galaxy }

	var preferencePrefix: String {
		switch self {
		case .mountains: return "terrainSpectrum"
		case .landscape: return "terrainLandscape"
		default: return "terrainScene\(rawValue)"
		}
	}
}

enum TerrainEffect: Int, CaseIterable {
	case sections, beats, bars, vocals, drums, bass, other, loudness, keys
	var bit: Int { 1 << rawValue }
}

struct TerrainQuality {
	private(set) var level = 2
	private var pressure = 0
	private var recovery = 0

	mutating func observe(seconds: Double, fps: Int) {
		guard seconds > 0 else { return }
		let load = seconds * Double(fps)
		pressure = load > 0.91 ? pressure + 1 : max(0, pressure - 1)
		recovery = load < 0.58 ? recovery + 1 : 0
		if pressure >= 6 {
			level = max(0, level - 1)
			pressure = 0
		} else if recovery >= fps * 3 {
			level = min(2, level + 1)
			recovery = 0
		}
	}
}

struct TerrainHistory {
	// The Metal grid reads a circular buffer of 128 logarithmic bands per row.
	var samples = [Float](repeating: 0, count: 128 * 128)
	var head = 0
	var fraction = 0.0
	var row = [Float](repeating: 0, count: 128)

	/// Match the four fallback labels, in lane order. A transient leaves
	/// a trail even when a stream has no whole-track instrument analysis.
	static let highwayBands = [60..<92, 92..<128, 0..<32, 32..<60]

	private var peaks = [SIMD4<Float>](repeating: .zero, count: 128)

	func highwayLevel(channel: Int, age: Double) -> Float {
		let offset = min(126.99, max(0, age * 30 - fraction))
		let recent = (head + 128 - Int(offset)) % 128
		let older = (recent + 127) % 128
		let a = peaks[recent][channel]
		return a + (peaks[older][channel] - a) * Float(offset - floor(offset))
	}

	mutating func append(fft: [Float], rate: Double, pcm: [Float], landscape: Bool, elapsed: Double, highway: Bool = false) {
		fraction += min(0.25, elapsed) * 30
		let steps = Int(fraction)
		fraction -= Double(steps)
		guard steps > 0 else { return }
		let bin = rate / 4096
		let ratio = pow(min(20000, rate / 2) / 30, 1.0 / 128)
		var edge = 30 / bin
		for x in 0..<128 {
			if landscape {
				let start = x * 32
				row[x] = sqrt(min(1, pcm[start..<(start + 32)].reduce(Float.zero) { max($0, abs($1)) }))
			} else {
				let low = max(1, min(2047, Int(edge)))
				edge *= ratio
				let high = max(low + 1, min(2048, Int(edge)))
				let db = fft[low..<high].max() ?? -90
				row[x] = min(1, max(0, (db + 78) / 78))
			}
		}
		let prior = head * 128
		for i in 1...steps {
			head = (head + 1) % 128
			for x in 0..<128 {
				let old = samples[prior + x]
				samples[head * 128 + x] = old + (row[x] - old) * Float(i) / Float(steps)
			}
			if highway {
				for (channel, band) in Self.highwayBands.enumerated() {
					let start = head * 128 + band.lowerBound
					let peak = samples[start..<(start + band.count)].max() ?? 0
					// Leave dark gaps between notes by suppressing the quiet floor.
					peaks[head][channel] = min(1, max(0, (peak - 0.22) * 1.55))
				}
			}
		}
	}
}

struct TerrainCamera {
	var yaw: Float = 0
	var pitch: Float = 0.34
	var distance: Float = 11
	var pan = SIMD3<Float>.zero

	func matrix(mode: Int, time: Float, aspect: Float, scene: TerrainScene) -> simd_float4x4 {
		var angle: Float = 0, tilt: Float = 0.36, radius: Float = 11
		var target = SIMD3<Float>(0, 0.85, -5)
		switch mode {
		case 1:
			angle = sin(time * 0.24) * 0.18
			radius = 7 + cos(time * 0.32)
			tilt = 0.32 + 0.065 * sin(time * 0.4)
			target.x = 1.7 * sin(time * 0.16)
		case 2:
			angle = time * 0.105
			tilt = 0.57 + 0.29 * cos(time * 0.19)
			radius = 10 + sin(time * 0.22) * 2
			target.z = -8
		case 3:
			angle = yaw
			tilt = pitch
			radius = distance
			target += pan
		default: break
		}
		if scene == .tunnel && mode != 3 {
			// Look down the bore. Keep the moving eye inside the walls.
			angle = mode == 0 ? 0 : 0.1 * sin(time * 0.4)
			tilt = mode == 2 ? 0.12 * cos(time * 0.3) : 0
			target = SIMD3(0, 0.85, -5)
			radius = mode == 1 ? 7 + 3 * sin(time * 0.5) : 10
		}
		if scene == .highway && mode != 3 {
			// Keep the playhead and all four lanes in view on the approach.
			target.z = -3
			target.y = 0.45
			radius += 3.5
			tilt = max(0.46, tilt)
			if mode == 2 { angle = 0.55 * sin(time * 0.17) }
		}
		if scene == .city {
			target.y = 2.4
			radius += mode == 1 ? 6 : 4
			if mode != 3 { tilt = max(tilt, 0.39) }
		}
		if scene == .nebula || scene == .galaxy {
			target.z = -5 + (mode == 3 ? pan.z : 0)
			if mode == 0 { radius = 13 }
		}
		if scene == .tunnel && mode == 3 { tilt -= 0.34 }
		let back = SIMD3<Float>(sin(angle) * cos(tilt), sin(tilt), cos(angle) * cos(tilt))
		var eye = target + radius * back
		if scene == .tunnel && mode == 3 {
			// Look around from inside. Zoom moves along the tunnel axis.
			eye = SIMD3(pan.x * 0.13, 0.85, 12 - distance + pan.z)
		}
		let right = SIMD3<Float>(cos(angle), 0, -sin(angle))
		let up = simd_cross(back, right)
		let view = simd_float4x4(rows: [SIMD4(right, -dot(right, eye)), SIMD4(up, -dot(up, eye)),
		                               SIMD4(back, -dot(back, eye)), SIMD4(0, 0, 0, 1)])
		// Preserve horizontal framing on narrow phone displays.
		let scale: Float = 1.85 * min(1, aspect)
		let projection = simd_float4x4(rows: [SIMD4(scale / aspect, 0, 0, 0), SIMD4(0, scale, 0, 0),
		                                     SIMD4(0, 0, -1.001, -0.08), SIMD4(0, 0, -1, 0)])
		return projection * view
	}
}

struct TerrainUniforms {
	/// Follow playback time, so a seek into a fade and a pause both show
	/// the same color as uninterrupted playback at that position.
	static func sectionBlend(time: Double, start: Double, end: Double, beats: [Double]) -> Float {
		var duration = 0.5 // No rhythm analysis.
		if beats.count >= 2 {
			// Find the beat containing the boundary. On a downbeat, use
			// the incoming tempo. Outside the grid, use its nearest interval.
			var low = 0
			var high = beats.count
			while low < high {
				let mid = (low + high) / 2
				if beats[mid] <= start { low = mid + 1 } else { high = mid }
			}
			let i = min(max(0, low - 1), beats.count - 2)
			let interval = beats[i + 1] - beats[i]
			if interval.isFinite && interval > 0 {
				duration = interval
				// An off-beat section reaches the same phase of the next beat.
				if start > beats[i], i + 2 < beats.count {
					let next = beats[i + 2] - beats[i + 1]
					if next.isFinite && next > 0 {
						duration += (next - interval) * ((start - beats[i]) / interval)
					}
				}
			}
		}
		let t = Float(min(1, max(0, (time - start) / min(duration, end - start))))
		return t * t * (3 - 2 * t)
	}

	var transform = matrix_identity_float4x4
	var scene = SIMD4<Float>.zero // scene ID, style, time, quality
	var grid = SIMD4<Float>.zero // history head, scroll, subdivisions, waveform blend
	var track = SIMD4<Float>.zero // fraction, waveform span, loudness, key
	var light = SIMD4<Float>.zero // section color and beat
	var instruments = SIMD4<Float>.zero
	var bars = SIMD4<Float>(repeating: -100)
	var display = SIMD4<Float>(16.0 / 9, 0, 0, 0)
}

/// No dependency on a window or playback. The same passes render offscreen in tests.
final class TerrainPipeline {
	let sky, ground, city, particles: MTLRenderPipelineState
	let depth: MTLDepthStencilState
	let meshes: [(size: Int, indices: MTLBuffer)]

	init(device: MTLDevice, library: MTLLibrary) throws {
		func pipeline(_ vertex: String, _ fragment: String) throws -> MTLRenderPipelineState {
			let descriptor = MTLRenderPipelineDescriptor()
			descriptor.vertexFunction = library.makeFunction(name: "cogTerrain::" + vertex)
			descriptor.fragmentFunction = library.makeFunction(name: "cogTerrain::" + fragment)
			descriptor.depthAttachmentPixelFormat = .depth32Float
			let color = descriptor.colorAttachments[0]!
			color.pixelFormat = .bgra8Unorm
			color.isBlendingEnabled = true
			color.sourceRGBBlendFactor = .sourceAlpha
			color.destinationRGBBlendFactor = vertex == "star" ? .one : .oneMinusSourceAlpha
			return try device.makeRenderPipelineState(descriptor: descriptor)
		}
		sky = try pipeline("sky", "atmosphere")
		ground = try pipeline("surface", "ground")
		city = try pipeline("building", "facade")
		particles = try pipeline("star", "glow")
		let descriptor = MTLDepthStencilDescriptor()
		descriptor.depthCompareFunction = .less
		descriptor.isDepthWriteEnabled = true
		guard let state = device.makeDepthStencilState(descriptor: descriptor) else { throw CocoaError(.coderInvalidValue) }
		depth = state
		meshes = try [64, 128, 192].map { n in
			var indices = [UInt16]()
			for y in 0..<n {
				for x in 0..<n {
					let a = UInt16(y * (n + 1) + x), b = a + UInt16(n + 1)
					indices += [a, b, a + 1, a + 1, b, b + 1]
				}
			}
			guard let buffer = device.makeBuffer(bytes: indices, length: indices.count * 2) else { throw CocoaError(.coderInvalidValue) }
			return (n, buffer)
		}
	}

	func encode(_ encoder: MTLRenderCommandEncoder, frame: TerrainUniforms, data: MTLBuffer) {
		var uniforms = frame
		let mesh = meshes[Int(frame.scene.w)]
		uniforms.grid.z = Float(mesh.size)
		let size = MemoryLayout<TerrainUniforms>.stride
		encoder.setVertexBytes(&uniforms, length: size, index: 0)
		encoder.setFragmentBytes(&uniforms, length: size, index: 0)
		encoder.setRenderPipelineState(sky)
		encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
		encoder.setVertexBuffer(data, offset: 0, index: 1)
		encoder.setVertexBuffer(data, offset: 128 * 128 * 4, index: 2)
		let scene = TerrainScene(rawValue: Int(frame.scene.x))
		if scene == .nebula || scene == .galaxy {
			encoder.setRenderPipelineState(particles)
			let count = [6144, 12288, 24576][Int(frame.scene.w)]
			encoder.drawPrimitives(type: .point, vertexStart: 0, vertexCount: count)
			return
		}
		encoder.setDepthStencilState(depth)
		if scene == .city {
			encoder.setRenderPipelineState(city)
			encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: 32 * 32 + 1)
			return
		}
		encoder.setRenderPipelineState(ground)
		encoder.drawIndexedPrimitives(type: .triangle, indexCount: mesh.size * mesh.size * 6,
		                              indexType: .uint16, indexBuffer: mesh.indices, indexBufferOffset: 0)
	}
}
