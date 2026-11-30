//
//  jxsMetadataReader.swift
//  Syntrax-c
//
//  Created by Christopher Snowhill on 03/14/16.
//  Copyright 2016 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

@objc(jxsMetadataReader)
class jxsMetadataReader: NSObject, CogMetadataReader {
	@objc class func fileTypes() -> [Any] {
		return jxsDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return jxsDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return jxsDecoder.priority()
	}

	@objc(metadataForURL:)
	class func metadata(for url: URL) -> [AnyHashable: Any] {
		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return [:]
		}

		if !source.seek(0, whence: SEEK_END) { return [:] }
		let size = source.tell()
		if size <= 0 { return [:] }
		if !source.seek(0, whence: SEEK_SET) { return [:] }

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		if source.read(data, amount: size) != size {
			data.deallocate()
			return [:]
		}

		var synSong: UnsafeMutablePointer<JT1Song>?
		if jxsfile_readSongMem(data, size, &synSong) != 0 {
			data.deallocate()
			return [:]
		}
		data.deallocate()

		guard let synPlayer = jaytrax_init() else {
			jxsfile_freeSong(synSong)
			return [:]
		}

		if jaytrax_loadSong(synPlayer, synSong) == 0 {
			jaytrax_free(synPlayer)
			jxsfile_freeSong(synSong)
			return [:]
		}

		let trackNum = Int32(Int(url.fragment ?? "") ?? 0)

		jaytrax_changeSubsong(synPlayer, trackNum)

		let dict = metadata(forSubsong: synPlayer.pointee.subsong!)

		jaytrax_free(synPlayer)
		jxsfile_freeSong(synSong)

		return dict
	}

	class func metadata(forSubsong subsong: UnsafeMutablePointer<JT1Subsong>) -> [AnyHashable: Any] {
		// Some titles are all spaces?!
		let title = withUnsafePointer(to: &subsong.pointee.name) { ptr -> String in
			let cstr = UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self)
			return (guess_encoding_of_string(cstr) as String?) ?? ""
		}.trimmingCharacters(in: .whitespaces)

		return ["title": title]
	}
}
