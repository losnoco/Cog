//
//  MusepackDecoder.swift
//  Musepack
//
//  Created by Vincent Spader on 1/23/05.
//  Copyright 2005 Vincent Spader All rights reserved.
//

import CogAudio
import Foundation

private func readProc(_ reader: UnsafeMutablePointer<mpc_reader>?, _ ptr: UnsafeMutableRawPointer?, _ size: mpc_int32_t) -> mpc_int32_t {
	let decoder = Unmanaged<MusepackDecoder>.fromOpaque(reader!.pointee.data).takeUnretainedValue()
	return mpc_int32_t(decoder.source?.read(ptr, amount: Int(size)) ?? 0)
}

private func seekProc(_ reader: UnsafeMutablePointer<mpc_reader>?, _ offset: mpc_int32_t) -> mpc_bool_t {
	let decoder = Unmanaged<MusepackDecoder>.fromOpaque(reader!.pointee.data).takeUnretainedValue()
	return (decoder.source?.seek(Int(offset), whence: SEEK_SET) ?? false) ? 1 : 0
}

private func tellProc(_ reader: UnsafeMutablePointer<mpc_reader>?) -> mpc_int32_t {
	let decoder = Unmanaged<MusepackDecoder>.fromOpaque(reader!.pointee.data).takeUnretainedValue()
	return mpc_int32_t(decoder.source?.tell() ?? 0)
}

private func getSizeProc(_ reader: UnsafeMutablePointer<mpc_reader>?) -> mpc_int32_t {
	let decoder = Unmanaged<MusepackDecoder>.fromOpaque(reader!.pointee.data).takeUnretainedValue()
	guard let source = decoder.source, source.seekable() else { return 0 }

	let currentPos = source.tell()
	source.seek(0, whence: SEEK_END)
	var size = source.tell()
	source.seek(currentPos, whence: SEEK_SET)

	if size > Int(Int32.max) {
		size = Int(Int32.max)
	}
	return mpc_int32_t(size)
}

private func canSeekProc(_ reader: UnsafeMutablePointer<mpc_reader>?) -> mpc_bool_t {
	let decoder = Unmanaged<MusepackDecoder>.fromOpaque(reader!.pointee.data).takeUnretainedValue()
	return (decoder.source?.seekable() ?? false) ? 1 : 0
}

@objc(MusepackDecoder)
class MusepackDecoder: NSObject, CogDecoder {
	fileprivate var source: CogSource?
	private var reader = mpc_reader()
	private var demux: UnsafeMutablePointer<mpc_demux>?
	private var info = mpc_streaminfo()

	private let sampleBuffer = UnsafeMutablePointer<MPC_SAMPLE_FORMAT>.allocate(capacity: Int(MPC_DECODER_BUFFER_LENGTH))
	private let floatBuffer = UnsafeMutablePointer<Float>.allocate(capacity: 1024 * 2)
	private var bufferFrames = 0

	private var bitrate: Int32 = 0
	private var frequency: Float = 0
	private var totalFrames = 0
	private var frame = 0

	deinit {
		close()
		sampleBuffer.deallocate()
		floatBuffer.deallocate()
	}

	func open(_ s: CogSource) -> Bool {
		source = s

		reader.read = readProc
		reader.seek = seekProc
		reader.tell = tellProc
		reader.get_size = getSizeProc
		reader.canseek = canSeekProc
		reader.data = Unmanaged.passUnretained(self).toOpaque()

		/* instantiate a demuxer with our reader */
		demux = mpc_demux_init(&reader)
		guard let demux else {
			return false
		}
		mpc_demux_get_info(demux, &info)

		bitrate = Int32(Double(info.average_bitrate) / 1000.0)
		frequency = Float(info.sample_freq)

		totalFrames = Int(mpc_streaminfo_get_length_samples(&info))

		frame = 0

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	private func writeToBuffer(_ sampleOut: UnsafeMutablePointer<Float>, from pBuffer: UnsafePointer<MPC_SAMPLE_FORMAT>, frames: Int) {
		let pSize = frames * 2 // 2 = stereo
		for n in 0..<pSize {
			sampleOut[n] = Float(pBuffer[n])
		}
	}

	func readAudio() -> AudioChunk? {
		guard let demux else { return nil }

		var frames = 1024
		var framesRead = 0
		let bytesPerFrame = MemoryLayout<Float>.size * 2 // bitsPerSample == 32, channels == 2
		while framesRead < frames {
			// Fill from buffer, going by bufferFrames
			// if still needs more, decode and repeat
			if bufferFrames == 0 {
				/* returns the length of the samples*/
				var frameInfo = mpc_frame_info()
				frameInfo.buffer = sampleBuffer
				_ = mpc_demux_decode(demux, &frameInfo)
				if frameInfo.bits == -1 {
					// decode error
					return nil
				}
				bufferFrames = Int(frameInfo.samples)
			}

			var framesToRead = bufferFrames
			if bufferFrames > frames {
				framesToRead = frames
			}

			writeToBuffer(floatBuffer + (framesRead * 2), from: sampleBuffer, frames: framesToRead)

			frames -= framesToRead
			framesRead += framesToRead
			bufferFrames -= framesToRead

			if bufferFrames > 0 {
				memmove(sampleBuffer, sampleBuffer + (framesToRead * 2), bufferFrames * bytesPerFrame)
			}
		}

		let streamTimestamp = Double(frame) / Double(frequency)
		frame += framesRead

		let chunk = AudioChunk(properties: properties() ?? [:])
		chunk.streamTimestamp = streamTimestamp
		chunk.assignSamples(floatBuffer, frameCount: framesRead)

		return chunk
	}

	func close() {
		if let demux {
			mpc_demux_exit(demux)
			self.demux = nil
		}
	}

	func seek(_ sample: Int) -> Int {
		mpc_demux_seek_sample(demux, mpc_uint64_t(sample))

		frame = sample

		return sample
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return ["bitrate": bitrate,
		        "sampleRate": frequency,
		        "totalFrames": totalFrames,
		        "bitsPerSample": 32,
		        "floatingPoint": true,
		        "channels": 2,
		        "seekable": source?.seekable() ?? false,
		        "codec": "Musepack",
		        "endian": "host",
		        "encoding": "lossy"]
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}

	@objc class func fileTypes() -> [Any] {
		return ["mpc"]
	}

	@objc class func mimeTypes() -> [Any] {
		return ["audio/x-musepack"]
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		return [
			["Musepack Audio File", "mpc.icns", "mpc"]
		]
	}
}
