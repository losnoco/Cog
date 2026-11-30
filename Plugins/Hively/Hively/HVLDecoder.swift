//
//  HVLDecoder.swift
//  Hively
//
//  Created by Christopher Snowhill on 10/29/13.
//  Copyright 2013 __NoWork, Inc__. All rights reserved.
//

import Accelerate
import CogAudio
import Foundation

private let replayerInitialized: Void = {
	hvl_InitReplayer()
}()

private func isRepeatOneSet() -> Bool {
	return UserDefaults.standard.integer(forKey: "repeat") == 1
}

@objc(HVLDecoder)
class HVLDecoder: NSObject, CogDecoder {
	private var tune: UnsafeMutablePointer<hvl_tune>?
	private var buffer: UnsafeMutablePointer<Int32>?
	private var trackNumber: Int32 = 0

	private var sampleRate: Double = 0

	private var totalFrames = 0
	private var framesLength = 0
	private var framesFade = 0
	private var framesRead = 0
	private var framesInBuffer = 0

	private let sampleBuffer = UnsafeMutablePointer<Float>.allocate(capacity: 1024 * 2)

	override init() {
		super.init()
		_ = replayerInitialized
	}

	deinit {
		close()
		sampleBuffer.deallocate()
	}

	// The rate tunes play at, from the user's settings.
	@objc class func sampleRate() -> Double {
		var sampleRate = UserDefaults.standard.double(forKey: "synthSampleRate")
		if sampleRate < 8000.0 {
			sampleRate = 44100.0
		} else if sampleRate > 192000.0 {
			sampleRate = 192000.0
		}
		return sampleRate
	}

	// How many frames `subsong` of `tune` plays at `sampleRate` before its fade:
	// twice through, as the decoder plays it. Leaves the tune at the start of
	// `subsong`.
	@objc class func framesLength(ofTune tune: UnsafeMutablePointer<hvl_tune>, subsong: Int32, sampleRate: Double) -> Int {
		var safety = 2 * 60 * 60 * 50 * Int(tune.pointee.ht_SpeedMultiplier)

		hvl_InitSubsong(tune, UInt32(subsong))

		var loops = 0

		while loops < 2 && safety != 0 {
			while tune.pointee.ht_SongEndReached == 0 && safety != 0 {
				hvl_play_irq(tune)
				safety -= 1
			}
			tune.pointee.ht_SongEndReached = 0
			loops += 1
		}

		return Int(Double(tune.pointee.ht_PlayingTime) * sampleRate / (Double(tune.pointee.ht_SpeedMultiplier) * 50))
	}

	// The frames of fade that follow, from the user's settings.
	@objc class func framesFade(forSampleRate sampleRate: Double) -> Int {
		var defaultFade = UserDefaults.standard.double(forKey: "synthDefaultFadeSeconds")
		if defaultFade < 0.0 {
			defaultFade = 0.0
		}
		return Int(ceil(sampleRate * defaultFade))
	}

	// The properties of a subsong `totalFrames` long, fade included.
	@objc class func properties(withSampleRate sampleRate: Double, totalFrames: Int) -> [AnyHashable: Any] {
		return ["bitrate": 0,
		        "sampleRate": sampleRate,
		        "totalFrames": totalFrames,
		        "bitsPerSample": 32,
		        "floatingPoint": true,
		        "channels": 2,
		        "seekable": true,
		        "endian": "host",
		        "encoding": "synthesized"]
	}

