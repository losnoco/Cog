//
//  VGMDecoder.swift
//  vgmstream
//
//  Created by Christopher Snowhill on 02/25/14.
//  Copyright 2014 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

private func isRepeatOneSet() -> Bool {
	return UserDefaults.standard.integer(forKey: "repeat") == 1
}

@objc(VGMInfoCache)
class VGMInfoCache: NSObject {
	private static let shared = VGMInfoCache()
	private let lock = NSLock()
	private var storage: [String: [String: Any]] = [:]

	@objc class func sharedCache() -> VGMInfoCache {
		return shared
	}

	@objc func stuffURL(_ url: URL, stream: UnsafeMutablePointer<libvgmstream_t>) {
		let format = stream.pointee.format!.pointee
		let outputChannels = format.channels
		let trackNum = Int(url.fragment ?? "") ?? 0
		let sampleRate = format.sample_rate
		let channels = outputChannels
		let totalFrames = format.play_samples
		let bitrate = format.stream_bitrate

		var path = url.absoluteString
		if let r = (path as NSString).range(of: "#", options: .backwards).location as Int?, r != NSNotFound {
			path = (path as NSString).substring(to: r)
		}

		let urlTrimmed = URL(fileURLWithPath: path.removingPercentEncoding ?? path)
		let folder = urlTrimmed.deletingLastPathComponent()
		let tagurl = folder.appendingPathComponent("!tags.m3u", isDirectory: false)
		let filename = urlTrimmed.lastPathComponent

		var album = ""
		var artist = ""
		var date = ""
		var track = 0
		var disc = 0
		var title = ""

		let codec = withUnsafePointer(to: format.codec_name) { ptr in
			String(cString: UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self))
		}

		var rgTrackGain: Float = 0
		var rgTrackPeak: Float = 0
		var rgAlbumGain: Float = 0
		var rgAlbumPeak: Float = 0

		if let sfTags = open_vfs(tagurl.absoluteString) {
			if let tags = libvgmstream_tags_init(sfTags) {
				libvgmstream_tags_find(tags, filename)
				while libvgmstream_tags_next_tag(tags) {
					let tagKey = String(cString: tags.pointee.key)
					let value = (guess_encoding_of_string(tags.pointee.val) as String?) ?? ""
					let upperKey = tagKey.uppercased()
					if upperKey.hasPrefix("REPLAYGAIN_") {
						let suffix = String(upperKey.dropFirst("REPLAYGAIN_".count))
						if suffix.hasPrefix("TRACK_") {
							let rest = String(suffix.dropFirst("TRACK_".count))
							if rest == "GAIN" { rgTrackGain = (value as NSString).floatValue }
							else if rest == "PEAK" { rgTrackPeak = (value as NSString).floatValue }
						} else if suffix.hasPrefix("ALBUM_") {
							let rest = String(suffix.dropFirst("ALBUM_".count))
							if rest == "GAIN" { rgAlbumGain = (value as NSString).floatValue }
							else if rest == "PEAK" { rgAlbumPeak = (value as NSString).floatValue }
						}
					} else if upperKey == "ALBUM" {
						album = value
					} else if upperKey == "ARTIST" {
						artist = value
					} else if upperKey == "DATE" {
						date = value
					} else if upperKey == "TRACK" || upperKey == "TRACKNUMBER" {
						track = (value as NSString).integerValue
					} else if upperKey == "DISC" || upperKey == "DISCNUMBER" {
						disc = (value as NSString).integerValue
					} else if upperKey == "TITLE" {
						title = value
					}
				}
				libvgmstream_tags_free(tags)
			}
			libstreamfile_close(sfTags)
		}

		let formatFloat: Bool
		let bps: Int
		switch format.sample_format {
		case LIBVGMSTREAM_SFMT_PCM16: bps = 16; formatFloat = false
		case LIBVGMSTREAM_SFMT_PCM24: bps = 24; formatFloat = false
		case LIBVGMSTREAM_SFMT_PCM32: bps = 32; formatFloat = false
		case LIBVGMSTREAM_SFMT_FLOAT: bps = 32; formatFloat = true
		default:
			return
		}

