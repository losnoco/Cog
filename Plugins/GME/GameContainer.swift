//
//  GameContainer.swift
//  Cog
//
//  Created by Vincent Spader on 5/29/06.
//  Copyright 2006 Vincent Spader. All rights reserved.
//

import CogAudio
import Foundation

@objc(GameContainer)
class GameContainer: NSObject, CogContainer {
	@objc class func fileTypes() -> [Any] {
		// There doesn't seem to be a way to get this list. These are the only multitrack types.
		return ["ay", "gbs", "hes", "kss", "nsf", "nsfe", "sap", "sgc"]
	}

	@objc class func mimeTypes() -> [Any] {
		return []
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc class func urls(forContainerURL url: URL) -> [Any] {
		return urls(forContainerURL: url, trackInfo: nil)
	}

	@objc class func urls(forContainerURL url: URL, trackInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> [Any] {
		if url.fragment != nil {
			// input url already has fragment defined - no need to expand further
			return [url]
		}

		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return []
		}

		source.seek(0, whence: SEEK_END)
		let size = source.tell()
		source.seek(0, whence: SEEK_SET)

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		defer { data.deallocate() }
		_ = source.read(data, amount: size)

		var emu: OpaquePointer?
		let error = gme_open_data(data, size, &emu, Int32(gme_info_only))

		if error != nil {
			return [url]
		}
		guard let emu else { return [url] }

		GameDecoder.loadPlaylist(forURL: url, intoEmu: emu)

		let trackCount = gme_track_count(emu)

		var tracks: [URL] = []

		if trackCount <= 1 {
			tracks.append(url)
		} else {
			for i in 0..<trackCount {
				if let trackURL = URL(string: url.absoluteString + "#\(i)") {
					tracks.append(trackURL)
				}
			}
		}

		if let trackInfo {
			// Every track's tags and length from the file just read.
			let sampleRate = GameDecoder.sampleRate(forType: gme_type(emu))
			let info = NSMutableDictionary(capacity: tracks.count)
			var i = 0
			for track in tracks {
				var ti: UnsafeMutablePointer<gme_info_t>?
				if gme_track_info(emu, &ti, Int32(i)) == nil {
					var length = 0, fade = 0
					GameDecoder.getLength(&length, fade: &fade, forTrackInfo: ti!)
					let properties = GameDecoder.properties(withSampleRate: sampleRate, length: length)
					let metadata = GameMetadataReader.metadata(forTrackInfo: ti!, url: track, track: i)
					let entryInfo = NSMutableDictionary(dictionary: properties)
					entryInfo.addEntries(from: metadata)
					info[track] = entryInfo
					gme_free_info(ti)
				}
				i += 1
			}
			trackInfo.pointee = info
		}

		gme_delete(emu)

		return tracks
	}
}
