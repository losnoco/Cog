//
//  HLSVariant.swift
//  HLS
//
//  Created by Claude on 2026-05-05.
//  Copyright 2026 __LoSnoCo__. All rights reserved.
//

import Foundation

class HLSVariant {
	var bandwidth: Int = 0
	var averageBandwidth: Int = 0
	var codecs: String?
	var resolution: String?
	var url: URL?
	var playlistURL: URL?
	var audioGroups: [AnyHashable: Any] = [:]
	var subtitleGroups: [AnyHashable: Any] = [:]
}
