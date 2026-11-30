//
//  VGMPropertiesReader.swift
//  VGMStream
//
//  Created by Christopher Snowhill on 10/18/19.
//  Copyright 2019-2026 __LoSnoCo__. All rights reserved.
//

import CogAudio
import Foundation

@objc(VGMPropertiesReader)
class VGMPropertiesReader: NSObject, CogPropertiesReader {
	@objc class func fileTypes() -> [Any] {
		return VGMDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return VGMDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return VGMDecoder.priority()
	}

	@objc(propertiesForSource:)
	class func properties(for source: CogSource) -> [AnyHashable: Any]? {
		let sharedMyCache = VGMInfoCache.sharedCache()

		let url = source.url()!

		if let properties = sharedMyCache.getPropertiesForURL(url) {
			return properties
		}

		let trackNum = Int32(Int(url.fragment ?? "") ?? 0)

		var path = url.absoluteString
		if let r = (path as NSString).range(of: "#", options: .backwards).location as Int?, r != NSNotFound {
			path = (path as NSString).substring(to: r)
		}

		var vcfg = libvgmstream_config_t()
		vcfg.allow_play_forever = true
		vcfg.play_forever = false
		vcfg.loop_count = 2
		vcfg.fade_time = 10
		vcfg.fade_delay = 0
		vcfg.ignore_loop = false

		guard let sf = open_vfs((path as NSString).removingPercentEncoding ?? path) else {
			return nil
		}
		guard let stream = libvgmstream_create(sf, trackNum, &vcfg) else {
			libstreamfile_close(sf)
			return nil
		}
		libstreamfile_close(sf)

		sharedMyCache.stuffURL(url, stream: stream)

		libvgmstream_free(stream)

		return sharedMyCache.getPropertiesForURL(url)
	}
}
