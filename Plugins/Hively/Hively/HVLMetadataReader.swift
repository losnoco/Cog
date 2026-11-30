//
//  HVLMetadataReader.swift
//  Hively
//
//  Created by Christopher Snowhill on 10/29/13.
//  Copyright 2013 __NoWork, Inc__. All rights reserved.
//

import CogAudio
import Foundation

@objc(HVLMetadataReader)
class HVLMetadataReader: NSObject, CogMetadataReader {
	@objc class func fileTypes() -> [Any] {
		return HVLDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return HVLDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return 1.0
	}

	@objc(metadataForURL:)
	class func metadata(for url: URL) -> [AnyHashable: Any] {
		guard let source = AudioSource.audioSource(for: url), source.open(url), source.seekable() else {
			return [:]
		}

		source.seek(0, whence: SEEK_END)
		let size = source.tell()
		source.seek(0, whence: SEEK_SET)

		if size > Int(UInt32.max) {
			return [:]
		}

		let data = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
		defer { data.deallocate() }
		_ = source.read(data, amount: size)

		guard let tune = hvl_LoadTune(data, UInt32(size), 44100, 2) else {
			return [:]
		}

		let dict = metadata(forTune: tune)

		hvl_FreeTune(tune)

		return dict
	}

	class func metadata(forTune tune: UnsafeMutablePointer<hvl_tune>) -> [AnyHashable: Any] {
		let title = withUnsafePointer(to: &tune.pointee.ht_Name) { ptr -> String in
			let cstr = UnsafeRawPointer(ptr).assumingMemoryBound(to: CChar.self)
			return (guess_encoding_of_string(cstr) as String?) ?? ""
		}.trimmingCharacters(in: .whitespaces)

		return ["title": title]
	}
}
