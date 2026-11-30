//
//  jxsDecoder.swift
//  Syntrax-c
//
//  Created by Christopher Snowhill on 03/14/16.
//  Copyright 2016 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

private func isRepeatOneSet() -> Bool {
	return UserDefaults.standard.integer(forKey: "repeat") == 1
}

@objc(jxsDecoder)
class jxsDecoder: NSObject, CogDecoder {
	private var synSong: UnsafeMutablePointer<JT1Song>?
	private var synPlayer: UnsafeMutablePointer<JT1Player>?
	private var trackNum: Int32 = 0

	private var sampleRate: Double = 0
	private var framesLength = 0
	private var totalFrames = 0
	private var framesRead = 0

	private let sampleBuffer = UnsafeMutablePointer<Int16>.allocate(capacity: 2048 * 2)

	deinit {
		close()
		sampleBuffer.deallocate()
	}

	// The rate the decoder plays at.
	@objc class func sampleRate() -> Double {
		var sampleRate = UserDefaults.standard.double(forKey: "synthSampleRate")
		if sampleRate < 8000.0 {
			sampleRate = 44100.0
		} else if sampleRate > 192000.0 {
			sampleRate = 192000.0
		}
		return sampleRate
	}

	// The length of track `track` of the song `player` has loaded, in frames at
	// `sampleRate`, without and with the fade a looping track gets.
	@objc class func getFramesLength(_ outFramesLength: UnsafeMutablePointer<Int>, totalFrames outTotalFrames: UnsafeMutablePointer<Int>, forPlayer player: UnsafeMutablePointer<JT1Player>, track: Int32, sampleRate: Double) {
		var defaultFade = UserDefaults.standard.double(forKey: "synthDefaultFadeSeconds")
		if defaultFade < 0.0 {
			defaultFade = 0.0
		}

		let framesLength = Int(jaytrax_getLength(player, track, 2, Float(sampleRate)))
		outFramesLength.pointee = framesLength
		outTotalFrames.pointee = framesLength + Int(player.pointee.playFlg != 0 ? sampleRate * defaultFade : 0)
	}

	// The properties of a track `totalFrames` long at `sampleRate`.
	@objc class func properties(withSampleRate sampleRate: Double, totalFrames: Int) -> [AnyHashable: Any] {
		return ["bitrate": 0,
		        "sampleRate": sampleRate,
		        "totalFrames": totalFrames,
		        "bitsPerSample": 16,
		        "floatingPoint": false,
		        "channels": 2,
		        "seekable": true,
		        "codec": "Syntrax",
		        "endian": "host"]
	}