		let properties: [String: Any] = ["bitrate": bitrate / 1000,
		                                 "sampleRate": sampleRate,
		                                 "totalFrames": totalFrames,
		                                 "bitsPerSample": bps,
		                                 "floatingPoint": formatFloat,
		                                 "channels": channels,
		                                 "seekable": true,
		                                 "replaygain_album_gain": rgAlbumGain,
		                                 "replaygain_album_peak": rgAlbumPeak,
		                                 "replaygain_track_gain": rgTrackGain,
		                                 "replaygain_track_peak": rgTrackPeak,
		                                 "codec": codec,
		                                 "endian": "host",
		                                 "encoding": "lossy/lossless"]

		if title.isEmpty {
			if format.subsong_count > 1 {
				let streamName = withUnsafePointer(to: format.stream_name) { ptr in
					(guess_encoding_of_string(UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self)) as String?) ?? ""
				}
				title = "\(urlTrimmed.deletingPathExtension().lastPathComponent) - \(streamName)"
			} else {
				title = urlTrimmed.deletingPathExtension().lastPathComponent
			}
		}

		if track == 0 {
			track = trackNum
		}

		var mutableMetadata: [String: Any] = ["title": title, "track": track, "disc": disc]
		if !album.isEmpty { mutableMetadata["album"] = album }
		if !artist.isEmpty { mutableMetadata["artist"] = artist }
		if !date.isEmpty { mutableMetadata["date"] = date }

		let package: [String: Any] = ["properties": properties, "metadata": mutableMetadata]

		lock.lock()
		storage[url.absoluteString] = package
		lock.unlock()
	}

	@objc func getPropertiesForURL(_ url: URL) -> [AnyHashable: Any]? {
		lock.lock()
		defer { lock.unlock() }
		return storage[url.absoluteString]?["properties"] as? [AnyHashable: Any]
	}

	@objc func getMetadataForURL(_ url: URL) -> [AnyHashable: Any]? {
		lock.lock()
		defer { lock.unlock() }
		return storage[url.absoluteString]?["metadata"] as? [AnyHashable: Any]
	}

	@objc func getInfoForURL(_ url: URL) -> [AnyHashable: Any]? {
		lock.lock()
		let package = storage[url.absoluteString]
		lock.unlock()

		guard let package else { return nil }

		// The tags share no keys with the properties, so nothing is overridden.
		var info = (package["properties"] as? [AnyHashable: Any]) ?? [:]
		if let metadata = package["metadata"] as? [AnyHashable: Any] {
			for (k, v) in metadata { info[k] = v }
		}
		return info
	}
}

private let vgmLogRegistered: Void = {
	register_log_callback()
}()

@objc(VGMDecoder)
class VGMDecoder: NSObject, CogDecoder {
	private var stream: UnsafeMutablePointer<libvgmstream_t>?
	private var formatFloat = false
	private var playForever = false
	private var loopCount = 0
	private var fadeTime: Double = 0
	private var sampleRate: Int32 = 0
	private var channels: Int32 = 0
	private var bps: Int32 = 0
	private var bitrate: Int32 = 0
	private var totalFrames = 0
	private var framesRead = 0

	override init() {
		super.init()
		_ = vgmLogRegistered
	}

	deinit {
		close()
	}