	func open(_ s: CogSource) -> Bool {
		s.seek(0, whence: SEEK_END)
		let size = s.tell()
		s.seek(0, whence: SEEK_SET)

		if size > Int(UInt32.max) {
			return false
		}

		sampleRate = HVLDecoder.sampleRate()

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		defer { data.deallocate() }
		_ = s.read(data, amount: size)

		tune = hvl_LoadTune(data, UInt32(size), UInt32(sampleRate), 2)
		guard let tune else {
			return false
		}

		let url = s.url()!
		trackNumber = Int32(Int(url.fragment ?? "") ?? 0)

		framesLength = HVLDecoder.framesLength(ofTune: tune, subsong: trackNumber, sampleRate: sampleRate)
		framesFade = HVLDecoder.framesFade(forSampleRate: sampleRate)
		totalFrames = framesLength + framesFade

		framesRead = 0
		framesInBuffer = 0

		buffer = UnsafeMutablePointer<Int32>.allocate(capacity: (Int(ceil(sampleRate)) / 50) * 2)

		hvl_InitSubsong(tune, UInt32(trackNumber))

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return HVLDecoder.properties(withSampleRate: sampleRate, totalFrames: totalFrames)
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}

	func readAudio() -> AudioChunk? {
		guard let tune, let buffer else { return nil }

		let frames = 1024
		let buf = sampleBuffer

		let repeatone = isRepeatOneSet()

		if !repeatone && framesRead >= totalFrames {
			return nil
		}

		var total = 0
		while total < frames {
			if framesInBuffer != 0 {
				let outbuffer = buf + total * 2
				var framesToCopy = frames - total
				if framesToCopy > framesInBuffer {
					framesToCopy = framesInBuffer
				}
				vDSP_vflt32(buffer, 1, outbuffer, 1, vDSP_Length(framesToCopy * 2))
				var scale: Float = 16777216.0
				vDSP_vsdiv(outbuffer, 1, &scale, outbuffer, 1, vDSP_Length(framesToCopy * 2))
				framesInBuffer -= framesToCopy
				total += framesToCopy
				if framesInBuffer != 0 {
					memcpy(buffer, buffer + framesToCopy * 2, MemoryLayout<Int32>.size * framesInBuffer * 2)
					break
				}
			}
			hvl_DecodeFrame(tune, UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: Int8.self), UnsafeMutableRawPointer(buffer).assumingMemoryBound(to: Int8.self) + 4, 8)
			framesInBuffer = Int(ceil(sampleRate / 50))
		}

		if !repeatone && framesRead + total > framesLength {
			let fadeStart = max(framesLength, framesRead)
			let fadeEnd = min(framesRead + total, totalFrames)

			var buff = buf

			var fadeScale = Float(totalFrames - fadeStart) / Float(framesFade)
			let fadeStep = 1.0 / Float(framesFade)
			var fadePos = fadeStart
			while fadePos < fadeEnd {
				buff[0] *= fadeScale
				buff[1] *= fadeScale
				buff += 2
				fadeScale -= fadeStep
				if fadeScale <= 0.0 { break }
				fadePos += 1
			}
			total = fadePos - fadeStart
		}

		let streamTimestamp = Double(framesRead) / sampleRate

		framesRead += total

		let chunk = AudioChunk(properties: properties() ?? [:])
		chunk.streamTimestamp = streamTimestamp
		chunk.assignSamples(sampleBuffer, frameCount: total)

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		guard let tune else { return -1 }

		if frame < framesRead {
			hvl_InitSubsong(tune, UInt32(trackNumber))
			framesRead = 0
		}

		while framesRead < frame {
			hvl_play_irq(tune)
			framesRead += Int(ceil(sampleRate / 50))
		}

		return framesRead
	}

	func close() {
		if let tune {
			hvl_FreeTune(tune)
			self.tune = nil
		}
		if let buffer {
			buffer.deallocate()
			self.buffer = nil
		}
	}

	@objc class func fileTypes() -> [Any] {
		return ["hvl", "ahx"]
	}

	@objc class func fileTypeAssociations() -> [Any] {
		return [
			["Hively Tracker File", "song.icns", "hvl"],
			["Abyss' Highest eXperience File", "song.icns", "ahx"]
		]
	}

	@objc class func mimeTypes() -> [Any] {
		return []
	}

	@objc class func priority() -> Float {
		return 1.0
	}
}
