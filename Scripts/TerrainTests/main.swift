// Run with Scripts/test-terrain.sh after a macOS build. No application or window.
import Foundation
import Metal
import CoreGraphics
import ImageIO

// A tempo change from 120 to 80 BPM at the new section. Check out of
// order to cover seeking and a repeated timestamp while paused.
let grid = [0.0, 0.5, 1, 1.75, 2.5]
func fade(_ time: Double, start: Double = 1, end: Double = 5, beats: [Double] = grid) -> Float {
	TerrainUniforms.sectionBlend(time: time, start: start, end: end, beats: beats)
}
precondition(fade(1) == 0 && fade(1.75) == 1 && fade(1.375) == 0.5)
precondition(fade(1.1875) == 0.15625 && fade(1.375) == 0.5)
precondition(fade(1.0625, start: 0.75) == 0.5)
precondition(fade(1.25, beats: []) == 0.5 && fade(1.25, beats: [1]) == 0.5)
precondition(fade(3.375, start: 3) == 0.5 && fade(1.125, end: 1.25) == 0.5)

for rate in [15, 20, 30, 60] {
	var quality = TerrainQuality()
	for _ in 0..<12 { quality.observe(seconds: 1.2 / Double(rate), fps: rate) }
	precondition(quality.level == 0)
	for _ in 0..<(rate * 6) { quality.observe(seconds: 0.3 / Double(rate), fps: rate) }
	precondition(quality.level == 2)
	var history = TerrainHistory()
	let silence = [Float](repeating: 0, count: 4096)
	var fft = [Float](repeating: -128, count: 2048)
	history.append(fft: fft, rate: 48000, pcm: silence, landscape: false, elapsed: 0.1)
	precondition(history.samples.allSatisfy { $0 == 0 })
	fft[85] = -6 // 996 Hz
	for _ in 0..<rate {
		history.append(fft: fft, rate: 48000, pcm: silence, landscape: false, elapsed: 1 / Double(rate), highway: true)
	}
	precondition(history.highwayLevel(channel: 0, age: 0) > 0.9)
	precondition(history.highwayLevel(channel: 1, age: 0) == 0)
	precondition(history.highwayLevel(channel: 0, age: 1.05) == 0)
	precondition(history.head == 33 && history.row[68...70].max()! > 0.9)
}

if CommandLine.arguments.contains("--math-only") {
	print("Terrain timing and history passed")
	exit(0)
}

