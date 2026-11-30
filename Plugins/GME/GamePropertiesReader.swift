//
//  GamePropertiesReader.swift
//  GME
//
//  Created by Christopher Snowhill on 10/18/19.
//  Copyright 2019-2026 __LoSnoCo__. All rights reserved.
//

import CogAudio
import Foundation

@objc(GamePropertiesReader)
class GamePropertiesReader: NSObject, CogPropertiesReader {
	@objc class func fileTypes() -> [Any] {
		return GameDecoder.fileTypes()
	}

	@objc class func mimeTypes() -> [Any] {
		return GameDecoder.mimeTypes()
	}

	@objc class func priority() -> Float {
		return GameDecoder.priority()
	}

	@objc(propertiesForSource:)
	class func properties(for source: CogSource) -> [AnyHashable: Any] {
		let decoder = GameDecoder()

		var properties: [AnyHashable: Any] = [:]

		if decoder.open(source) {
			properties = decoder.properties() ?? [:]
			decoder.close()
		}

		return properties
	}
}
