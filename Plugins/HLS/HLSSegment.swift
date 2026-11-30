//
//  HLSSegment.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Rewritten by Christopher Snowhill on 2026-05-06
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//

import Foundation

class HLSSegment {
	var url: URL?
	var duration: Double = 0.0
	var sequenceNumber: Int = 0
	var discontinuitySequence: Int = 0
	var discontinuity = false

	var encrypted = false
	var encryptionMethod: String?
	var encryptionKeyURL: URL?
	var iv: Data?

	var mapSectionURL: URL?
	var title: String?

	// Filled in by the segment manager once data has been fetched.
	var mimeType: String?
}