let device = MTLCreateSystemDefaultDevice()!
let queue = device.makeCommandQueue()!
let library = try device.makeLibrary(URL: URL(fileURLWithPath: CommandLine.arguments[1]))
let pipeline = try TerrainPipeline(device: device, library: library)
let portrait = CommandLine.arguments.contains("--portrait")
let w = portrait ? 600 : 1280, h = portrait ? 1300 : 720
let thumbWidth = w / 4, thumbHeight = h / 4
let sampleY = h / 2 - 50
func target(_ format: MTLPixelFormat) -> MTLTexture {
	let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
	desc.usage = .renderTarget
	desc.storageMode = format == .depth32Float ? .private : .shared
	return device.makeTexture(descriptor: desc)!
}
let color = target(.bgra8Unorm)
let pass = MTLRenderPassDescriptor()
pass.colorAttachments[0].texture = color
pass.colorAttachments[0].loadAction = .clear
pass.colorAttachments[0].storeAction = .store
pass.depthAttachment.texture = target(.depth32Float)
pass.depthAttachment.loadAction = .clear
pass.depthAttachment.clearDepth = 1
var values = [Float]()
for i in 0..<(128 * 128) {
	let x = Float(i % 128), y = Float(i / 128)
	let peak = sin(x * 0.13 + y * 0.04) * cos(y * 0.06)
	values.append(0.38 + peak * 0.3 + 0.12 * sin(x * 1.32))
}
for i in 0..<2048 { values.append(0.5 + 0.36 * sin(Float(i) * 0.055)) }
for i in 0..<256 { values[128 * 128 + 1024 + i] = i % 16 == 0 ? 1 : 0 }
let buffer = device.makeBuffer(bytes: values, length: values.count * 4)!
// A single lane at the playhead must visibly change the road even
// with the clock, beat grid, and camera held fixed.
func highwayFrame(_ lane: Int) throws -> [UInt8] {
	var frame = TerrainUniforms()
	frame.scene = SIMD4(Float(TerrainScene.highway.rawValue), 0, 8, 2)
	frame.display.x = Float(w) / Float(h)
	frame.transform = TerrainCamera().matrix(mode: 0, time: 8, aspect: Float(w) / Float(h), scene: .highway)
	var data = [Float](repeating: 0, count: values.count)
	if lane >= 0 {
		for row in 0..<256 {
			let seconds = Float(row - 64) / 32
			data[128 * 128 + lane * 256 + row] = exp(-seconds * seconds * 6)
		}
	}
	let input = device.makeBuffer(bytes: data, length: data.count * 4)!
	let command = queue.makeCommandBuffer()!
	let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
	pipeline.encode(encoder, frame: frame, data: input)
	encoder.endEncoding()
	command.commit()
	command.waitUntilCompleted()
	if let error = command.error { throw error }
	var pixels = [UInt8](repeating: 0, count: w * h * 4)
	color.getBytes(&pixels, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
	return pixels
}
let idle = try highwayFrame(-1)
for lane in 0..<4 {
	let playing = try highwayFrame(lane)
	var changed = 0
	for i in stride(from: 0, to: playing.count, by: 4) {
		if (0..<3).contains(where: { abs(Int(playing[i + $0]) - Int(idle[i + $0])) >= 96 }) { changed += 1 }
	}
	// At least 1% of this fixed view should change by 96/255 or
	// more in one color channel during the reference pulse.
	precondition(changed > w * h / 100, "Highway lane \(lane) is hard to distinguish")
}

let combinations = TerrainScene.allCases.count * 16
let silent = device.makeBuffer(length: values.count * 4, options: .storageModeShared)!
precondition(Set(TerrainScene.allCases.map(\.preferencePrefix)).count == TerrainScene.allCases.count)
let sheet = CGContext(data: nil, width: w, height: combinations / 4 * thumbHeight, bitsPerComponent: 8, bytesPerRow: 0,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
var times = [Double]()
var fingerprints = Set<Data>()
for i in 0..<combinations {
	try autoreleasepool {
		var frame = TerrainUniforms()
		frame.scene = SIMD4(Float(i / 16), Float(i / 4 % 4), 8, 2)
		frame.grid = SIMD4(110, 0.4, 0, i / 16 == 1 ? 1 : 0)
		frame.track = SIMD4(0.4, 0.0025, 0.3, 0.1)
		let scene = TerrainScene(rawValue: i / 16)!
		if scene.usesMap {
			frame.instruments = SIMD4(0.8, 0.4, 0.3, 0.7)
			frame.bars = SIMD4(1, 5, 9, 13)
		}
		var camera = TerrainCamera()
		camera.yaw = 0.52
		frame.display.x = Float(w) / Float(h)
		frame.transform = camera.matrix(mode: i % 4, time: 8, aspect: Float(w) / Float(h), scene: scene)
		precondition(frame.transform.determinant.isFinite && abs(frame.transform.determinant) > 0.001)
		for iteration in 0..<4 {
			let command = queue.makeCommandBuffer()!
			let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
			pipeline.encode(encoder, frame: frame, data: buffer)
			encoder.endEncoding()
			command.commit()
			command.waitUntilCompleted()
			if let error = command.error { throw error }
			if iteration > 0 { times.append(1000 * (command.gpuEndTime - command.gpuStartTime)) }
		}
		var pixels = Data(count: w * h * 4)
		pixels.withUnsafeMutableBytes {
			color.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
		}
		let line = pixels[(w * 4 * sampleY)..<(w * 4 * (sampleY + 100))]
		precondition(Set(line).count > 8 && fingerprints.insert(line).inserted)
		// Keep the clock and camera fixed. Every scene must respond to audio.
		if i % 16 == 0 {
			let command = queue.makeCommandBuffer()!
			let encoder = command.makeRenderCommandEncoder(descriptor: pass)!
			pipeline.encode(encoder, frame: frame, data: silent)
			encoder.endEncoding()
			command.commit()
			command.waitUntilCompleted()
			if let error = command.error { throw error }
			var quiet = Data(count: line.count)
			quiet.withUnsafeMutableBytes {
				color.getBytes($0.baseAddress!, bytesPerRow: w * 4, from: MTLRegionMake2D(0, sampleY, w, 100), mipmapLevel: 0)
			}
			precondition(quiet != line, "No response to audio in \(scene.title)")
		}
		let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
		                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: [.byteOrder32Little, CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue)],
		                    provider: CGDataProvider(data: pixels as CFData)!, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
		sheet.draw(image, in: CGRect(x: i % 4 * thumbWidth, y: (combinations / 4 - 1 - i / 4) * thumbHeight, width: thumbWidth, height: thumbHeight))
	}
}
times.sort()
print(device.name, combinations, "distinct renders at \(w)×\(h). GPU ms median", times[times.count / 2], "p95", times[times.count * 95 / 100], "max", times.last!)
if CommandLine.arguments.count > 2, CommandLine.arguments[2] != "--portrait" {
	let url = URL(fileURLWithPath: CommandLine.arguments[2])
	let output = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
	CGImageDestinationAddImage(output, sheet.makeImage()!, nil)
	precondition(CGImageDestinationFinalize(output))
}