	func open(_ s: CogSource) -> Bool {
		if !s.seek(0, whence: SEEK_END) {
			return false
		}
		let size = s.tell()
		if size <= 0 {
			return false
		}
		if !s.seek(0, whence: SEEK_SET) {
			return false
		}

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		if s.read(data, amount: size) != size {
			data.deallocate()
			return false
		}

		trackNum = Int32(Int(s.url()!.fragment ?? "") ?? 0)

		if jxsfile_readSongMem(data, size, &synSong) != 0 {
			data.deallocate()
			return false
		}

		data.deallocate()

		synPlayer = jaytrax_init()
		guard let synPlayer else {
			return false
		}

		if jaytrax_loadSong(synPlayer, synSong) == 0 {
			return false
		}

		sampleRate = jxsDecoder.sampleRate()

		jxsDecoder.getFramesLength(&framesLength, totalFrames: &totalFrames, forPlayer: synPlayer, track: trackNum, sampleRate: sampleRate)

		framesRead = 0

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	private func decoderInitialize() -> Bool {
		guard let synPlayer else { return false }

		jaytrax_changeSubsong(synPlayer, trackNum)

		var interp = UInt8(ITP_CUBIC.rawValue)
		let resampling = UserDefaults.standard.string(forKey: "resampling")
		if resampling == "zoh" {
			interp = UInt8(ITP_NEAREST.rawValue)
		} else if resampling == "blep" {
			interp = UInt8(ITP_NEAREST.rawValue)
		} else if resampling == "linear" {
			interp = UInt8(ITP_LINEAR.rawValue)
		} else if resampling == "blam" {
			interp = UInt8(ITP_LINEAR.rawValue)
		} else if resampling == "cubic" {
			interp = UInt8(ITP_CUBIC.rawValue)
		} else if resampling == "sinc" {
			interp = UInt8(ITP_SINC.rawValue)
		}

		jaytrax_setInterpolation(synPlayer, interp)

		framesRead = 0

		return true
	}

	private func decoderShutdown() {
		if let synPlayer {
			jaytrax_stopSong(synPlayer)
		}
		framesRead = 0
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return jxsDecoder.properties(withSampleRate: sampleRate, totalFrames: totalFrames)
	}

	func readAudio() -> AudioChunk? {
		guard let synPlayer else { return nil }

		let repeatOne = isRepeatOneSet()

		if !repeatOne && framesRead >= totalFrames {
			return nil
		}

		let chunk = AudioChunk(properties: properties() ?? [:])

		let streamTimestamp = Double(synPlayer.pointee.absPosition) / sampleRate

		if framesRead == 0 {
			if !decoderInitialize() {
				return nil
			}
		}

		if synPlayer.pointee.playFlg == 0 {
			return nil
		}

		let frames = 2048
		var total = 0
		while total < frames {
			var framesToRender = 512
			if !repeatOne && framesToRender > totalFrames - framesRead {
				framesToRender = totalFrames - framesRead
			}
			if framesToRender > frames - total {
				framesToRender = frames - total
			}

			let sampleBuf = sampleBuffer + total * 2

			jaytrax_renderChunk(synPlayer, sampleBuf, Int32(framesToRender), Float(sampleRate))

			if !repeatOne && framesRead + framesToRender > framesLength {
				let fadeStart = max(framesLength, framesRead)
				let fadeEnd = min(framesRead + framesToRender, totalFrames)
				let fadeTotal = totalFrames - framesLength
				for fadePos in fadeStart..<fadeEnd {
					let scale = fadeTotal - (fadePos - framesLength)
					let offset = fadePos - framesRead
					let samples = sampleBuf + offset * 2
					samples[0] = Int16(Int(samples[0]) * scale / fadeTotal)
					samples[1] = Int16(Int(samples[1]) * scale / fadeTotal)
				}

				framesToRender = fadeEnd - framesRead
			}

			if framesToRender == 0 {
				break
			}

			total += framesToRender
			framesRead += framesToRender

			if synPlayer.pointee.playFlg == 0 {
				break
			}
		}

		chunk.streamTimestamp = streamTimestamp
		chunk.assignSamples(sampleBuffer, frameCount: total)

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		if frame < framesRead || synPlayer == nil {
			decoderShutdown()
			if !decoderInitialize() {
				return -1
			}
		}

		guard let synPlayer else { return -1 }

		while framesRead < frame {
			var framesTodo = Int(Int32.max)
			if framesTodo > frame - framesRead {
				framesTodo = frame - framesRead
			}
			jaytrax_renderChunk(synPlayer, nil, Int32(framesTodo), Float(sampleRate))
			framesRead += framesTodo
		}

		framesRead = frame

		return frame
	}

	func close() {
		decoderShutdown()

		if let synPlayer {
			jaytrax_free(synPlayer)
			self.synPlayer = nil
		}

		if let synSong {
			jxsfile_freeSong(synSong)
			self.synSong = nil
		}
	}

	@objc class func fileTypes() -> [Any] {
		return ["jxs"]
	}

	@objc class func mimeTypes() -> [Any] {
		return ["audio/x-jxs"]
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		return [
			["Syntrax File", "song.icns", "jxs"]
		]
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}
}
