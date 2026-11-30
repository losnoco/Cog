//
//  GameDecoder.swift
//  Cog
//
//  Created by Vincent Spader on 5/29/06.
//  Copyright 2006 Vincent Spader. All rights reserved.
//

import CogAudio
import Foundation

private let readError = UnsafePointer<CChar>(strdup("read error")!)

func readCallback(_ data: UnsafeMutableRawPointer?, _ out: UnsafeMutableRawPointer?, _ count: Int32) -> UnsafePointer<CChar>? {
	let source = Unmanaged<AnyObject>.fromOpaque(data!).takeUnretainedValue() as! CogSource
	let n = source.read(out, amount: Int(count))
	if n <= 0 {
		return readError // Return non-zero for error
	}
	return nil // Return 0 for no error
}

// Whether the playlist repeats the current track (RepeatModeRepeatOne), which
// looping formats honour by playing forever.
private func isRepeatOneSet() -> Bool {
	return UserDefaults.standard.integer(forKey: "repeat") == 1
}

@objc(GameDecoder)
class GameDecoder: NSObject, CogDecoder {
	private var emu: OpaquePointer?
	fileprivate var source: CogSource?
	private var sampleRate: Double = 0
	private var length = 0
	private var fade = 0
	private let sampleBuffer = UnsafeMutablePointer<Int16>.allocate(capacity: 1024 * 2)

	deinit {
		close()
		sampleBuffer.deallocate()
	}

	// The rate a file of `type` plays at.
	@objc class func sampleRate(forType type: gme_type_t) -> Double {
		var sampleRate = UserDefaults.standard.double(forKey: "synthSampleRate")
		if sampleRate < 8000.0 {
			sampleRate = 44100.0
		} else if sampleRate > 192000.0 {
			sampleRate = 192000.0
		}

		if type == gme_spc_type || type == gme_sfm_type {
			sampleRate = 32000.0
		}

		return sampleRate
	}

	// A track's length, fade included, and its fade, in milliseconds.
	@objc class func getLength(_ outLength: UnsafeMutablePointer<Int>, fade outFade: UnsafeMutablePointer<Int>, forTrackInfo info: UnsafeMutablePointer<gme_info_t>) {
		var length: Int
		var fade: Int

		// As recommended
		if info.pointee.length > 0 {
			length = Int(info.pointee.length)
		} else if info.pointee.loop_length > 0 {
			var loopCount = UserDefaults.standard.integer(forKey: "synthDefaultLoopCount")
			if loopCount < 0 {
				loopCount = 1
			} else if loopCount > 10 {
				loopCount = 10
			}
			length = Int(info.pointee.intro_length) + loopCount * Int(info.pointee.loop_length)
		} else {
			var defaultLength = UserDefaults.standard.double(forKey: "synthDefaultSeconds")
			if defaultLength < 0 {
				defaultLength = 150.0
			}
			length = Int(ceil(defaultLength * 1000.0))
		}

		if info.pointee.fade_length >= 0 {
			fade = Int(info.pointee.fade_length)
		} else {
			var defaultFade = UserDefaults.standard.double(forKey: "synthDefaultFadeSeconds")
			if defaultFade < 0 {
				defaultFade = 0
			}
			fade = Int(ceil(defaultFade * 1000.0))
		}

		outLength.pointee = length + fade
		outFade.pointee = fade
	}

	// The properties of a track that plays `length` milliseconds at `sampleRate`.
	@objc class func properties(withSampleRate sampleRate: Double, length: Int) -> [AnyHashable: Any] {
		return ["bitrate": 0,
		        "sampleRate": sampleRate,
		        "totalFrames": Int(Double(length) * (sampleRate * 0.001)),
		        "bitsPerSample": MemoryLayout<Int16>.size * 8, // Samples are short
		        "channels": 2, // output from gme_play is in stereo
		        "seekable": true,
		        "endian": "host",
		        "encoding": "synthesized"]
	}

	// All that `url` holds, or nil if it does not open.
	private class func data(forURL url: URL) -> Data? {
		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return nil
		}

		source.seek(0, whence: SEEK_END)
		let size = source.tell()
		source.seek(0, whence: SEEK_SET)

