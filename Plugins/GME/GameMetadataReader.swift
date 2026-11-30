//
//  GameMetadataReader.swift
//  GME
//
//  Created by Vincent Spader on 10/12/07.
//  Copyright 2007 __MyCompanyName__. All rights reserved.
//

import CogAudio
import Foundation

@objc(GameMetadataReader)
class GameMetadataReader: NSObject, CogMetadataReader {
	@objc class func fileTypes() -> [Any] {
		return GameDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return GameDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc(metadataForURL:)
	class func metadata(for url: URL) -> [AnyHashable: Any] {
		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return [:]
		}

		let ext = url.pathExtension.lowercased()

		guard let type = gme_identify_extension(ext) else {
			return [:]
		}

		guard let emu = gme_new_emu(type, Int32(gme_info_only)) else {
			return [:]
		}

		source.seek(0, whence: SEEK_END)
		let size = source.tell()
		source.seek(0, whence: SEEK_SET)

		let error = gme_load_custom(emu, readCallback, size, Unmanaged.passUnretained(source as AnyObject).toOpaque())
		if error != nil {
			gme_delete(emu)
			return [:]
		}

		GameDecoder.loadPlaylist(forURL: url, intoEmu: emu)

		let trackNum = Int32(Int(url.fragment ?? "") ?? 0)

		var info: UnsafeMutablePointer<gme_info_t>?
		if gme_track_info(emu, &info, trackNum) != nil {
			gme_delete(emu)
			return [:]
		}

		gme_delete(emu)

		let dict = metadata(forTrackInfo: info!, url: url, track: Int(trackNum))

		gme_free_info(info)

		return dict
	}

	class func metadata(forTrackInfo info: UnsafeMutablePointer<gme_info_t>, url: URL, track trackNum: Int) -> [AnyHashable: Any] {
		var title = (guess_encoding_of_string(info.pointee.song) as String?) ?? ""
		if title.isEmpty {
			// needed to distinguish between different tracks in NSF, for example
			title = url.lastPathComponent + " [\(trackNum)]"
		}

		return ["genre": (guess_encoding_of_string(info.pointee.system) as String?) ?? "",
		        "album": (guess_encoding_of_string(info.pointee.game) as String?) ?? "",
		        "title": title,
		        "artist": (guess_encoding_of_string(info.pointee.author) as String?) ?? "",
		        "track": trackNum + 1]
	}
}
