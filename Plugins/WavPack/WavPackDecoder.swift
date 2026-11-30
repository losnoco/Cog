//
//  WavPackDecoder.swift
//  WavPack
//
//  Created by Vincent Spader on 6/6/05.
//  Copyright 2005 Vincent Spader All rights reserved.
//

import CogAudio
import Foundation

private let workerThreads: Int = {
	var numProcessors: Int32 = 1
	var len = MemoryLayout<Int32>.size
	var mib: [Int32] = [CTL_HW, HW_NCPU]
	sysctl(&mib, 2, &numProcessors, &len, nil, 0)

	if numProcessors <= 1 {
		return 0
	} else if numProcessors > 4 {
		return 4
	} else {
		return Int(numProcessors)
	}
}()

@objc(WavPackReader)
class WavPackReader: NSObject {
	fileprivate var source: CogSource?

	init(source: CogSource) {
		self.source = source
		super.init()
	}
}

private func readBytesProc(_ ds: UnsafeMutableRawPointer?, _ data: UnsafeMutableRawPointer?, _ bcount: Int32) -> Int32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	return Int32(wv.source?.read(data, amount: Int(bcount)) ?? 0)
}

private func getPosProc(_ ds: UnsafeMutableRawPointer?) -> UInt32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	return UInt32(wv.source?.tell() ?? 0)
}

private func setPosAbsProc(_ ds: UnsafeMutableRawPointer?, _ pos: UInt32) -> Int32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	return (wv.source?.seek(Int(pos), whence: SEEK_SET) ?? false) ? 0 : -1
}

private func setPosRelProc(_ ds: UnsafeMutableRawPointer?, _ delta: Int32, _ mode: Int32) -> Int32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	return (wv.source?.seek(Int(delta), whence: mode) ?? false) ? 0 : -1
}

private func pushBackByteProc(_ ds: UnsafeMutableRawPointer?, _ c: Int32) -> Int32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	if wv.source?.seekable() == true {
		wv.source?.seek(-1, whence: SEEK_CUR)
		return c
	} else {
		return -1
	}
}

private func getLengthProc(_ ds: UnsafeMutableRawPointer?) -> UInt32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	guard let source = wv.source, source.seekable() else { return 0 }

	let currentPos = source.tell()
	source.seek(0, whence: SEEK_END)
	let size = source.tell()
	source.seek(currentPos, whence: SEEK_SET)

	return UInt32(size)
}

private func canSeekProc(_ ds: UnsafeMutableRawPointer?) -> Int32 {
	let wv = Unmanaged<WavPackReader>.fromOpaque(ds!).takeUnretainedValue()
	return (wv.source?.seekable() ?? false) ? 1 : 0
}

private func writeBytesProc(_ ds: UnsafeMutableRawPointer?, _ data: UnsafeMutableRawPointer?, _ bcount: Int32) -> Int32 {
	return -1
}

@objc(WavPackDecoder)
class WavPackDecoder: NSObject, CogDecoder {
	private var wpc: OpaquePointer?
	private var reader = WavpackStreamReader()

	private var wv: WavPackReader?
	private var wvc: WavPackReader?

	private var inputBuffer: UnsafeMutablePointer<Int32>?
	private var inputBufferSize = 0

	private var outputBuffer: UnsafeMutablePointer<UInt8>?
	private var outputBufferSize = 0

	private var isDSD = false
	private var isLossy = false
	private var dsdDoPReverseBits = false

	private var bitsPerSample: Int32 = 0
	private var channels: Int32 = 0
	private var channelConfig: UInt32 = 0
	private var floatingPoint = false
	private var bitrate: Int32 = 0
	private var frequency: Float = 0
	private var totalFrames = 0
	private var frame = 0