	func open(_ s: CogSource) -> Bool {
		let trackNum = Int32(Int(s.url()!.fragment ?? "") ?? 0)

		loopCount = UserDefaults.standard.integer(forKey: "synthDefaultLoopCount")
		if loopCount < 1 {
			loopCount = 1
		} else if loopCount > 10 {
			loopCount = 10
		}

		fadeTime = UserDefaults.standard.double(forKey: "synthDefaultFadeSeconds")
		if fadeTime < 0.0 {
			fadeTime = 0.0
		}

		var path = s.url()!.absoluteString
		if let r = (path as NSString).range(of: "#", options: .backwards).location as Int?, r != NSNotFound {
			path = (path as NSString).substring(to: r)
		}

		playForever = isRepeatOneSet()

		var vcfg = libvgmstream_config_t()
		vcfg.allow_play_forever = true
		vcfg.play_forever = playForever
		vcfg.loop_count = Double(loopCount)
		vcfg.fade_time = fadeTime
		vcfg.fade_delay = 0
		vcfg.ignore_loop = false
		vcfg.auto_downmix_channels = 6

		guard let sf = open_vfs(path.removingPercentEncoding ?? path) else {
			return false
		}
		stream = libvgmstream_create(sf, trackNum, &vcfg)
		libstreamfile_close(sf)
		guard let stream else {
			return false
		}

		let format = stream.pointee.format!.pointee
		sampleRate = format.sample_rate
		channels = format.channels
		totalFrames = Int(format.play_samples)
		framesRead = 0
		bitrate = format.stream_bitrate

		switch format.sample_format {
		case LIBVGMSTREAM_SFMT_PCM16: bps = 16; formatFloat = false
		case LIBVGMSTREAM_SFMT_PCM24: bps = 24; formatFloat = false
		case LIBVGMSTREAM_SFMT_PCM32: bps = 32; formatFloat = false
		case LIBVGMSTREAM_SFMT_FLOAT: bps = 32; formatFloat = true
		default:
			libvgmstream_free(stream)
			self.stream = nil
			return false
		}

		willChangeValue(forKey: "properties")
		didChangeValue(forKey: "properties")

		return true
	}

	@objc func properties() -> [AnyHashable: Any]? {
		return ["bitrate": bitrate / 1000,
		        "sampleRate": sampleRate,
		        "totalFrames": totalFrames,
		        "bitsPerSample": bps,
		        "floatingPoint": formatFloat,
		        "channels": channels,
		        "seekable": true,
		        "endian": "host",
		        "encoding": "lossy/lossless"]
	}

	@objc func metadata() -> [AnyHashable: Any]? {
		return [:]
	}

	func readAudio() -> AudioChunk? {
		guard let stream else { return nil }

		let streamTimestamp = Double(libvgmstream_get_play_position(stream)) / Double(sampleRate)

		let chunk = AudioChunk(properties: properties() ?? [:])
		var framesDone = 0

		while true {
			if stream.pointee.decoder!.pointee.done { break }

			let err = libvgmstream_render(stream)
			if err < 0 { break }

			let bytesDone = Int(stream.pointee.decoder!.pointee.buf_bytes)
			if bytesDone == 0 {
				continue
			}

			let bytesPerSample = Int(channels) * Int(bps / 8)
			framesDone = bytesDone / bytesPerSample

			framesRead += framesDone
			break
		}

		if framesDone != 0 {
			chunk.streamTimestamp = streamTimestamp
			chunk.assignSamples(stream.pointee.decoder!.pointee.buf, frameCount: framesDone)
		}

		return chunk
	}

	func seek(_ frame: Int) -> Int {
		var frame = frame
		if frame > totalFrames {
			frame = totalFrames
		}

		libvgmstream_seek(stream, Int64(frame))

		framesRead = frame

		return frame
	}

	func close() {
		if let stream {
			libvgmstream_free(stream)
			self.stream = nil
		}
	}

	@objc class func fileTypes() -> [Any] {
		var count: Int32 = 0
		guard let formats = libvgmstream_get_extensions(&count) else { return [] }
		var array: [String] = []
		for i in 0..<Int(count) {
			array.append(String(cString: formats[i]!))
		}
		return array
	}

	@objc class func mimeTypes() -> [Any] {
		return []
	}

	@objc class func priority() -> Float {
		return 0.0
	}

	@objc class func fileTypeAssociations() -> [Any] {
		var ret: [Any] = ["VGMStream Files", "vg.icns"]
		ret.append(contentsOf: fileTypes())
		return [ret]
	}
}
