//
//  HVLContainer.swift
//  Hively
//
//  Created by Christopher Snowhill on 10/29/13.
//  Copyright 2013 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

@objc(HVLContainer)
class HVLContainer: NSObject, CogContainer {
	@objc class func fileTypes() -> [Any] {
		return HVLDecoder.fileTypes()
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

		if size > Int(UInt32.max) {
			return []
		}

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		defer { data.deallocate() }
		_ = source.read(data, amount: size)

		// Loaded at the rate the decoder plays at, so lengths come out as its do.
		let sampleRate = HVLDecoder.sampleRate()

		guard let tune = hvl_LoadTune(data, UInt32(size), UInt32(sampleRate), 2) else {
			return []
		}

		let subsongNr = Int(tune.pointee.ht_SubsongNr)

		var tracks: [URL] = []

		for i in 0...subsongNr {
			if let trackURL = URL(string: url.absoluteString + "#\(i)") {
				tracks.append(trackURL)
			}
		}

		if let trackInfo {
			// Every subsong's length and tags from the tune just loaded.
			let metadata = HVLMetadataReader.metadata(forTune: tune)
			let framesFade = HVLDecoder.framesFade(forSampleRate: sampleRate)
			let info = NSMutableDictionary(capacity: tracks.count)
			var i = 0
			for track in tracks {
				let framesLength = HVLDecoder.framesLength(ofTune: tune, subsong: Int32(i), sampleRate: sampleRate)
				let entryInfo = NSMutableDictionary(dictionary: HVLDecoder.properties(withSampleRate: sampleRate, totalFrames: framesLength + framesFade))
				entryInfo.addEntries(from: metadata)
				info[track] = entryInfo
				i += 1
			}
			trackInfo.pointee = info
		}

		hvl_FreeTune(tune)

		return tracks
	}
}