	func open(_ s: CogSource) -> Bool {
		var openFlags: Int32 = 0
		var error = [CChar](repeating: 0, count: 80)

		wv = WavPackReader(source: s)

		if s.seekable() {
			var wvcurl = s.url().deletingPathExtension()
			wvcurl.appendPathExtension("wvc")
			if let wvcsrc = AudioSource.audioSource(for: wvcurl), wvcsrc.open(wvcurl) {
				wvc = WavPackReader(source: wvcsrc)
			} else {
				wvc = nil
			}
		} else {
			wvc = nil
		}

		reader.read_bytes = readBytesProc
		reader.get_pos = getPosProc
		reader.set_pos_abs = setPosAbsProc
		reader.set_pos_rel = setPosRelProc
		reader.push_back_byte = pushBackByteProc
		reader.get_length = getLengthProc
		reader.can_seek = canSeekProc
		reader.write_bytes = writeBytesProc

		openFlags |= WavPackOpenDSDNative | WavPackOpenAltTypes

		if !s.seekable() {
			openFlags |= WavPackOpenStreaming
		}

		if workerThreads != 0 {
			openFlags |= Int32(workerThreads) << WavPackOpenThreadsShift
		}

		wpc = WavpackOpenFileInputEx(&reader, Unmanaged.passUnretained(wv!).toOpaque(), wvc.map { Unmanaged.passUnretained($0).toOpaque() }, &error, openFlags, 0)
		guard let wpc else {
			return false
		}

		channels = Int32(WavpackGetNumChannels(wpc))
		channelConfig = UInt32(WavpackGetChannelMask(wpc))
		bitsPerSample = Int32(WavpackGetBitsPerSample(wpc))

		frequency = Float(WavpackGetSampleRate(wpc))

		totalFrames = Int(WavpackGetNumSamples(wpc))
		frame = 0

		isDSD = false
		dsdDoPReverseBits = false

		let nativeFrequency = Float(WavpackGetNativeSampleRate(wpc))

		if nativeFrequency != frequency && bitsPerSample == 8 {
			isDSD = true
			// The library hands DSD back with the earliest bit in the most
			// significant place whatever the source was; QMODE_DSD_LSB_FIRST only
			// records that the source was a DSF, so it can be restored as one.
			// Treating it as the order of these bytes reversed them twice.
			dsdDoPReverseBits = false
			frequency = nativeFrequency
			bitsPerSample = 1
			totalFrames *= 8
		}

		bitrate = Int32(Double(WavpackGetAverageBitrate(wpc, 1)) / 1000.0)

		floatingPoint = (Int(WavPackModeFloat) & Int(WavpackGetMode(wpc))) != 0 && WavpackGetFloatNormExp(wpc) == 127

		isLossy = (Int(WavpackGetMode(wpc)) & Int(WavPackModeLossless)) == 0

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	func readAudio() -> AudioChunk? {
		guard let wpc else { return nil }

		var frames = 1024
		if workerThreads != 0 {
			if channels <= 2 {
				frames = (workerThreads + 1) * 48000
			} else {
				frames = 48000
			}

			while frames * Int(channels) > 8388608 / MemoryLayout<Int32>.size {
				frames >>= 1
			}
		}

		let chunk = AudioChunk(properties: properties() ?? [:])

		let bufferSize = frames * Int(chunk.format.mBytesPerFrame)
		if outputBuffer == nil || outputBufferSize < bufferSize {
			guard let buf = realloc(outputBuffer, bufferSize) else { return nil }
			outputBuffer = buf.assumingMemoryBound(to: UInt8.self)
			outputBufferSize = bufferSize
		}
		let buf = outputBuffer!

		let newSize = frames * MemoryLayout<Int32>.size * Int(channels)
		if inputBuffer == nil || newSize > inputBufferSize {
			inputBufferSize = newSize
			guard let inp = realloc(inputBuffer, newSize) else { return nil }
			inputBuffer = inp.assumingMemoryBound(to: Int32.self)
		}
		let input = inputBuffer!

		let samplesRead = Int(WavpackUnpackSamples(wpc, input, UInt32(frames)))
		let sampleCount = samplesRead * Int(channels)

		switch bitsPerSample {
		case 1, 8:
			// No need for byte swapping
			for sample in 0..<sampleCount {
				buf[sample] = UInt8(bitPattern: Int8(truncatingIfNeeded: input[sample]))
			}
		case 16:
			// Convert to little endian byte order
			let alias16 = UnsafeMutableRawPointer(buf).assumingMemoryBound(to: Int16.self)
			for sample in 0..<sampleCount {
				alias16[sample] = Int16(bitPattern: CFSwapInt16HostToLittle(UInt16(bitPattern: Int16(truncatingIfNeeded: input[sample]))))
			}
		case 24:
			// Convert to little endian byte order
			var o = 0
			for sample in 0..<sampleCount {
				let audioSample = input[sample]
				buf[o] = UInt8(truncatingIfNeeded: audioSample); o += 1
				buf[o] = UInt8(truncatingIfNeeded: audioSample >> 8); o += 1
				buf[o] = UInt8(truncatingIfNeeded: audioSample >> 16); o += 1
			}
		case 32:
			// Convert to little endian byte order
			let alias32 = UnsafeMutableRawPointer(buf).assumingMemoryBound(to: Int32.self)
			for sample in 0..<sampleCount {
				alias32[sample] = Int32(bitPattern: CFSwapInt32HostToLittle(UInt32(bitPattern: input[sample])))
			}
		default:
			break
		}

		let DSDrate: Double = (bitsPerSample == 1) ? 8.0 : 1.0
		let streamTimestamp = Double(frame) / Double(frequency) * DSDrate
		frame += samplesRead

		chunk.streamTimestamp = streamTimestamp
		chunk.assignSamples(outputBuffer!, frameCount: samplesRead)

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		var frame = frame
		var trueFrame = UInt64(frame)
		if isDSD {
			trueFrame /= 8
			frame = Int(trueFrame * 8)
		}
		WavpackSeekSample64(wpc, Int64(trueFrame))

		self.frame = frame

		return frame
	}

	func close() {
		if let wpc {
			WavpackCloseFile(wpc)
			self.wpc = nil
		}
		if let inputBuffer {
			free(inputBuffer)
			self.inputBuffer = nil
			inputBufferSize = 0
		}
		if let outputBuffer {
			free(outputBuffer)
			self.outputBuffer = nil
			outputBufferSize = 0
		}
		wvc = nil
		wv = nil
	}

	deinit {
		close()
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return ["channels": channels,
		        "channelConfig": channelConfig,
		        "bitsPerSample": bitsPerSample,
		        "bitrate": bitrate,
		        "sampleRate": frequency,
		        "floatingPoint": floatingPoint,
		        "totalFrames": totalFrames,
		        "seekable": wv?.source?.seekable() ?? false,
		        "codec": "WavPack",
		        "dsdDoPReverseBits": isDSD && dsdDoPReverseBits,
		        "endian": "little",
		        "encoding": isLossy ? "lossy" : "lossless"]
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}

	@objc class func fileTypes() -> [Any] {
		return ["wv", "wvp"]
	}

	@objc class func mimeTypes() -> [Any] {
		return ["audio/x-wavpack"]
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		return [
			["Wavpack File", "wv.icns", "wv", "wvp"]
		]
	}
}