		var data = Data(count: size)
		data.withUnsafeMutableBytes { ptr in
			_ = source.read(ptr.baseAddress, amount: size)
		}
		source.close()
		return data
	}

	// Loads the m3u playlist named after the file at `url`, or, failing that,
	// the lines naming the file in the playlists beside it.
	@objc class func loadPlaylist(forURL url: URL, intoEmu emu: OpaquePointer) {
		var m3uurl = url.deletingPathExtension()
		m3uurl.appendPathExtension("m3u")
		var playlistData = GameDecoder.data(forURL: m3uurl)

		if playlistData == nil {
			// Rips made for NEZplug often give each track a playlist of its own;
			// gather the lines naming this file from the playlists beside it.
			guard let source = AudioSource.audioSource(for: url) else { return }
			var files: [String: URL]?
			if (source as? NSObject)?.responds(to: Selector(("filesBesideURL:"))) == true {
				files = (source as AnyObject).perform(Selector(("filesBesideURL:")), with: url)?.takeUnretainedValue() as? [String: URL]
			}

			// This file's name, which an archive's URL does not end with.
			var name: String?
			for (fileName, fileURL) in files ?? [:] {
				if fileURL.path == url.path {
					name = fileName
					break
				}
			}
			var playlist = Data()
			var seen = Set<Data>()
			if let name {
				let prefix = Data((name + "::").utf8)
				for fileName in (files ?? [:]).keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
					if (fileName as NSString).pathExtension.lowercased() != "m3u" { continue }
					guard let contents = GameDecoder.data(forURL: files![fileName]!) else { continue }
					contents.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
						guard let base = raw.bindMemory(to: CChar.self).baseAddress else { return }
						let end = base + contents.count
						var line = base
						while line < end {
							var next = line
							while next < end && next.pointee != 13 && next.pointee != 10 {
								next += 1
							}
							let lineLength = next - line
							if lineLength > prefix.count {
								let matches = prefix.withUnsafeBytes { (prefixRaw: UnsafeRawBufferPointer) -> Bool in
									strncasecmp(line, prefixRaw.baseAddress, prefix.count) == 0
								}
								if matches {
									let entry = Data(bytes: line, count: lineLength)
									if !seen.contains(entry) {
										seen.insert(entry)
										playlist.append(entry)
										playlist.append(contentsOf: [10]) // "\n"
									}
								}
							}
							line = next + 1
						}
					}
				}
			}
			playlistData = playlist
		}

		if let playlistData, !playlistData.isEmpty {
			let error = playlistData.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> UnsafePointer<CChar>? in
				gme_load_m3u_data(emu, raw.baseAddress, playlistData.count)
			}
			if error != nil {
				// Error loading playlist; gme reports it but playback proceeds.
			}
		}
	}

	func open(_ s: CogSource) -> Bool {
		source = s

		// We need file-size to use GME
		if !s.seekable() {
			return false
		}

		let ext = s.url().pathExtension.lowercased()

		guard let type = gme_identify_extension(ext) else {
			return false
		}

		sampleRate = GameDecoder.sampleRate(forType: type)

		emu = gme_new_emu(type, Int32(sampleRate))
		guard let emu else {
			return false
		}

		s.seek(0, whence: SEEK_END)
		let size = s.tell()
		s.seek(0, whence: SEEK_SET)

		let error = gme_load_custom(emu, readCallback, size, Unmanaged.passUnretained(s as AnyObject).toOpaque())
		if error != nil {
			return false
		}

		GameDecoder.loadPlaylist(forURL: s.url(), intoEmu: emu)

		let trackNum = Int32(Int(s.url().fragment ?? "") ?? 0)

		var info: UnsafeMutablePointer<gme_info_t>?
		if gme_track_info(emu, &info, trackNum) != nil {
			return false
		}

		GameDecoder.getLength(&length, fade: &fade, forTrackInfo: info!)

		gme_free_info(info)

		if gme_start_track(emu, trackNum) != nil {
			return false
		}

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return GameDecoder.properties(withSampleRate: sampleRate, length: length)
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}

	func readAudio() -> AudioChunk? {
		guard let emu else { return nil }

		let frames = 1024
		let chunk = AudioChunk(properties: properties() ?? [:])

		let numSamples = frames * 2 // channels = 2

		if gme_track_ended(emu) != 0 {
			return nil
		}

		if isRepeatOneSet() {
			gme_set_fade_msecs(emu, -1, 0)
		} else {
			gme_set_fade_msecs(emu, Int32(length - fade), Int32(fade))
		}

		let streamTimestamp = Double(gme_tell(emu)) * 0.001

		gme_play(emu, Int32(numSamples), sampleBuffer)

		chunk.streamTimestamp = streamTimestamp
		chunk.assignSamples(sampleBuffer, frameCount: frames)

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		let error = gme_seek(emu, Int32(Double(frame) / (sampleRate * 0.001)))
		if error != nil {
			return -1
		}
		return frame
	}

	func close() {
		if let emu {
			gme_delete(emu)
			self.emu = nil
		}
	}

	@objc class func fileTypes() -> [Any] {
		return ["ay", "gbs", "hes", "kss", "nsf", "nsfe", "sap", "sfm", "sgc", "spc"]
	}

	@objc class func mimeTypes() -> [Any] {
		return []
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		var ret: [Any] = ["Game Music Emu Files", "vg.icns"]
		ret.append(contentsOf: fileTypes())
		return [ret]
	}
}
