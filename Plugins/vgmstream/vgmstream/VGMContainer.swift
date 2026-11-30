//
//  VGMContainer.swift
//  VGMStream
//
//  Created by Christopher Snowhill on 9/1/17.
//  Copyright 2017 __LoSnoCo__. All rights reserved.
//

import CogAudio
import Foundation

@objc(VGMContainer)
class VGMContainer: NSObject, CogContainer {
	@objc class func fileTypes() -> [Any] {
		return VGMDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return []
	}

	@objc class func priority() -> Float {
		return VGMDecoder.priority()
	}

	@objc(urlsForContainerURL:)
	class func urls(forContainerURL url: URL) -> [Any] {
		return urls(forContainerURL: url, trackInfo: nil)
	}

	@objc(urlsForContainerURL:trackInfo:)
	class func urls(forContainerURL url: URL, trackInfo: AutoreleasingUnsafeMutablePointer<NSDictionary?>?) -> [Any] {
		var url = url
		var path = (url.absoluteString as NSString).removingPercentEncoding ?? url.absoluteString

		if let frag = url.fragment {
			// input url might be a TXTP with fragment parameters, in which case
			// we need to parse that anyway
			let len = frag.utf16.count
			if len < 5 || String(frag.suffix(5)) != ".txtp" {
				// input url already has fragment defined - no need to expand further
				return [url]
			}

			path = path + "%23" + frag
			url = URL(fileURLWithPath: (path as NSString).removingPercentEncoding ?? path)
		}

		guard let sf = open_vfs(path) else { return [] }

		var vcfg = libvgmstream_config_t()

		guard let infostream = libvgmstream_create(sf, 0, &vcfg) else {
			libstreamfile_close(sf)
			return []
		}

		let sharedMyCache = VGMInfoCache.sharedCache()

		var tracks: [URL] = []

		var subsongs = Int(infostream.pointee.format!.pointee.subsong_count)
		if subsongs == 0 {
			subsongs = 1
		}
		if infostream.pointee.format!.pointee.subsong_index > 0 {
			subsongs = 1
		}

		do {
			let trackurl = URL(string: url.absoluteString + "#1")!
			sharedMyCache.stuffURL(trackurl, stream: infostream)
			tracks.append(trackurl)
		}

		if subsongs >= 2 {
			for i in 2...subsongs {
				libvgmstream_close_stream(infostream)

				let ret = libvgmstream_open_stream(infostream, sf, Int32(i))

				if ret != 0 {
					libvgmstream_free(infostream)
					libstreamfile_close(sf)
					return []
				}

				let trackurl = URL(string: url.absoluteString + "#\(i)")!
				sharedMyCache.stuffURL(trackurl, stream: infostream)
				tracks.append(trackurl)
			}
		}

		libvgmstream_free(infostream)
		libstreamfile_close(sf)

		if let trackInfo {
			// The readers find every subsong in the cache just stuffed, so this
			// is what they would return.
			var info: [URL: Any] = [:]
			for track in tracks {
				if let entryInfo = sharedMyCache.getInfoForURL(track) {
					info[track] = entryInfo
				}
			}
			trackInfo.pointee = info as NSDictionary
		}

		return tracks
	}
}
